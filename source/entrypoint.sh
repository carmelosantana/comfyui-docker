#!/usr/bin/env bash
set -euo pipefail

# Configurable locations (overridable for tests).
COMFYUI_DIR="${COMFYUI_DIR:-/opt/comfyui}"
MANAGER_SRC="${MANAGER_SRC:-/opt/comfyui-manager}"
CUSTOM_NODES_DIR="${CUSTOM_NODES_DIR:-$COMFYUI_DIR/custom_nodes}"
MANAGER_CONFIG_SRC="${MANAGER_CONFIG_SRC:-/opt/comfyui-manager-config.ini}"
# Per-pack node-dep install markers. MUST live off the persistent custom_nodes mount so a
# container recreate (fresh, ephemeral conda env) reinstalls; $COMFYUI_DIR is an image layer.
NODE_DEPS_STATE_DIR="${NODE_DEPS_STATE_DIR:-$COMFYUI_DIR/.node-deps-state}"
# Baked node packs staged OUTSIDE the custom_nodes bind mount (which would shadow them). Seeded
# into the live mount on boot so a fresh/scratch custom_nodes dir still gets the shipped packs.
BAKED_NODES_DIR="${BAKED_NODES_DIR:-/opt/comfyui-baked-nodes}"
# Persistent lazy-download cache for model weights (TTS engines, HF hub, torch hub). Lives UNDER the
# models bind mount so first-use downloads survive a container recreate without a new volume.
HF_CACHE_DIR="${HF_CACHE_DIR:-$COMFYUI_DIR/models/.cache}"

MODEL_DIRECTORIES=(
    checkpoints clip clip_vision configs controlnet diffusers diffusion_models
    embeddings gligen hypernetworks loras mmaudio photomaker style_models
    text_encoders unet upscale_models vae vae_approx audio_encoders
)

create_model_dirs() {
    mkdir -p "$CUSTOM_NODES_DIR"
    local d
    for d in "${MODEL_DIRECTORIES[@]}"; do
        mkdir -p "$COMFYUI_DIR/models/$d"
    done
}

# Manager v4 is a pip-installed package activated by `--enable-manager`; it is NOT loaded as a
# custom_nodes entry. A stale v3-era ComfyUI-Manager in the custom_nodes mount (a git-clone dir
# or the old symlink) must be removed so ComfyUI does not try to import it and log IMPORT FAILED.
# We deliberately create NO symlink: the pip package + --enable-manager provide the Manager.
remove_stale_manager() {
    local target="$CUSTOM_NODES_DIR/ComfyUI-Manager"
    if [ -L "$target" ]; then
        rm -f "$target"
    elif [ -e "$target" ]; then
        if [ ! -e "$target.bak" ]; then
            mv "$target" "$target.bak"
        else
            rm -rf "$target"
        fi
    fi
}

# Bind mounts that arrive host-owned and must NOT be recursively chowned every boot.
CHOWN_EXCLUDE=(models output input custom_nodes user)

# Print the directories that SHOULD be recursively chowned: the baked manager and the
# ComfyUI application directories, but never the large host bind mounts.
dirs_to_chown() {
    echo "$MANAGER_SRC"
    local entry base
    for entry in "$COMFYUI_DIR"/*/; do
        base="$(basename "$entry")"
        local skip=0 ex
        for ex in "${CHOWN_EXCLUDE[@]}"; do
            [ "$base" = "$ex" ] && skip=1 && break
        done
        [ "$skip" -eq 0 ] && echo "${entry%/}"
    done
}

# Recursively chown app dirs; the excluded mounts get only a shallow, cheap ownership fix
# (the container process writing as the target uid handles new files inside them).
chown_app_dirs() {
    local uid="$1" gid="$2" d
    while IFS= read -r d; do
        [ -e "$d" ] && chown --recursive "$uid:$gid" "$d" 2>/dev/null || true
    done < <(dirs_to_chown)
    local ex
    for ex in "${CHOWN_EXCLUDE[@]}"; do
        [ -e "$COMFYUI_DIR/$ex" ] && chown "$uid:$gid" "$COMFYUI_DIR/$ex" 2>/dev/null || true
    done
    # The Manager v4 state dir lives under the (otherwise-excluded) user mount and is created by
    # seed_manager_config as root; the runtime user must own it recursively so Manager can create
    # its snapshots/startup-scripts/cache/batch_history subdirs on start. It is small and ours.
    [ -e "$COMFYUI_DIR/user/__manager" ] && \
        chown --recursive "$uid:$gid" "$COMFYUI_DIR/user/__manager" 2>/dev/null || true
    # The lazy-download cache lives under the (excluded) models mount. main.py runs as the target
    # user, so weights it downloads are already user-owned; only the root-created cache root dirs
    # need fixing. Shallow-chown just those — never recurse (the cache grows to many GB).
    # HF/torch caches are written by main.py AS the runtime user, so they must be user-owned.
    # PIP_CACHE_DIR is deliberately excluded: the on-boot install loop runs pip as root, and pip
    # refuses (disables) a cache dir it doesn't own (check_path_owner). It is kept root-owned by
    # create_cache_dirs instead — the runtime user never runs pip, so it needs no access to it.
    local cachedir
    for cachedir in "${HF_HOME:-$HF_CACHE_DIR/huggingface}" "${TORCH_HOME:-$HF_CACHE_DIR/torch}"; do
        [ -e "$cachedir" ] && chown "$uid:$gid" "$cachedir" 2>/dev/null || true
    done
    # Shallow chown of the app root and its top-level files (not the mounts within).
    chown "$uid:$gid" "$COMFYUI_DIR" 2>/dev/null || true
    find "$COMFYUI_DIR" -maxdepth 1 -type f -exec chown "$uid:$gid" {} + 2>/dev/null || true
}

# Content signature for a node pack's dependency inputs. Changes when requirements.txt or
# install.py change, so the on-boot installer re-runs only when a pack's deps actually changed.
node_dep_signature() {
    local dir="$1" reqs="$1/requirements.txt" inst="$1/install.py"
    { [ -f "$reqs" ] && cat "$reqs"; [ -f "$inst" ] && echo "install.py:$(wc -c < "$inst")"; true; } \
        | sha256sum | cut -d' ' -f1
}

install_node_requirements() {
    if [ "${DISABLE_RUNTIME_NODE_REQS:-0}" = "1" ]; then
        echo "DISABLE_RUNTIME_NODE_REQS=1 — skipping runtime custom-node dependency installs."
        return 0
    fi
    mkdir -p "$NODE_DEPS_STATE_DIR"
    local dir name reqs inst sig hashfile has_reqs has_inst
    for dir in "$CUSTOM_NODES_DIR"/*; do
        [ -d "$dir" ] || continue
        if [ -L "$dir" ]; then
            echo "WARN: skipping symlinked custom node directory: $dir"
            continue
        fi
        name="$(basename "$dir")"
        # Skip the v3 Manager (Manager v4 is the pip package) and any *.bak backup left by
        # remove_stale_manager — backups are never loaded, so installing their deps is wasted work.
        case "$name" in
            ComfyUI-Manager|*.bak) continue ;;
        esac
        reqs="$dir/requirements.txt"
        inst="$dir/install.py"
        has_reqs=0
        has_inst=0
        if [ -L "$reqs" ]; then
            echo "WARN: skipping symlinked requirements.txt for $name"
        elif [ -f "$reqs" ]; then
            has_reqs=1
        fi
        if [ -L "$inst" ]; then
            echo "WARN: skipping symlinked install.py for $name"
        elif [ -f "$inst" ]; then
            has_inst=1
        fi
        [ "$has_reqs" -eq 1 ] || [ "$has_inst" -eq 1 ] || continue
        # Content signature; changes when a pack's requirements or install.py change.
        sig="$(node_dep_signature "$dir")"
        hashfile="$NODE_DEPS_STATE_DIR/$name.hash"
        if [ "${FORCE_NODE_REQS:-}" != "1" ] && [ -f "$hashfile" ] && [ "$(cat "$hashfile")" = "$sig" ]; then
            continue
        fi
        if [ "$has_reqs" -eq 1 ]; then
            echo "Installing requirements for $name..."
            pip install --requirement "$reqs" || echo "WARN: requirements install failed for $name (continuing)"
        fi
        if [ "$has_inst" -eq 1 ]; then
            if [ "${ALLOW_RUNTIME_INSTALL_PY:-1}" = "1" ]; then
                echo "Running install.py for $name..."
                ( cd "$dir" && python install.py ) || echo "WARN: install.py failed for $name (continuing)"
            else
                echo "Skipping install.py for $name (ALLOW_RUNTIME_INSTALL_PY=${ALLOW_RUNTIME_INSTALL_PY})."
            fi
        fi
        echo "$sig" > "$hashfile"
    done
}

# Re-assert a protobuf runtime new enough for the baked stack, AFTER the custom-node install loop.
# Some user-added packs pin an old protobuf in their requirements.txt (e.g. comfyui-rmbg pins
# protobuf<6) and downgrade it on every fresh boot. The baked stack — onnx, tensorboard, and packs
# like WanVideoWrapper's FantasyPortrait — ships generated code targeting protobuf gencode 6.31.1,
# and protobuf <6.33.5 is affected by CVE-2026-0994 (JSON recursion DoS).
# An image-level pin can't survive the loop, so we correct it here instead of disabling the loop.
# Runs as root (same as the loop). Cheap no-op when protobuf is already >= the floor or absent.
PROTOBUF_MIN_VERSION="${PROTOBUF_MIN_VERSION:-6.33.5}"
ensure_protobuf_runtime() {
    if python - "$PROTOBUF_MIN_VERSION" <<'PY'
import sys
try:
    from importlib.metadata import version
    cur = tuple(int(p) for p in version("protobuf").split(".")[:3])
    floor = tuple(int(p) for p in sys.argv[1].split(".")[:3])
    sys.exit(0 if cur >= floor else 1)
except Exception:
    sys.exit(0)  # protobuf absent or unparsable: nothing to re-assert
PY
    then
        return 0
    fi
    echo "Re-asserting protobuf>=$PROTOBUF_MIN_VERSION (a custom-node pack downgraded it)..."
    pip install --no-cache-dir "protobuf>=$PROTOBUF_MIN_VERSION" \
        || echo "WARN: could not re-assert protobuf>=$PROTOBUF_MIN_VERSION (continuing)"
}

# Map a baked pack directory name to its seeding category (audio|video|helper|llm|texture|3d), or "" if
# uncategorized. Categories let a user disable a whole class of baked packs via SEED_{CAT}_NODES
# without touching the others. Adding a baked pack (in the Dockerfile) should add it here too.
baked_node_category() {
    case "$1" in
        TTS-Audio-Suite|ComfyUI-MMAudio) echo audio ;;
        ComfyUI-WanVideoWrapper|ComfyUI-VideoHelperSuite|ComfyUI-Frame-Interpolation) echo video ;;
        ComfyUI-KJNodes|ComfyUI_essentials|ComfyUI_HuggingFace_Downloader|ComfyUI-GGUF) echo helper ;;
        comfyui-ollama) echo llm ;;
        comfyui-advanced-tiling|ComfyUI-Universal-Seamless-Tiles) echo texture ;;
        ComfyUI-Direct3D-S2) echo 3d ;;
        *) echo "" ;;
    esac
}

# Whether a seeding category is enabled. Each SEED_{AUDIO,VIDEO,HELPER,LLM,TEXTURE,3D}_NODES defaults to 1.
# The 3d pack is only baked into the -3d image, so SEED_3D_NODES is a no-op elsewhere.
# An uncategorized pack ("") is always enabled — it is gated only by the master SEED_BAKED_NODES.
category_enabled() {
    case "$1" in
        audio)  [ "${SEED_AUDIO_NODES:-1}"  = "1" ] ;;
        video)  [ "${SEED_VIDEO_NODES:-1}"  = "1" ] ;;
        helper) [ "${SEED_HELPER_NODES:-1}" = "1" ] ;;
        llm)    [ "${SEED_LLM_NODES:-1}"    = "1" ] ;;
        texture) [ "${SEED_TEXTURE_NODES:-1}" = "1" ] ;;
        3d)     [ "${SEED_3D_NODES:-1}"     = "1" ] ;;
        *)      return 0 ;;
    esac
}

# Other directory names a baked pack may already live under: a git clone named after the repo
# (baked names follow Manager's install dir — the cnr id when the pack has one). Seeding skips the
# pack when any name is present, enabled or in Manager's .disabled/, so it is never loaded twice.
baked_pack_aliases() {
    case "$1" in
        comfyui-advanced-tiling) echo ComfyUI-AdvancedTiling ;;
        ComfyUI-Universal-Seamless-Tiles) echo universal-seamless-tiles ;;
    esac
}

# Print the first existing install of a baked pack (its own name or an alias, enabled or disabled).
baked_pack_installed_at() {
    local n
    for n in "$1" $(baked_pack_aliases "$1"); do
        if [ -e "$CUSTOM_NODES_DIR/$n" ]; then echo "$CUSTOM_NODES_DIR/$n"; return 0; fi
        if [ -e "$CUSTOM_NODES_DIR/.disabled/$n" ]; then echo "$CUSTOM_NODES_DIR/.disabled/$n"; return 0; fi
    done
    return 1
}

# Re-assert runtime-user ownership on a seeded baked pack. custom_nodes is in CHOWN_EXCLUDE (never
# bulk-chowned) and seeding runs as root, so without this the pack lands/stays root-owned and the
# runtime user can't write pack state (.git/.cnr-id, TTS caches) — Manager logs "unable to create
# file" every boot. Numeric IDs work before useradd; the guard makes it a no-op in pure-root mode.
# Idempotent (metadata-only), so it is safe to run on both freshly-copied and pre-existing packs.
ensure_pack_owner() {
    local dest="$1"
    if [ -n "${USER_ID:-}" ] && [ -n "${GROUP_ID:-}" ]; then
        chown -R "$USER_ID:$GROUP_ID" "$dest" 2>/dev/null || true
    fi
}

# Copy the baked node packs from the (non-mounted) staging dir into the live custom_nodes mount.
# Runs BEFORE bootstrap/requirements so their deps are considered on the same boot. Idempotent:
# an existing dir (a user's own copy or a prior seed) is left untouched, never clobbered — but its
# ownership IS re-asserted, so packs seeded by an older (pre-chown) image get repaired on redeploy.
# On by default; SEED_BAKED_NODES=0 disables ALL seeding, and each SEED_{category}_NODES=0
# disables just that category. This is a local copy from the image — no git/network involved.
seed_baked_nodes() {
    if [ "${SEED_BAKED_NODES:-1}" != "1" ]; then
        echo "SEED_BAKED_NODES=${SEED_BAKED_NODES:-1} — skipping all baked node seeding."
        return 0
    fi
    [ -d "$BAKED_NODES_DIR" ] || return 0
    mkdir -p "$CUSTOM_NODES_DIR"
    local src name dest pack_cat existing
    for src in "$BAKED_NODES_DIR"/*; do
        [ -d "$src" ] || continue
        name="$(basename "$src")"
        pack_cat="$(baked_node_category "$name")"
        if ! category_enabled "$pack_cat"; then
            echo "Skipping baked pack $name (category '${pack_cat:-uncategorized}' disabled via SEED_*_NODES)."
            continue
        fi
        dest="$CUSTOM_NODES_DIR/$name"
        if existing="$(baked_pack_installed_at "$name")"; then
            # Present already (user's own copy, a Manager install, or a prior seed). Don't clobber
            # the tree, but DO repair ownership: a pack seeded by an older image predates the chown
            # below and is still root-owned, which is exactly the .git/.cnr-id "unable to create file" case.
            ensure_pack_owner "$existing"
            continue
        fi
        echo "Seeding baked node pack $name into custom_nodes..."
        cp -a "$src" "$dest"
        ensure_pack_owner "$dest"
    done
}

# Pre-seed on-boot node-dep markers for the baked packs (run at BUILD time). Their Python deps are
# baked into the image, so the on-boot install loop should treat them as already satisfied and skip
# the (heavy) reinstall on every boot/recreate. Markers live in the image layer, so they persist.
write_baked_node_markers() {
    [ -d "$BAKED_NODES_DIR" ] || return 0
    mkdir -p "$NODE_DEPS_STATE_DIR"
    local src name
    for src in "$BAKED_NODES_DIR"/*; do
        [ -d "$src" ] || continue
        name="$(basename "$src")"
        [ -f "$src/requirements.txt" ] || [ -f "$src/install.py" ] || continue
        node_dep_signature "$src" > "$NODE_DEPS_STATE_DIR/$name.hash"
    done
}

# Create the persistent lazy-download cache dirs under the models mount. Env HF_HOME/TORCH_HOME
# (set in the Dockerfile) point here, so engine/HF weights land on a bind mount and survive recreate.
create_cache_dirs() {
    mkdir -p "${HF_HOME:-$HF_CACHE_DIR/huggingface}" "${TORCH_HOME:-$HF_CACHE_DIR/torch}" \
             "${PIP_CACHE_DIR:-$HF_CACHE_DIR/pip}"
    # The on-boot custom-node install loop runs pip as root; pip refuses (and disables) a cache dir
    # it does not own, warning "not owned or is not writable by the current user ... use sudo's -H".
    # This cache is root-only (the runtime user never runs pip), so keep it root-owned — repairing
    # any dir a prior image chowned to the runtime user (which is what silently disabled the cache).
    chown 0:0 "${PIP_CACHE_DIR:-$HF_CACHE_DIR/pip}" 2>/dev/null || true
}

# Clone the supported node packs into custom_nodes when the user opts in with
# BOOTSTRAP_NODES=1. Runs before install_node_requirements so freshly-cloned packs'
# requirements get installed on the same first boot. Script path and manifest are
# overridable for tests; a missing script warns but never crashes boot.
maybe_bootstrap_nodes() {
    if [ "${BOOTSTRAP_NODES:-}" != "1" ]; then
        return 0
    fi
    local script="${BOOTSTRAP_SCRIPT:-/opt/scripts/bootstrap-nodes.sh}"
    if [ ! -f "$script" ]; then
        echo "BOOTSTRAP_NODES=1 but bootstrap script not found at $script; skipping."
        return 0
    fi
    export NODE_MANIFEST="${NODE_MANIFEST:-/opt/scripts/node-manifest.txt}"
    export CUSTOM_NODES_DIR
    echo "Bootstrapping node packs (BOOTSTRAP_NODES=1)..."
    bash "$script"
}

# Replace an INI key's line in $file, or append it under [default] if absent.
_set_ini_key() {
    local file="$1" key="$2" val="$3"
    if grep -qE "^${key}[[:space:]]*=" "$file"; then
        sed -i "s|^${key}[[:space:]]*=.*|${key} = ${val}|" "$file"
    else
        printf '%s = %s\n' "$key" "$val" >> "$file"
    fi
}

# Seed a Manager config at the path Manager v4 actually reads
# (folder_paths.get_system_user_directory("manager") -> user/__manager/config.ini),
# but only when no config exists yet, so a user's own config is never clobbered.
# The security_level/network_mode are env-overridable (default weak/public) so the
# MCP's arbitrary-URL installs work out of the box while a stricter posture stays
# one env var away.
seed_manager_config() {
    local dest_dir="$COMFYUI_DIR/user/__manager"
    local dest="$dest_dir/config.ini"
    mkdir -p "$dest_dir"
    if [ ! -f "$dest" ]; then
        if [ -f "$MANAGER_CONFIG_SRC" ]; then
            cp "$MANAGER_CONFIG_SRC" "$dest"
        else
            printf '[default]\n' > "$dest"
        fi
    fi
    # Manager v4 reads network_mode/security_level ONLY from this file, cached on first read, so we
    # enforce them here (before main.py). personal_cloud + normal is the only combo that unlocks the
    # install/model management API on a non-loopback (--listen 0.0.0.0) box. Env-overridable, and
    # enforced EVERY boot so a stale value from a prior image (e.g. public) is corrected on redeploy.
    # Any other user keys already in the file are left untouched.
    local level="${MANAGER_SECURITY_LEVEL:-normal}"
    local netmode="${MANAGER_NETWORK_MODE:-personal_cloud}"
    local allow_git="${MANAGER_ALLOW_GIT_URL_INSTALL:-False}"
    local allow_pip="${MANAGER_ALLOW_PIP_INSTALL:-False}"
    _set_ini_key "$dest" security_level "$level"
    _set_ini_key "$dest" network_mode "$netmode"
    _set_ini_key "$dest" allow_git_url_install "$allow_git"
    _set_ini_key "$dest" allow_pip_install "$allow_pip"
    echo "Manager config enforced at $dest (security_level=$level, network_mode=$netmode, allow_git_url_install=$allow_git, allow_pip_install=$allow_pip)."
    align_manager_channel "$dest"
}

# Print the URL of Manager's 'default' channel: MANAGER_CHANNEL_URL, else the user's channels.list
# (what Manager reads), else the template shipped with the pinned Manager. Empty if none is found.
manager_default_channel_url() {
    if [ -n "${MANAGER_CHANNEL_URL:-}" ]; then
        echo "$MANAGER_CHANNEL_URL"
        return 0
    fi
    local f
    for f in "$COMFYUI_DIR/user/__manager/channels.list" "$MANAGER_SRC/comfyui_manager/channels.list.template"; do
        if [ -f "$f" ]; then
            sed -n 's/^default:://p' "$f" | head -n 1 | tr -d '\r'
            return 0
        fi
    done
}

# Keep Manager's node lists fresh. In pip-package mode Manager 4.2.x never fetches a list on lookup:
# it reads user/__manager/cache/<hash(channel/file)>_<file>, else the list bundled in the wheel. Its
# boot thread refreshes that cache (skipped when network_mode=offline, errors logged, not fatal) but
# keys it on config channel_url — by default the legacy ltdrdata URL — while installs look up the
# 'default' channel (the Comfy-Org URL). The hashes never match, so installs see the stale bundled
# list. Pointing channel_url at the 'default' channel and keying the refresh on it closes the gap.
align_manager_channel() {
    local cfg="$1" url
    url="$(manager_default_channel_url)"
    if [ -z "$url" ]; then
        echo "WARN: no Manager 'default' channel found; leaving channel_url unchanged."
        return 0
    fi
    _set_ini_key "$cfg" channel_url "$url"
    _set_ini_key "$cfg" default_cache_as_channel_url True
    echo "Manager channel_url aligned to the 'default' channel ($url)."
}

# Transform the ComfyUI arg list for the sage-attention toggle. When USE_SAGE_ATTENTION=1,
# drop any --use-pytorch-cross-attention (sage replaces it) and append --use-sage-attention.
# Otherwise echo the args unchanged. Prints one arg per line (consumed via mapfile).
apply_sage_attention() {
    if [ "${USE_SAGE_ATTENTION:-0}" != "1" ]; then
        (( $# )) && printf '%s\n' "$@"
        return 0
    fi
    local a
    for a in "$@"; do
        [ "$a" = "--use-pytorch-cross-attention" ] && continue
        printf '%s\n' "$a"
    done
    printf '%s\n' "--use-sage-attention"
}

# TTS-Audio-Suite's MOSS-SoundEffect v2 uses sageattn whenever the module imports, inside
# model_fn_wan_video's @torch.compile(fullgraph=True). sageattn calls torch.cuda.device_count(),
# a graph break, so every MOSS render fails on the -sage image. Force its SDPA branch in the live
# copy (seeding never overwrites it, and Manager updates restore it, so this runs every boot).
# The same function also compiles with triton.cudagraphs=True; Inductor's cudagraph trees call
# checkPoolLiveAllocations, which ComfyUI's cudaMallocAsync allocator doesn't implement, so turn
# cudagraphs off for MOSS only (fullgraph stays; --disable-cuda-malloc would hit every workflow).
# Rewritten in place to keep the runtime user's ownership; a no-op if upstream changes the line.
patch_moss_sfx_sage() {
    local moss="engines/moss_soundeffect_v2/impl/moss_soundeffect_v2/diffsynth"
    local root f patched
    for root in "$CUSTOM_NODES_DIR/TTS-Audio-Suite" "$CUSTOM_NODES_DIR/.disabled/TTS-Audio-Suite"; do
        [ -d "$root" ] && [ ! -L "$root" ] || continue
        f="$root/$moss/models/wan_video_dit.py"
        if [ -f "$f" ] && [ ! -L "$f" ] && grep -q '^    SAGE_ATTN_AVAILABLE = True$' "$f"; then
            patched="$(sed 's/^    SAGE_ATTN_AVAILABLE = True$/    SAGE_ATTN_AVAILABLE = False  # comfyui-docker: sageattn breaks fullgraph torch.compile/' "$f")"
            printf '%s\n' "$patched" > "$f"
            echo "Patched MOSS-SoundEffect v2 to use SDPA instead of SageAttention: $f"
        fi
        f="$root/$moss/pipelines/wan_audio.py"
        if [ -f "$f" ] && [ ! -L "$f" ] && grep -q '^@torch.compile(options={"triton.cudagraphs": True}, fullgraph=True)$' "$f"; then
            patched="$(sed 's/^@torch.compile(options={"triton.cudagraphs": True}, fullgraph=True)$/@torch.compile(options={"triton.cudagraphs": False}, fullgraph=True)  # comfyui-docker: cudagraphs need the native allocator, not cudaMallocAsync/' "$f")"
            printf '%s\n' "$patched" > "$f"
            echo "Patched MOSS-SoundEffect v2 to disable Inductor cudagraphs: $f"
        fi
    done
}

# TTS-Audio-Suite #366 (fixed upstream in 5.9.3, 10c1f520): isolated workers add the suite root to
# sys.path only if it is missing. The launcher copies the parent's sys.path order into the worker,
# so an inherited entry with its own `utils` (ComfyUI's utils/, Step EditX's utils.py, ...) can sit
# ahead of the suite root, shadow the suite's utils package, and the worker dies at import
# ("Worker closed the response stream unexpectedly"). Make the insert unconditional so the suite
# root is always first. Rewritten in place to keep the runtime user's ownership; a no-op once
# upstream's fix (no guard line) is installed. Runs every boot for the same reason as the MOSS patch.
patch_tts_worker_import_precedence() {
    local root f patched
    for root in "$CUSTOM_NODES_DIR/TTS-Audio-Suite" "$CUSTOM_NODES_DIR/.disabled/TTS-Audio-Suite"; do
        [ -d "$root" ] && [ ! -L "$root" ] || continue
        for f in "$root"/utils/runtimes/workers/*_worker.py; do
            if [ -f "$f" ] && [ ! -L "$f" ] && grep -q '^if str(PROJECT_ROOT) not in sys.path:$' "$f"; then
                patched="$(sed 's/^if str(PROJECT_ROOT) not in sys.path:$/if True:  # comfyui-docker: suite utils first (TTS-Audio-Suite #366)/' "$f")"
                printf '%s\n' "$patched" > "$f"
                echo "Patched TTS worker import precedence: $f"
            fi
        done
    done
}

main() {
    echo "Creating model directories..."
    create_model_dirs
    echo "Creating persistent model/HF cache directories..."
    create_cache_dirs
    # Point pip at the persistent cache (under the models mount) so the on-boot node-dep reinstall
    # after a container recreate reuses downloaded wheels instead of re-fetching them. Runtime-only
    # (never a Dockerfile ENV) so the build doesn't bake its own pip cache into the image layer.
    export PIP_CACHE_DIR="${PIP_CACHE_DIR:-$HF_CACHE_DIR/pip}"
    echo "Removing any stale v3 ComfyUI Manager from custom_nodes..."
    remove_stale_manager
    echo "Seeding Manager config (if absent)..."
    seed_manager_config
    echo "Seeding baked node packs into custom_nodes..."
    seed_baked_nodes
    echo "Bootstrapping node packs (if opted in)..."
    maybe_bootstrap_nodes
    echo "Installing custom-node requirements (once)..."
    install_node_requirements
    patch_moss_sfx_sage
    patch_tts_worker_import_precedence
    # A user pack in the loop above may have downgraded protobuf below what the baked stack's
    # generated code (onnx/tensorboard/FantasyPortrait, gencode 6.31.1) needs. Correct it now.
    ensure_protobuf_runtime

    mapfile -t COMFY_ARGS < <(apply_sage_attention "$@")

    if [ -z "${USER_ID:-}" ] || [ -z "${GROUP_ID:-}" ]; then
        echo "Running container as $(id -un)..."
        exec /opt/conda/bin/python main.py \
            --port 8188 --listen 0.0.0.0 --disable-auto-launch --enable-manager "${COMFY_ARGS[@]}"
    fi

    echo "Setting up non-root user ${USER_ID}:${GROUP_ID}..."
    getent group "$GROUP_ID" >/dev/null 2>&1 || groupadd --gid "$GROUP_ID" comfyui-user
    id -u "$USER_ID" >/dev/null 2>&1 || useradd --uid "$USER_ID" --gid "$GROUP_ID" --create-home comfyui-user
    chown_app_dirs "$USER_ID" "$GROUP_ID"
    export PATH="$PATH:/home/comfyui-user/.local/bin"

    echo "Running container as comfyui-user (${USER_ID}:${GROUP_ID})..."
    exec sudo --set-home --preserve-env=PATH --user "#${USER_ID}" \
        /opt/conda/bin/python main.py \
            --port 8188 --listen 0.0.0.0 --disable-auto-launch --enable-manager "${COMFY_ARGS[@]}"
}

# Only run when executed directly, not when sourced by tests.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
