#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/lib.sh"
# Source the entrypoint WITHOUT running main (guarded in the script).
. "$HERE/../source/entrypoint.sh"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

# Manager v4 is a pip-installed package activated by --enable-manager, NOT a v3 symlink into
# custom_nodes (ComfyUI rejects that path as IMPORT FAILED). remove_stale_manager must therefore
# purge any stale v3 ComfyUI-Manager from the custom_nodes mount and create NO symlink.

# Case A: a real stale ComfyUI-Manager dir is backed up to .bak; NO symlink is created.
MANAGER_SRC="$workdir/baked-manager"; mkdir -p "$MANAGER_SRC"; echo v4 > "$MANAGER_SRC/marker"
CUSTOM_NODES_DIR="$workdir/custom_nodes"; mkdir -p "$CUSTOM_NODES_DIR/ComfyUI-Manager"
echo v3 > "$CUSTOM_NODES_DIR/ComfyUI-Manager/legacy"
remove_stale_manager
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Manager" ]' "stale dir removed from custom_nodes"
assert_true '[ ! -L "$CUSTOM_NODES_DIR/ComfyUI-Manager" ]' "no symlink pointing at baked manager created"
assert_true '[ -f "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak/legacy" ]' "old 3.x dir preserved in .bak"

# Case B: an existing (v3) symlink is removed, not recreated, and no .bak is made.
rm -rf "$workdir/custom_nodes"; CUSTOM_NODES_DIR="$workdir/custom_nodes"; mkdir -p "$CUSTOM_NODES_DIR"
ln -s /some/old/path "$CUSTOM_NODES_DIR/ComfyUI-Manager"
remove_stale_manager
assert_true '[ ! -L "$CUSTOM_NODES_DIR/ComfyUI-Manager" ]' "existing symlink removed"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak" ]' "no .bak created for a symlink"

# Case C: stale dir when a .bak already exists → stale copy dropped, existing .bak untouched.
rm -rf "$workdir/custom_nodes"; CUSTOM_NODES_DIR="$workdir/custom_nodes"; mkdir -p "$CUSTOM_NODES_DIR/ComfyUI-Manager"
mkdir -p "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak"; echo keep > "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak/keep"
remove_stale_manager
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Manager" ]' "stale dir dropped even when .bak exists"
assert_true '[ -f "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak/keep" ]' "pre-existing .bak left intact"

# --- Task 4: dirs_to_chown excludes the big bind mounts ---
COMFYUI_DIR="$workdir/opt/comfyui"; MANAGER_SRC="$workdir/opt/comfyui-manager"
mkdir -p "$COMFYUI_DIR"/{models,output,input,custom_nodes,web,comfy,app} "$MANAGER_SRC"
chown_list="$(dirs_to_chown)"
assert_true 'echo "$chown_list" | grep -qx "$MANAGER_SRC"' "chowns the baked manager"
assert_true 'echo "$chown_list" | grep -qx "$COMFYUI_DIR/web"' "chowns the app web dir"
assert_true '! echo "$chown_list" | grep -qx "$COMFYUI_DIR/models"' "does NOT chown the models mount"
assert_true '! echo "$chown_list" | grep -qx "$COMFYUI_DIR/output"' "does NOT chown the output mount"
assert_true '! echo "$chown_list" | grep -qx "$COMFYUI_DIR/input"' "does NOT chown the input mount"
assert_true '! echo "$chown_list" | grep -qx "$COMFYUI_DIR/custom_nodes"' "does NOT chown the custom_nodes mount"

# --- Node deps: per-pack hash marker in an EPHEMERAL state dir; reinstalls after recreate ---
CUSTOM_NODES_DIR="$workdir/cn2"; mkdir -p "$CUSTOM_NODES_DIR/PackA"
echo "somepkg==1.0" > "$CUSTOM_NODES_DIR/PackA/requirements.txt"
mkdir -p "$CUSTOM_NODES_DIR/PackB"; printf 'open("%s","w")\n' "$workdir/installpy.marker" > "$CUSTOM_NODES_DIR/PackB/install.py"
# remove_stale_manager backs a v3 Manager clone up to ComfyUI-Manager.bak; that backup is never
# loaded by ComfyUI, so the install loop must skip it instead of reinstalling its deps every boot.
mkdir -p "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak"; echo "matrix-nio==0.0" > "$CUSTOM_NODES_DIR/ComfyUI-Manager.bak/requirements.txt"
NODE_DEPS_STATE_DIR="$workdir/state"          # ephemeral (NOT under the custom_nodes mount)
pipbin="$workdir/bin"; mkdir -p "$pipbin"
cat > "$pipbin/pip"    <<'EOF'
#!/usr/bin/env bash
echo "$@" >> "$PIP_LOG"
EOF
cat > "$pipbin/python" <<'EOF'
#!/usr/bin/env bash
echo "$@" >> "$PY_LOG"
EOF
chmod +x "$pipbin/pip" "$pipbin/python"
export PIP_LOG="$workdir/pip.log"; : > "$PIP_LOG"
export PY_LOG="$workdir/py.log";   : > "$PY_LOG"

PATH="$pipbin:$PATH" FORCE_NODE_REQS="" install_node_requirements
assert_eq "1" "$(grep -c 'PackA/requirements.txt' "$PIP_LOG")" "PackA reqs installed on first run"
assert_eq "1" "$(grep -c 'install.py' "$PY_LOG")"              "PackB install.py run on first run"
assert_eq "0" "$(grep -c 'ComfyUI-Manager.bak/requirements.txt' "$PIP_LOG")" "Manager .bak backup deps NOT installed"
assert_true '[ ! -f "$NODE_DEPS_STATE_DIR/ComfyUI-Manager.bak.hash" ]' "Manager .bak backup not tracked"
assert_true '[ -f "$NODE_DEPS_STATE_DIR/PackA.hash" ]'         "PackA hash marker written"
PATH="$pipbin:$PATH" FORCE_NODE_REQS="" install_node_requirements
assert_eq "1" "$(grep -c 'PackA/requirements.txt' "$PIP_LOG")" "unchanged pack is a no-op second run"

# Simulate container RECREATE: the ephemeral state dir is gone -> reinstall
rm -rf "$NODE_DEPS_STATE_DIR"
PATH="$pipbin:$PATH" FORCE_NODE_REQS="" install_node_requirements
assert_eq "2" "$(grep -c 'PackA/requirements.txt' "$PIP_LOG")" "recreate (state wiped) reinstalls PackA"

PATH="$pipbin:$PATH" FORCE_NODE_REQS="1" install_node_requirements
assert_eq "3" "$(grep -c 'PackA/requirements.txt' "$PIP_LOG")" "FORCE_NODE_REQS reinstalls"

# A failing pip must NOT crash the loop (resilience)
cat > "$pipbin/pip" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$pipbin/pip"; rm -rf "$NODE_DEPS_STATE_DIR"
PATH="$pipbin:$PATH" FORCE_NODE_REQS="" install_node_requirements && rc=0 || rc=$?
assert_eq "0" "$rc" "loop survives a failing pip install"

# --- Manager config is ENFORCED every boot from env (default personal_cloud / normal) ---
# NOTE: Manager v4 reads its config ONLY from get_system_user_directory("manager"),
# i.e. "$COMFYUI_DIR/user/__manager/config.ini", cached on first read. network_mode/security_level
# have no env/CLI override in Manager, so the entrypoint enforces them here before main.py.
# personal_cloud + normal is the only combo that unlocks the v4 install/model API on a 0.0.0.0 box.
COMFYUI_DIR="$workdir/opt_mgr_default"; mkdir -p "$COMFYUI_DIR"
MANAGER_CONFIG_SRC="$workdir/tmpl.ini"; printf '[default]\nsecurity_level = weak\nnetwork_mode = public\n' > "$MANAGER_CONFIG_SRC"
( unset MANAGER_SECURITY_LEVEL MANAGER_NETWORK_MODE; seed_manager_config )
cfg="$COMFYUI_DIR/user/__manager/config.ini"
assert_true '[ -f "$cfg" ]' "config seeded when absent"
assert_eq "normal"         "$(sed -n 's/^security_level = //p' "$cfg")" "default security_level is normal"
assert_eq "personal_cloud" "$(sed -n 's/^network_mode = //p'   "$cfg")" "default network_mode is personal_cloud"

# override via env
COMFYUI_DIR="$workdir/opt_mgr_override"; mkdir -p "$COMFYUI_DIR"
MANAGER_SECURITY_LEVEL="weak" MANAGER_NETWORK_MODE="public" seed_manager_config
cfg="$COMFYUI_DIR/user/__manager/config.ini"
assert_eq "weak"   "$(sed -n 's/^security_level = //p' "$cfg")" "MANAGER_SECURITY_LEVEL overrides"
assert_eq "public" "$(sed -n 's/^network_mode = //p'   "$cfg")" "MANAGER_NETWORK_MODE overrides"

# ENFORCED even when a config already exists: a stale public flips to the default on redeploy,
# but unrelated user keys are preserved.
COMFYUI_DIR="$workdir/opt_mgr_stale"; mkdir -p "$COMFYUI_DIR/user/__manager"
printf '[default]\nsecurity_level = strong\nnetwork_mode = public\nsome_user_key = keep\n' > "$COMFYUI_DIR/user/__manager/config.ini"
( unset MANAGER_SECURITY_LEVEL MANAGER_NETWORK_MODE; seed_manager_config )
cfg="$COMFYUI_DIR/user/__manager/config.ini"
assert_eq "normal"         "$(sed -n 's/^security_level = //p' "$cfg")" "stale security_level corrected to normal"
assert_eq "personal_cloud" "$(sed -n 's/^network_mode = //p'   "$cfg")" "stale network_mode corrected to personal_cloud"
assert_true 'grep -qx "some_user_key = keep" "$cfg"' "unrelated user keys preserved"

# --- Fix: maybe_bootstrap_nodes only runs the bootstrap when opted in ---
# Inject a fake bootstrap script that just touches a marker file.
bs_dir="$workdir/bootstrap"; mkdir -p "$bs_dir"
fake_script="$bs_dir/fake-bootstrap.sh"
marker="$bs_dir/marker"
cat > "$fake_script" <<'EOF'
#!/usr/bin/env bash
touch "$BOOTSTRAP_MARKER"
EOF
chmod +x "$fake_script"
export BOOTSTRAP_MARKER="$marker"

# (1) BOOTSTRAP_NODES unset -> no bootstrap, marker absent.
rm -f "$marker"
( unset BOOTSTRAP_NODES; BOOTSTRAP_SCRIPT="$fake_script" maybe_bootstrap_nodes )
assert_true '[ ! -e "$marker" ]' "bootstrap NOT run when BOOTSTRAP_NODES unset"

# (2) BOOTSTRAP_NODES=1 -> bootstrap runs, marker created.
rm -f "$marker"
BOOTSTRAP_NODES=1 BOOTSTRAP_SCRIPT="$fake_script" maybe_bootstrap_nodes
assert_true '[ -e "$marker" ]' "bootstrap run when BOOTSTRAP_NODES=1"

# --- Sage: apply_sage_attention transforms the ComfyUI arg list ---
# (off) args pass through unchanged, no sage flag.
out="$( unset USE_SAGE_ATTENTION; apply_sage_attention --reserve-vram 1 )"
assert_true '! printf "%s" "$out" | grep -q -- "--use-sage-attention"' "toggle off: no --use-sage-attention added"
assert_eq "$(printf '%s\n' --reserve-vram 1)" "$out" "toggle off: args unchanged"

# (on) appends --use-sage-attention.
out="$( USE_SAGE_ATTENTION=1 apply_sage_attention --reserve-vram 1 )"
assert_true 'printf "%s\n" "$out" | grep -qx -- "--use-sage-attention"' "toggle on: --use-sage-attention appended"
assert_true 'printf "%s\n" "$out" | grep -qx -- "--reserve-vram"' "toggle on: other args preserved"

# (on) drops the redundant cross-attention flag.
out="$( USE_SAGE_ATTENTION=1 apply_sage_attention --use-pytorch-cross-attention --reserve-vram 1 )"
assert_true '! printf "%s\n" "$out" | grep -qx -- "--use-pytorch-cross-attention"' "toggle on: cross-attention flag dropped"
assert_true 'printf "%s\n" "$out" | grep -qx -- "--use-sage-attention"' "toggle on: sage flag present when cross-attention was passed"

# (on) no user args -> exactly the sage flag.
out="$( USE_SAGE_ATTENTION=1 apply_sage_attention )"
assert_eq "--use-sage-attention" "$out" "toggle on, no args: exactly the sage flag"

# (explicit 0) treated as off.
out="$( USE_SAGE_ATTENTION=0 apply_sage_attention --cpu )"
assert_true '! printf "%s" "$out" | grep -q -- "--use-sage-attention"' "USE_SAGE_ATTENTION=0 is off"

# --- Task 1: seed_baked_nodes copies baked packs into custom_nodes, never clobbering ---
BAKED_NODES_DIR="$workdir/baked"; mkdir -p "$BAKED_NODES_DIR/PackX" "$BAKED_NODES_DIR/PackY"
echo "req" > "$BAKED_NODES_DIR/PackX/requirements.txt"
echo "code" > "$BAKED_NODES_DIR/PackY/node.py"
CUSTOM_NODES_DIR="$workdir/cn_seed"; mkdir -p "$CUSTOM_NODES_DIR/PackY"
echo "USER-EDIT" > "$CUSTOM_NODES_DIR/PackY/node.py"   # pre-existing user copy must win
seed_baked_nodes
assert_true '[ -f "$CUSTOM_NODES_DIR/PackX/requirements.txt" ]' "seeds a baked pack that is absent"
assert_eq "USER-EDIT" "$(cat "$CUSTOM_NODES_DIR/PackY/node.py")" "does NOT clobber an existing pack"

# Idempotent second run makes no change and does not error.
seed_baked_nodes
assert_true '[ -f "$CUSTOM_NODES_DIR/PackX/requirements.txt" ]' "second seed run is idempotent"

# Absent baked dir is a safe no-op.
( BAKED_NODES_DIR="$workdir/nope"; seed_baked_nodes ) && rc=0 || rc=$?
assert_eq "0" "$rc" "seed_baked_nodes no-ops when baked dir is absent"

# Seeding still copies with USER_ID/GROUP_ID set — the chown branch runs (guarded `|| true`, so a
# non-root harness where chown fails does not break the copy). Real ownership is verified on boot.
CUSTOM_NODES_DIR="$workdir/cn_own"; mkdir -p "$CUSTOM_NODES_DIR"
( USER_ID=1000 GROUP_ID=1000; seed_baked_nodes ) && rc=0 || rc=$?
assert_eq "0" "$rc" "seed_baked_nodes succeeds with USER_ID/GROUP_ID set (chown branch)"
assert_true '[ -f "$CUSTOM_NODES_DIR/PackX/requirements.txt" ]' "seeds pack when USER_ID/GROUP_ID set"

# A pack that ALREADY exists (e.g. seeded by an older, pre-chown image) still has its ownership
# re-asserted on redeploy: the existing tree is preserved (not clobbered) AND the chown branch runs
# without error. This is the fix for stale root-owned packs left by earlier images.
CUSTOM_NODES_DIR="$workdir/cn_own_existing"; mkdir -p "$CUSTOM_NODES_DIR/PackX"
echo "PRE-EXISTING" > "$CUSTOM_NODES_DIR/PackX/requirements.txt"
( USER_ID=1000 GROUP_ID=1000; seed_baked_nodes ) && rc=0 || rc=$?
assert_eq "0" "$rc" "seed_baked_nodes re-asserts ownership on an existing pack without error"
assert_eq "PRE-EXISTING" "$(cat "$CUSTOM_NODES_DIR/PackX/requirements.txt")" "existing pack is NOT clobbered while ownership is repaired"

# ensure_pack_owner is a no-op (no error) in pure-root mode when USER_ID/GROUP_ID are unset.
( unset USER_ID GROUP_ID; ensure_pack_owner "$CUSTOM_NODES_DIR/PackX" ) && rc=0 || rc=$?
assert_eq "0" "$rc" "ensure_pack_owner no-ops without USER_ID/GROUP_ID (pure-root mode)"

# node_dep_signature is stable and content-sensitive.
sigdir="$workdir/sigp"; mkdir -p "$sigdir"; echo "a==1" > "$sigdir/requirements.txt"
s1="$(node_dep_signature "$sigdir")"
s2="$(node_dep_signature "$sigdir")"
assert_eq "$s1" "$s2" "node_dep_signature is stable for unchanged content"
echo "a==2" > "$sigdir/requirements.txt"
assert_true '[ "$(node_dep_signature "$sigdir")" != "$s1" ]' "node_dep_signature changes when requirements change"

# --- Task 2: write_baked_node_markers pre-seeds markers so the on-boot loop skips baked packs ---
BAKED_NODES_DIR="$workdir/baked2"; mkdir -p "$BAKED_NODES_DIR/PackReq" "$BAKED_NODES_DIR/PackNone"
echo "dep==1" > "$BAKED_NODES_DIR/PackReq/requirements.txt"
echo "noop"   > "$BAKED_NODES_DIR/PackNone/readme.txt"   # no reqs/install.py -> no marker
NODE_DEPS_STATE_DIR="$workdir/state2"
write_baked_node_markers
assert_true '[ -f "$NODE_DEPS_STATE_DIR/PackReq.hash" ]'   "marker written for a pack with requirements"
assert_true '[ ! -f "$NODE_DEPS_STATE_DIR/PackNone.hash" ]' "no marker for a pack without dep inputs"
assert_eq "$(node_dep_signature "$BAKED_NODES_DIR/PackReq")" "$(cat "$NODE_DEPS_STATE_DIR/PackReq.hash")" \
    "marker equals the pack signature (loop will treat it as satisfied)"

# The seeded pack + pre-seeded marker => install_node_requirements SKIPS it (no pip/python calls).
CUSTOM_NODES_DIR="$workdir/cn_skip"; mkdir -p "$CUSTOM_NODES_DIR"
cp -a "$BAKED_NODES_DIR/PackReq" "$CUSTOM_NODES_DIR/PackReq"
skipbin="$workdir/skipbin"; mkdir -p "$skipbin"
printf '#!/usr/bin/env bash\necho called >> "%s"\n' "$workdir/skip.log" > "$skipbin/pip"
cp "$skipbin/pip" "$skipbin/python"; chmod +x "$skipbin/pip" "$skipbin/python"
: > "$workdir/skip.log"
PATH="$skipbin:$PATH" FORCE_NODE_REQS="" install_node_requirements
assert_eq "0" "$(grep -c called "$workdir/skip.log" 2>/dev/null)" \
    "baked pack with pre-seeded marker is skipped by the on-boot loop"

# --- Task 2: create_cache_dirs makes the persistent HF/torch cache under the models mount ---
COMFYUI_DIR="$workdir/opt2/comfyui"; HF_CACHE_DIR="$COMFYUI_DIR/models/.cache"
unset HF_HOME TORCH_HOME
mkdir -p "$COMFYUI_DIR"
unset PIP_CACHE_DIR
create_cache_dirs
assert_true '[ -d "$HF_CACHE_DIR/huggingface" ]' "huggingface cache dir created under models mount"
assert_true '[ -d "$HF_CACHE_DIR/torch" ]'       "torch cache dir created under models mount"
assert_true '[ -d "$HF_CACHE_DIR/pip" ]'         "pip cache dir created under models mount (persistent pip cache)"

# PIP_CACHE_DIR override is honored (independent of HF_CACHE_DIR).
COMFYUI_DIR="$workdir/opt_pip/comfyui"; HF_CACHE_DIR="$COMFYUI_DIR/models/.cache"; mkdir -p "$COMFYUI_DIR"
PIP_CACHE_DIR="$workdir/custom-pip-cache" create_cache_dirs
assert_true '[ -d "$workdir/custom-pip-cache" ]'   "custom PIP_CACHE_DIR created when overridden"
assert_true '[ ! -d "$HF_CACHE_DIR/pip" ]'         "default pip cache dir NOT created when PIP_CACHE_DIR overridden"

# --- create_cache_dirs honors HF_HOME/TORCH_HOME overrides (independent of HF_CACHE_DIR) ---
COMFYUI_DIR="$workdir/opt3/comfyui"; HF_CACHE_DIR="$COMFYUI_DIR/models/.cache"
mkdir -p "$COMFYUI_DIR"
HF_HOME="$workdir/custom-hf-home"
TORCH_HOME="$workdir/custom-torch-home"
create_cache_dirs
assert_true '[ -d "$HF_HOME" ]'   "custom HF_HOME dir created when overridden"
assert_true '[ -d "$TORCH_HOME" ]' "custom TORCH_HOME dir created when overridden"
assert_true '[ ! -d "$HF_CACHE_DIR/huggingface" ]' "default huggingface cache dir NOT created when HF_HOME overridden"
assert_true '[ ! -d "$HF_CACHE_DIR/torch" ]'       "default torch cache dir NOT created when TORCH_HOME overridden"
unset HF_HOME TORCH_HOME

# --- Category-gated baked-node seeding: master SEED_BAKED_NODES + per-category SEED_*_NODES ---
BAKED_NODES_DIR="$workdir/baked_cat"
for p in TTS-Audio-Suite ComfyUI-WanVideoWrapper ComfyUI-VideoHelperSuite ComfyUI-Frame-Interpolation \
         ComfyUI-KJNodes ComfyUI_essentials ComfyUI_HuggingFace_Downloader comfyui-ollama \
         ComfyUI-Direct3D-S2; do
    mkdir -p "$BAKED_NODES_DIR/$p"; echo x > "$BAKED_NODES_DIR/$p/marker"
done

# Category mapping is correct.
assert_eq "audio"  "$(baked_node_category TTS-Audio-Suite)"                "TTS-Audio-Suite -> audio"
assert_eq "video"  "$(baked_node_category ComfyUI-WanVideoWrapper)"        "WanVideoWrapper -> video"
assert_eq "video"  "$(baked_node_category ComfyUI-Frame-Interpolation)"    "Frame-Interpolation -> video"
assert_eq "helper" "$(baked_node_category ComfyUI-KJNodes)"                "KJNodes -> helper"
assert_eq "helper" "$(baked_node_category ComfyUI_HuggingFace_Downloader)" "HF Downloader -> helper"
assert_eq "llm"    "$(baked_node_category comfyui-ollama)"                 "comfyui-ollama -> llm"
assert_eq "3d"     "$(baked_node_category ComfyUI-Direct3D-S2)"            "Direct3D-S2 -> 3d"
assert_eq ""       "$(baked_node_category SomeUnknownPack)"                "unknown pack -> uncategorized"

# Default (all flags unset): every category seeds.
CUSTOM_NODES_DIR="$workdir/cn_cat_all"; mkdir -p "$CUSTOM_NODES_DIR"
( unset SEED_BAKED_NODES SEED_AUDIO_NODES SEED_VIDEO_NODES SEED_HELPER_NODES; seed_baked_nodes )
assert_true '[ -d "$CUSTOM_NODES_DIR/TTS-Audio-Suite" ]'         "default seeds the audio pack"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-WanVideoWrapper" ]' "default seeds a video pack"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-KJNodes" ]'         "default seeds a helper pack"

# Master switch off: nothing seeds, even with category flags at default.
CUSTOM_NODES_DIR="$workdir/cn_cat_off"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_BAKED_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/TTS-Audio-Suite" ]'         "SEED_BAKED_NODES=0 seeds nothing (audio)"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-WanVideoWrapper" ]' "SEED_BAKED_NODES=0 seeds nothing (video)"

# Video category off: video packs skipped; audio + helper still seed.
CUSTOM_NODES_DIR="$workdir/cn_cat_novideo"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_VIDEO_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-WanVideoWrapper" ]'     "SEED_VIDEO_NODES=0 skips WanVideoWrapper"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-VideoHelperSuite" ]'    "SEED_VIDEO_NODES=0 skips VideoHelperSuite"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Frame-Interpolation" ]' "SEED_VIDEO_NODES=0 skips Frame-Interpolation"
assert_true '[ -d "$CUSTOM_NODES_DIR/TTS-Audio-Suite" ]'              "SEED_VIDEO_NODES=0 still seeds audio"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-KJNodes" ]'             "SEED_VIDEO_NODES=0 still seeds helper"

# Audio category off: TTS skipped; video + helper still seed.
CUSTOM_NODES_DIR="$workdir/cn_cat_noaudio"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_AUDIO_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/TTS-Audio-Suite" ]'        "SEED_AUDIO_NODES=0 skips TTS-Audio-Suite"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-WanVideoWrapper" ]'  "SEED_AUDIO_NODES=0 still seeds video"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI_essentials" ]'       "SEED_AUDIO_NODES=0 still seeds helper"

# LLM category off: comfyui-ollama skipped; audio + video + helper still seed.
CUSTOM_NODES_DIR="$workdir/cn_cat_nollm"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_LLM_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/comfyui-ollama" ]'         "SEED_LLM_NODES=0 skips comfyui-ollama"
assert_true '[ -d "$CUSTOM_NODES_DIR/TTS-Audio-Suite" ]'         "SEED_LLM_NODES=0 still seeds audio"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-KJNodes" ]'         "SEED_LLM_NODES=0 still seeds helper"

# Default (all flags unset) also seeds the llm pack.
CUSTOM_NODES_DIR="$workdir/cn_cat_all_llm"; mkdir -p "$CUSTOM_NODES_DIR"
( unset SEED_BAKED_NODES SEED_AUDIO_NODES SEED_VIDEO_NODES SEED_HELPER_NODES SEED_LLM_NODES; seed_baked_nodes )
assert_true '[ -d "$CUSTOM_NODES_DIR/comfyui-ollama" ]'          "default seeds the llm pack"

# 3D category off: Direct3D-S2 skipped; the other categories still seed.
CUSTOM_NODES_DIR="$workdir/cn_cat_no3d"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_3D_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Direct3D-S2" ]'    "SEED_3D_NODES=0 skips ComfyUI-Direct3D-S2"
assert_true '[ -d "$CUSTOM_NODES_DIR/comfyui-ollama" ]'          "SEED_3D_NODES=0 still seeds llm"

# Default (all flags unset) also seeds the 3d pack.
CUSTOM_NODES_DIR="$workdir/cn_cat_all_3d"; mkdir -p "$CUSTOM_NODES_DIR"
( unset SEED_BAKED_NODES SEED_3D_NODES; seed_baked_nodes )
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-Direct3D-S2" ]'     "default seeds the 3d pack"

# --- ensure_protobuf_runtime: re-assert the protobuf floor AFTER the on-boot custom-node loop ---
# User packs (e.g. comfyui-rmbg pins protobuf<6) downgrade protobuf during install_node_requirements,
# breaking gencode-6.31.1 consumers (onnx, tensorboard, FantasyPortrait). This re-asserts it.
pbin="$workdir/pbbin"; mkdir -p "$pbin"
export PB_PIP_LOG="$workdir/pb_pip.log"
mk_pip() { printf '#!/usr/bin/env bash\necho "$@" >> "%s"\n' "$PB_PIP_LOG" > "$pbin/pip"; chmod +x "$pbin/pip"; }
mk_py()  { printf '#!/usr/bin/env bash\nexit %s\n' "$1" > "$pbin/python"; chmod +x "$pbin/python"; }

# Already satisfied (mock python exits 0) -> no pip re-install.
mk_pip; mk_py 0; : > "$PB_PIP_LOG"
PATH="$pbin:$PATH" ensure_protobuf_runtime
assert_eq "0" "$(grep -c protobuf "$PB_PIP_LOG" 2>/dev/null)" "protobuf already >= floor: no re-install"

# Below floor (mock python exits 1) -> pip re-installs to the floor.
mk_pip; mk_py 1; : > "$PB_PIP_LOG"
PATH="$pbin:$PATH" ensure_protobuf_runtime
assert_eq "1" "$(grep -c 'protobuf>=6.33.5' "$PB_PIP_LOG")" "protobuf below floor: re-installed to >=6.33.5"

# PROTOBUF_MIN_VERSION override is honored.
mk_pip; mk_py 1; : > "$PB_PIP_LOG"
PATH="$pbin:$PATH" PROTOBUF_MIN_VERSION="9.9.9" ensure_protobuf_runtime
assert_true 'grep -q "protobuf>=9.9.9" "$PB_PIP_LOG"' "re-assert honors PROTOBUF_MIN_VERSION override"

# A failing pip must NOT crash boot (resilience), like the requirements loop.
printf '#!/usr/bin/env bash\nexit 1\n' > "$pbin/pip"; chmod +x "$pbin/pip"; mk_py 1
PATH="$pbin:$PATH" ensure_protobuf_runtime && rc=0 || rc=$?
assert_eq "0" "$rc" "ensure_protobuf_runtime survives a failing pip (continues boot)"

# --- Manager node-list freshness: channel_url must equal the 'default' channel URL ---
# Manager 4.2.x in pip mode never fetches lists on lookup; it reads user/__manager/cache/<hash(uri)>_<file>
# or falls back to the list bundled in the wheel. Its boot thread (default_cache_update) DOES refresh
# that cache, but keyed on config channel_url (default: the legacy ltdrdata URL) while installs look up
# the 'default' channel (Comfy-Org URL from channels.list). Different URI -> different hash -> stale
# bundled list. Enforcing channel_url = the 'default' channel URL (and default_cache_as_channel_url)
# makes the boot refresh land exactly where install lookups read.
MANAGER_SRC="$workdir/mgr_src"; mkdir -p "$MANAGER_SRC/comfyui_manager"
printf 'default::https://example.test/template/main\nrecent::https://example.test/template/main/node_db/new\n' \
    > "$MANAGER_SRC/comfyui_manager/channels.list.template"

# (1) No user channels.list -> template's default channel; legacy ltdrdata channel_url corrected.
COMFYUI_DIR="$workdir/opt_mgr_chan"; mkdir -p "$COMFYUI_DIR/user/__manager"
printf '[default]\nchannel_url = https://raw.githubusercontent.com/ltdrdata/ComfyUI-Manager/main\n' > "$COMFYUI_DIR/user/__manager/config.ini"
( unset MANAGER_CHANNEL_URL; seed_manager_config )
cfg="$COMFYUI_DIR/user/__manager/config.ini"
assert_eq "https://example.test/template/main" "$(sed -n 's/^channel_url = //p' "$cfg")" "channel_url aligned to template 'default' channel"
assert_eq "True" "$(sed -n 's/^default_cache_as_channel_url = //p' "$cfg")" "boot cache refresh keyed on channel_url"

# (2) A user channels.list (what Manager actually reads) wins over the template.
printf 'default::https://example.test/user/main\n' > "$COMFYUI_DIR/user/__manager/channels.list"
( unset MANAGER_CHANNEL_URL; seed_manager_config )
assert_eq "https://example.test/user/main" "$(sed -n 's/^channel_url = //p' "$cfg")" "user channels.list 'default' wins over template"

# (3) MANAGER_CHANNEL_URL env overrides both.
MANAGER_CHANNEL_URL="https://example.test/env/main" seed_manager_config
assert_eq "https://example.test/env/main" "$(sed -n 's/^channel_url = //p' "$cfg")" "MANAGER_CHANNEL_URL overrides"

# (4) No channels source at all -> channel keys left untouched, boot does not fail.
COMFYUI_DIR="$workdir/opt_mgr_nochan"; mkdir -p "$COMFYUI_DIR"
( unset MANAGER_CHANNEL_URL; MANAGER_SRC="$workdir/none"; seed_manager_config ) && rc=0 || rc=$?
assert_eq "0" "$rc" "seed_manager_config survives a missing channels source"
assert_true '! grep -q "^channel_url" "$COMFYUI_DIR/user/__manager/config.ini"' "channel_url not invented when no source"

# --- Texture category: the two seamless-tiling packs, gated by SEED_TEXTURE_NODES ---
# Baked under the dir names Manager itself installs to (cnr id for AdvancedTiling, repo name for the
# git-only Universal-Seamless-Tiles), so a Manager-installed copy is recognised, never doubled.
assert_eq "texture" "$(baked_node_category comfyui-advanced-tiling)"          "comfyui-advanced-tiling -> texture"
assert_eq "texture" "$(baked_node_category ComfyUI-Universal-Seamless-Tiles)" "Universal-Seamless-Tiles -> texture"

BAKED_NODES_DIR="$workdir/baked_tex"
for p in comfyui-advanced-tiling ComfyUI-Universal-Seamless-Tiles ComfyUI-KJNodes; do
    mkdir -p "$BAKED_NODES_DIR/$p"; echo baked > "$BAKED_NODES_DIR/$p/marker"
done

CUSTOM_NODES_DIR="$workdir/cn_tex_all"; mkdir -p "$CUSTOM_NODES_DIR"
( unset SEED_BAKED_NODES SEED_TEXTURE_NODES; seed_baked_nodes )
assert_true '[ -d "$CUSTOM_NODES_DIR/comfyui-advanced-tiling" ]'          "default seeds AdvancedTiling"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-Universal-Seamless-Tiles" ]' "default seeds Universal-Seamless-Tiles"

CUSTOM_NODES_DIR="$workdir/cn_tex_off"; mkdir -p "$CUSTOM_NODES_DIR"
SEED_TEXTURE_NODES=0 seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/comfyui-advanced-tiling" ]'          "SEED_TEXTURE_NODES=0 skips AdvancedTiling"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Universal-Seamless-Tiles" ]' "SEED_TEXTURE_NODES=0 skips Universal-Seamless-Tiles"
assert_true '[ -d "$CUSTOM_NODES_DIR/ComfyUI-KJNodes" ]'                    "SEED_TEXTURE_NODES=0 still seeds helper"

# The live box already has AdvancedTiling (Manager nightly install at the same commit): left as is.
CUSTOM_NODES_DIR="$workdir/cn_tex_live"; mkdir -p "$CUSTOM_NODES_DIR/comfyui-advanced-tiling"
echo live > "$CUSTOM_NODES_DIR/comfyui-advanced-tiling/marker"
seed_baked_nodes
assert_eq "live" "$(cat "$CUSTOM_NODES_DIR/comfyui-advanced-tiling/marker")" "existing Manager-installed AdvancedTiling not clobbered"

# A copy under another known name (git clone by repo name, or Manager-disabled) is not doubled.
CUSTOM_NODES_DIR="$workdir/cn_tex_alias"; mkdir -p "$CUSTOM_NODES_DIR/ComfyUI-AdvancedTiling" \
    "$CUSTOM_NODES_DIR/.disabled/ComfyUI-Universal-Seamless-Tiles"
seed_baked_nodes
assert_true '[ ! -e "$CUSTOM_NODES_DIR/comfyui-advanced-tiling" ]'          "AdvancedTiling git clone under repo name -> no second copy"
assert_true '[ ! -e "$CUSTOM_NODES_DIR/ComfyUI-Universal-Seamless-Tiles" ]' "Manager-disabled pack is not re-seeded"

# --- MOSS-SoundEffect v2: keep sageattention out of its fullgraph torch.compile ---
# TTS-Audio-Suite's MOSS SFX v2 picks sageattn whenever the module imports, inside
# model_fn_wan_video's @torch.compile(fullgraph=True). sageattn calls torch.cuda.device_count(),
# a graph break, so every render fails on the -sage image (with or without USE_SAGE_ATTENTION).
# The boot patch forces its SDPA branch on the live custom_nodes copy; other sage users are unaffected.
moss_rel="engines/moss_soundeffect_v2/impl/moss_soundeffect_v2/diffsynth/models/wan_video_dit.py"
moss_src='try:
    from sageattention import sageattn
    SAGE_ATTN_AVAILABLE = True
except ModuleNotFoundError:
    SAGE_ATTN_AVAILABLE = False'
CUSTOM_NODES_DIR="$workdir/cn_moss"; moss_file="$CUSTOM_NODES_DIR/TTS-Audio-Suite/$moss_rel"
mkdir -p "$(dirname "$moss_file")"; printf '%s\n' "$moss_src" > "$moss_file"
moss_inode="$(stat -c %i "$moss_file")"
patch_moss_sfx_sage
assert_true '! grep -q "^    SAGE_ATTN_AVAILABLE = True" "$moss_file"' "MOSS SFX sage import no longer enables sageattn"
assert_eq 2 "$(grep -c "^    SAGE_ATTN_AVAILABLE = False" "$moss_file")" "both MOSS SFX branches fall through to SDPA"
assert_eq "$moss_inode" "$(stat -c %i "$moss_file")" "patched in place (inode, so owner, preserved)"
patch_moss_sfx_sage
assert_eq 1 "$(grep -c "comfyui-docker" "$moss_file")" "patch is idempotent across boots"

# A Manager-disabled copy is patched too; a missing pack or upstream-changed file is a no-op.
CUSTOM_NODES_DIR="$workdir/cn_moss_dis"; moss_file="$CUSTOM_NODES_DIR/.disabled/TTS-Audio-Suite/$moss_rel"
mkdir -p "$(dirname "$moss_file")"; printf '%s\n' "$moss_src" > "$moss_file"
patch_moss_sfx_sage
assert_true '! grep -q "^    SAGE_ATTN_AVAILABLE = True" "$moss_file"' "disabled TTS-Audio-Suite copy patched"
CUSTOM_NODES_DIR="$workdir/cn_moss_none"; mkdir -p "$CUSTOM_NODES_DIR"
assert_true 'patch_moss_sfx_sage' "no TTS-Audio-Suite -> no error"

# --- MOSS-SoundEffect v2: no Inductor CUDA graphs under cudaMallocAsync ---
# model_fn_wan_video compiles with triton.cudagraphs=True; cudagraph trees call
# checkPoolLiveAllocations, which cudaMallocAsync (ComfyUI's allocator) doesn't implement.
moss_wan_rel="engines/moss_soundeffect_v2/impl/moss_soundeffect_v2/diffsynth/pipelines/wan_audio.py"
moss_wan_src='@torch.compile(options={"triton.cudagraphs": True}, fullgraph=True)
def model_fn_wan_video('
CUSTOM_NODES_DIR="$workdir/cn_moss_cg"; moss_wan="$CUSTOM_NODES_DIR/TTS-Audio-Suite/$moss_wan_rel"
mkdir -p "$(dirname "$moss_wan")"; printf '%s\n' "$moss_wan_src" > "$moss_wan"
moss_inode="$(stat -c %i "$moss_wan")"
out="$(patch_moss_sfx_sage)"
assert_true '! grep -q "triton.cudagraphs\": True" "$moss_wan"' "MOSS SFX compile no longer enables cudagraphs"
assert_eq 1 "$(grep -c '^@torch.compile(options={"triton.cudagraphs": False}, fullgraph=True)' "$moss_wan")" "fullgraph kept, cudagraphs off"
assert_eq "$moss_inode" "$(stat -c %i "$moss_wan")" "cudagraphs patched in place (inode, so owner, preserved)"
assert_true 'grep -q "Patched MOSS-SoundEffect v2 to disable Inductor cudagraphs" <<<"$out"' "cudagraphs patch is logged"
out="$(patch_moss_sfx_sage)"
assert_eq 1 "$(grep -c "comfyui-docker" "$moss_wan")" "cudagraphs patch is idempotent across boots"
assert_true '! grep -q "cudagraphs" <<<"$out"' "already-patched file is not re-logged"
CUSTOM_NODES_DIR="$workdir/cn_moss_cg_dis"; moss_wan="$CUSTOM_NODES_DIR/.disabled/TTS-Audio-Suite/$moss_wan_rel"
mkdir -p "$(dirname "$moss_wan")"; printf '%s\n' "$moss_wan_src" > "$moss_wan"
patch_moss_sfx_sage >/dev/null
assert_true '! grep -q "triton.cudagraphs\": True" "$moss_wan"' "disabled TTS-Audio-Suite copy: cudagraphs off"

# --- TTS-Audio-Suite #366: isolated workers put the suite root first on sys.path ---
# Workers only insert the suite root when it is missing, so an inherited entry with its own
# `utils` shadows the suite's utils package and the worker dies at import. Force the insert.
tts_worker_src='if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))'
CUSTOM_NODES_DIR="$workdir/cn_tts"; tts_workers="$CUSTOM_NODES_DIR/TTS-Audio-Suite/utils/runtimes/workers"
mkdir -p "$tts_workers"; printf '%s\n' "$tts_worker_src" > "$tts_workers/qwen3_tts_worker.py"
printf '%s\n' "$tts_worker_src" > "$tts_workers/qwen3_asr_worker.py"
tts_inode="$(stat -c %i "$tts_workers/qwen3_tts_worker.py")"
out="$(patch_tts_worker_import_precedence)"
assert_eq 1 "$(grep -c '^if True:  # comfyui-docker: suite utils first (TTS-Audio-Suite #366)$' "$tts_workers/qwen3_tts_worker.py")" "TTS worker forces the suite root first"
assert_true '! grep -q "not in sys.path" "$tts_workers/qwen3_tts_worker.py"' "TTS worker guard removed"
assert_true 'grep -q "^    sys.path.insert(0, str(PROJECT_ROOT))$" "$tts_workers/qwen3_tts_worker.py"' "TTS worker insert line kept"
assert_true '! grep -q "not in sys.path" "$tts_workers/qwen3_asr_worker.py"' "every *_worker.py is patched"
assert_eq "$tts_inode" "$(stat -c %i "$tts_workers/qwen3_tts_worker.py")" "TTS worker patched in place (inode, so owner, preserved)"
assert_true 'grep -q "Patched TTS worker import precedence: .*qwen3_tts_worker.py" <<<"$out"' "TTS worker patch is logged"
tts_before="$(cat "$tts_workers/qwen3_tts_worker.py")"
out="$(patch_tts_worker_import_precedence)"
assert_eq "$tts_before" "$(cat "$tts_workers/qwen3_tts_worker.py")" "TTS worker patch is idempotent across boots"
assert_true '! grep -q "Patched TTS worker" <<<"$out"' "already-patched worker is not re-logged"
# Upstream's fix (v5.9.3, 10c1f520) drops the guard: such a worker is left untouched.
tts_fixed_src='sys.path.insert(0, str(PROJECT_ROOT))'
printf '%s\n' "$tts_fixed_src" > "$tts_workers/fish_audio_s2_worker.py"
patch_tts_worker_import_precedence >/dev/null
assert_eq "$tts_fixed_src" "$(cat "$tts_workers/fish_audio_s2_worker.py")" "worker without the guard is untouched"
CUSTOM_NODES_DIR="$workdir/cn_tts_dis"; tts_workers="$CUSTOM_NODES_DIR/.disabled/TTS-Audio-Suite/utils/runtimes/workers"
mkdir -p "$tts_workers"; printf '%s\n' "$tts_worker_src" > "$tts_workers/qwen3_tts_worker.py"
patch_tts_worker_import_precedence >/dev/null
assert_true '! grep -q "not in sys.path" "$tts_workers/qwen3_tts_worker.py"' "disabled TTS-Audio-Suite copy: worker patched"
CUSTOM_NODES_DIR="$workdir/cn_tts_none"; mkdir -p "$CUSTOM_NODES_DIR"
assert_true 'patch_tts_worker_import_precedence' "no TTS-Audio-Suite -> no error"

# --- Dec 2026 security hardening & new baked packs ---
assert_eq "helper" "$(baked_node_category ComfyUI-GGUF)"    "ComfyUI-GGUF -> helper"
assert_eq "audio"  "$(baked_node_category ComfyUI-MMAudio)" "ComfyUI-MMAudio -> audio"

# mmaudio model dir created on boot
COMFYUI_DIR="$workdir/opt_mmaudio"; CUSTOM_NODES_DIR="$COMFYUI_DIR/custom_nodes"
create_model_dirs
assert_true '[ -d "$COMFYUI_DIR/models/mmaudio" ]' "create_model_dirs creates models/mmaudio"

# Manager 4.6: allow_git_url_install and allow_pip_install default False and are env-overridable
COMFYUI_DIR="$workdir/opt_mgr46"; mkdir -p "$COMFYUI_DIR"
( unset MANAGER_ALLOW_GIT_URL_INSTALL MANAGER_ALLOW_PIP_INSTALL; MANAGER_SRC="$workdir/none"; seed_manager_config >/dev/null )
cfg46="$COMFYUI_DIR/user/__manager/config.ini"
assert_eq "False" "$(sed -n 's/^allow_git_url_install = //p' "$cfg46")" "Manager 4.6 default allow_git_url_install is False"
assert_eq "False" "$(sed -n 's/^allow_pip_install = //p' "$cfg46")"     "Manager 4.6 default allow_pip_install is False"
MANAGER_ALLOW_GIT_URL_INSTALL=True MANAGER_ALLOW_PIP_INSTALL=True MANAGER_SRC="$workdir/none" seed_manager_config >/dev/null
assert_eq "True" "$(sed -n 's/^allow_git_url_install = //p' "$cfg46")"  "MANAGER_ALLOW_GIT_URL_INSTALL overrides"
assert_eq "True" "$(sed -n 's/^allow_pip_install = //p' "$cfg46")"      "MANAGER_ALLOW_PIP_INSTALL overrides"

# Symlink rejection & opt-outs in install_node_requirements
secbin="$workdir/secbin"; mkdir -p "$secbin"
export SEC_LOG="$workdir/sec_reqs.log"
printf '#!/usr/bin/env bash\necho "pip:$*" >> "%s"\n' "$SEC_LOG" > "$secbin/pip"
printf '#!/usr/bin/env bash\necho "py:$*" >> "%s"\n' "$SEC_LOG" > "$secbin/python"
chmod +x "$secbin/pip" "$secbin/python"

CUSTOM_NODES_DIR="$workdir/cn_sec"; NODE_DEPS_STATE_DIR="$workdir/state_sec"
mkdir -p "$CUSTOM_NODES_DIR/RealPack" "$workdir/outside_pack"
echo "pkg-real" > "$CUSTOM_NODES_DIR/RealPack/requirements.txt"
echo "print('real')" > "$CUSTOM_NODES_DIR/RealPack/install.py"
echo "pkg-evil" > "$workdir/outside_pack/requirements.txt"
ln -s "$workdir/outside_pack" "$CUSTOM_NODES_DIR/SymlinkPack"
mkdir -p "$CUSTOM_NODES_DIR/SymlinkFilePack"
ln -s "$workdir/outside_pack/requirements.txt" "$CUSTOM_NODES_DIR/SymlinkFilePack/requirements.txt"
ln -s "$CUSTOM_NODES_DIR/RealPack/install.py"  "$CUSTOM_NODES_DIR/SymlinkFilePack/install.py"

: > "$SEC_LOG"
PATH="$secbin:$PATH" install_node_requirements >/dev/null
assert_true 'grep -q "RealPack/requirements.txt" "$SEC_LOG"'     "regular pack requirements installed"
assert_true 'grep -q "py:install.py" "$SEC_LOG"'                 "regular pack install.py run by default"
assert_true '! grep -q "SymlinkPack" "$SEC_LOG"'                 "symlinked pack dir rejected"
assert_true '! grep -q "SymlinkFilePack" "$SEC_LOG"'             "symlinked requirements.txt and install.py rejected"

# ALLOW_RUNTIME_INSTALL_PY=0 skips install.py while still installing requirements.txt
NODE_DEPS_STATE_DIR="$workdir/state_noinst"; : > "$SEC_LOG"
PATH="$secbin:$PATH" ALLOW_RUNTIME_INSTALL_PY=0 install_node_requirements >/dev/null
assert_true 'grep -q "RealPack/requirements.txt" "$SEC_LOG"'     "ALLOW_RUNTIME_INSTALL_PY=0 keeps requirements.txt"
assert_true '! grep -q "py:install.py" "$SEC_LOG"'               "ALLOW_RUNTIME_INSTALL_PY=0 skips install.py"

# DISABLE_RUNTIME_NODE_REQS=1 skips the entire on-boot install loop
NODE_DEPS_STATE_DIR="$workdir/state_disabled"; : > "$SEC_LOG"
PATH="$secbin:$PATH" DISABLE_RUNTIME_NODE_REQS=1 install_node_requirements >/dev/null
assert_eq "0" "$(wc -l < "$SEC_LOG")"                            "DISABLE_RUNTIME_NODE_REQS=1 skips all runtime pip/install.py"

# Symlink rejection in boot patches (never overwrite symlink targets as root)
CUSTOM_NODES_DIR="$workdir/cn_patch_sym"
mkdir -p "$CUSTOM_NODES_DIR/TTS-Audio-Suite/$(dirname "$moss_rel")" \
         "$CUSTOM_NODES_DIR/TTS-Audio-Suite/utils/runtimes/workers"
echo "    SAGE_ATTN_AVAILABLE = True" > "$workdir/outside_moss.py"
echo "if str(PROJECT_ROOT) not in sys.path:" > "$workdir/outside_worker.py"
ln -s "$workdir/outside_moss.py"   "$CUSTOM_NODES_DIR/TTS-Audio-Suite/$moss_rel"
ln -s "$workdir/outside_worker.py" "$CUSTOM_NODES_DIR/TTS-Audio-Suite/utils/runtimes/workers/sym_worker.py"
patch_moss_sfx_sage >/dev/null
patch_tts_worker_import_precedence >/dev/null
assert_eq "    SAGE_ATTN_AVAILABLE = True" "$(cat "$workdir/outside_moss.py")" \
    "patch_moss_sfx_sage refuses to overwrite symlink target"
assert_eq "if str(PROJECT_ROOT) not in sys.path:" "$(cat "$workdir/outside_worker.py")" \
    "patch_tts_worker_import_precedence refuses to overwrite symlink target"

finish
