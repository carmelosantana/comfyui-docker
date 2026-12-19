# Changelog

## Unreleased

### CI
- Retry Git clones up to four times during Docker builds.
- Smoke-test staged images by digest and require all variants to pass before promotion. Dated releases reuse the published commit indexes and verify every alias without rebuilding.

### Security & Supply Chain
- **Upgrade ComfyUI-Manager `4.2.2` → `4.6`** (`4f43344`), addressing all seven 2026-12-17 security advisories (including `GHSA-wr38-g54r-qrc8` node file overwrite and `GHSA-rc53-9549-hj7m` SSRF). Entrypoint and `source/manager-config.ini` now enforce `allow_git_url_install = False` and `allow_pip_install = False` by default (env-overridable via `MANAGER_ALLOW_GIT_URL_INSTALL` / `MANAGER_ALLOW_PIP_INSTALL`).
- **Harden default compose network binding:** all compose files now bind `${COMFYUI_BIND_HOST:-127.0.0.1}:${COMFYUI_PORT:-8188}:8188` by default so unauthenticated ComfyUI/Manager APIs are never exposed unintentionally (set `COMFYUI_BIND_HOST` for trusted LAN/TrueNAS deployments).
- **Upgrade `ComfyUI-VideoHelperSuite` `1.7.9` → `1.7.11`** (`079c7abc85`, 2026-12-17): hardens video format widget validation and output path containment. *Upgrading:* remove/replace any pre-existing `custom_nodes/ComfyUI-VideoHelperSuite` directory so the hardened version re-seeds.
- **Harden `source/entrypoint.sh`:** reject symlinked pack directories, `requirements.txt`, `install.py`, and boot-patch targets; add `DISABLE_RUNTIME_NODE_REQS=1` and `ALLOW_RUNTIME_INSTALL_PY=0` controls; raise `PROTOBUF_MIN_VERSION` floor from `6.31.1` → `6.33.5` (`CVE-2026-0994`).
- **Pin mutable build inputs & enforce CVE floors:** pin both PyTorch base images by immutable `@sha256` manifest digest, upgrade `pip==26.3.1` across all stages (`CVE-2026-13346`, `CVE-2026-8643`), pin direct Python packages, enforce CVE-patched floors (`aiohttp>=3.14.4`, `Pillow>=13.0.0`, `urllib3>=2.8.0`, `cryptography>=50.0.0`, `protobuf>=6.33.5`, `diffusers>=0.38.0`, `onnx==1.22.0`), and verify `transformers` + `huggingface_hub` compatibility at build time.
- **Harden `nodes/ComfyUI-Direct3D-S2/nodes.py`:** compute weight SHA256 hashes *before* calling `Direct3DS2Pipeline.from_pretrained`.
- **Harden GitHub Actions CI:** pin all actions to full 40-char commit SHAs (upgrading off deprecated Node 20), set `persist-credentials: false`, split PR validation (read-only `permissions: { contents: read }`, read-only GHA cache) from publish jobs (`provenance: mode=max`, `sbom: true`), disable cache on weekly security rebuilds, validate upstream release tags via regex + `env:` in `bump.yml` (fixing shell injection risk), sync paired `COMFYUI_MANAGER_VERSION`, assert exact Manager version in smoke tests, and run shell unit tests in CI.
- Document December 2026 CVE findings (including PyTorch 2.9.1 `CVE-2026-24747` untrusted-checkpoint guidance and PyTorch 2.15.0 migration notes) in `docs/research/cve-review-2026-12.md`.

### Audio, Image & Core Upgrades
- **Bump ComfyUI `v0.46.0` → `v0.49.0`** (`81ede54`), unlocking native **ACE Music V1 Flash** (editable songs), **YuE2** 38-layer checkpoint depth fix, **Ideogram 4.6** local generation/editing + Snapback, **BiRefNet-v2**, **native `SeamlessTiling`/`SeamlessTilingVAE`**, `--fast diffusion_graphs`, and **Spark** (`BlockSparseAttention`).
- **Upgrade `TTS-Audio-Suite` `v5.6.0` (`871c97fd`) → `v6.1.0` (`4f8510a4`, 22 engines):** adds GigaAM ASR, ZONOS3-Mini, TADA, IndexTTS 2.5, Higgs Audio v3, Fish Audio S2 Pro, Dots TTS, DramaBox, OmniVoice, fixes `#366`, and removes `gradio-client` (which downgraded `huggingface-hub` to 1.x and broke ComfyUI v0.47/v0.48 bumps). *Upgrading:* back up custom voices/configs and move existing `custom_nodes/TTS-Audio-Suite` aside so v6.1.0 re-seeds cleanly.
- **Bake `kijai/ComfyUI-MMAudio` (MIT, `8eaeb72`) into the `-sage` video image** (seeded under `SEED_AUDIO_NODES`) for synchronized video-to-audio / Foley generation (user-supplied CC BY-NC weights under `models/mmaudio`).
- **Bake `city96/ComfyUI-GGUF` (Apache-2.0, `6ea2651`) into `base`** (seeded under `SEED_HELPER_NODES`, zero new heavy Python deps) for 24 GB GGUF quantized image/video models.
- **Refresh baked creator packs** to vetted Dec 2026 commits: `ComfyUI-KJNodes` (`01cec8f`), `ComfyUI-WanVideoWrapper` v1.4.8 (`a7439db`), `ComfyUI-Frame-Interpolation` (`1dc610d`), `ComfyUI_HuggingFace_Downloader` v1.42.8 (`3a213c0`).
- Add `tests/check_audio_image_nodes.py` smoke test covering v0.49.0 audio/image/tiling/GGUF (+ `-sage` MMAudio) nodes, and save full workflow/model research in `docs/research/audio-image-3090-2026-12.md`.

### RTX 3090 24 GB Optimizations
- Remove ineffective `PYTORCH_ALLOC_CONF=expandable_segments:True` from the 3090 compose samples and `.env.example` (ComfyUI's automatic `cudaMallocAsync` on PyTorch 2.9.1 reads `PYTORCH_CUDA_ALLOC_CONF` and does not implement expandable segments).
- Update `docs/gpu-settings.md` with verified ComfyUI `v0.49.0` RTX 3090 guidance (automatic DynamicVRAM/AIMDO/async-offload/`comfy-kitchen` CUDA backend, INT8 ConvRot & GGUF preference on Ampere `sm_86`, opt-in `--cuda-malloc --fast diffusion_graphs`, `BlockSparseAttention` Spark, and the diagnostic `--disable-cuda-malloc` + `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` recipe).
- Known issue (folded from `docs/d3ds2-known-issue`): Direct3D-S2 1024 jobs still OOM on the 24 GB 3090 inside ComfyUI due to `cudaMallocAsync` fragmentation (~15.9 GiB allocated vs 23.7 GiB reserved). See the README's Direct3D-S2 section.

- Fix Direct3D-S2 running out of VRAM inside ComfyUI on the 24 GB 3090 (the first in-ComfyUI run,
  v26.10.18, peaked at 22 GiB allocated and failed in the 512-stage refiner). `ImageToMesh` now keeps
  only the running stage's models on the GPU and parks the rest in CPU RAM, instead of holding all
  three stages and both DINOv2 ViT-L copies for the whole job.

- Fix Direct3D-S2 in the **`-3d`** image failing to load its weights ("Missing key(s) …conv.weight;
  Unexpected key(s) …conv.kernel"). The published checkpoints were saved with the torchsparse
  backend, and the nodes forced spconv. torchsparse (MIT, `385f5ce`) is now built in `d3d-build`
  with `FORCE_CUDA=1` and libsparsehash, a build guard fails if its CUDA kernels are missing, and
  spconv is removed. A checkpoint-compat test strict-loads every v1.1 checkpoint (run it with the
  weights mounted). `ImageToMesh` gains upstream's sampler settings, `mc_threshold`,
  `remove_interior`, a run-scoped `deterministic` toggle and `unload_after` (default on: the
  pipeline lives in CPU RAM and only holds VRAM during a run). All are recorded in the sidecar. An
  example API workflow ships in `workflows/`. torchsparse reads the GPU at import, so the image
  patches it to fall back to sm_86 when no CUDA device is present (build, CI, `--cpu` boot).
  **Upgrading:** the pack is seeded only when absent, so delete `custom_nodes/ComfyUI-Direct3D-S2`
  before restarting on the new image.
- Add a **`-3d`** image (`--target mesh3d`; `latest-3d`, `YY.MM.DD-3d`, …) with
  [Direct3D-S2](https://github.com/DreamTechAI/Direct3D-S2) image-to-mesh. It is built from `base`
  (no sage, `USE_SAGE_ATTENTION=0`). flash-attn 2.8.3.post1 and `udf_ext` are compiled for sm_86
  against the image's torch (see the torchsparse fix above). Base packages are held
  by constraints. A new `3d` seeding category (`SEED_3D_NODES`) seeds this repo's own
  `nodes/ComfyUI-Direct3D-S2` pack. DINOv2 and BiRefNet remote code and the weights revision are
  pinned, and each saved mesh gets a provenance sidecar. Upstream's `remesh` step is cut out
  because it needs nvdiffrast (research-only) and pymeshfix/igraph (GPL). CI adds a `build-3d` job.
- Fix Qwen3-TTS (Shared Runtime) and the GraniteASR word-timestamp aligner dying with "Worker closed
  the response stream unexpectedly" (Qwen3-TTS then returns silence as a success). TTS-Audio-Suite
  `871c97f` isolated workers add the suite root to `sys.path` only if it is missing, and the launcher
  copies the parent's `sys.path` order, so an inherited entry with its own `utils` (ComfyUI's
  `utils/`, Step EditX's `utils.py`) can shadow the suite's `utils` package and the worker fails at
  import. This is upstream [#366](https://github.com/diodiogod/TTS-Audio-Suite/issues/366), fixed in
  5.9.3 (`10c1f520`). The entrypoint now patches the live pack on every boot so
  `utils/runtimes/workers/*_worker.py` always insert the suite root first (tagged `comfyui-docker`,
  logged as "Patched TTS worker import precedence"). It is a no-op once upstream's fix is installed.
  If a Manager update of TTS-Audio-Suite refuses because of the edit,
  `git checkout -- utils/runtimes/workers` in the pack and the next boot re-applies it.
- Known issue, not fixed here: Qwen3-TTS in **Main Environment** mode still fails with
  `Failed to load Qwen3-TTS model: 'default'`. Its bundled model code reads
  `ROPE_INIT_FUNCTIONS["default"]`, which Transformers 5 removed, and the main env needs
  Transformers ≥ 5.3 for Higgs v3, Step EditX and MOSS-TTS. Clients should use Shared Runtime
  (the node's default).

- Fix MOSS-SoundEffect v2 still failing after the SDPA patch with "cudaMallocAsync does not yet
  support checkPoolLiveAllocations". `model_fn_wan_video` compiles with
  `options={"triton.cudagraphs": True}`, and Inductor's CUDA-graph trees need PyTorch's native caching
  allocator, while ComfyUI runs `cudaMallocAsync`. The boot patch now also rewrites that decorator to
  `"triton.cudagraphs": False` (still `fullgraph=True`), logged as "Patched MOSS-SoundEffect v2 to
  disable Inductor cudagraphs". Only MOSS changes: the global allocator stays as is, since
  `--disable-cuda-malloc` would affect every other workflow.

- Move the base image from CUDA 12.8 to **CUDA 13.0** (`pytorch/pytorch:2.9.1-cuda13.0-cudnn9`, same
  PyTorch 2.9.1, so every pin and the SageAttention build stay as they were). ComfyUI only enables
  comfy-kitchen's CUDA backend on cu130 or newer (`comfy/quant_ops.py`), and on cu128 it logged
  "You need pytorch with cu130 or higher to use optimized CUDA operations". **Hosts need NVIDIA
  driver ≥ 580.** Older hosts should pin `26.10.06` / `26.10.06-sage`.
- Fix MOSS-SoundEffect v2 failing every render on the `-sage` image. TTS-Audio-Suite (`871c97f`, same
  on upstream HEAD) uses `sageattn` whenever `sageattention` imports, inside a
  `@torch.compile(fullgraph=True)` function; `sageattn` calls `torch.cuda.device_count()`, a graph
  break, so compile aborts with "torch.* op returned non-Tensor". This happens whether or not
  `USE_SAGE_ATTENTION` is on. The entrypoint now patches the live pack on every boot so MOSS uses its
  SDPA branch (`SAGE_ATTN_AVAILABLE = False`, tagged `comfyui-docker`). Global sage and every other
  sage user are unchanged. The edit is a local change in the pack's git tree: if a Manager update of
  TTS-Audio-Suite refuses because of it, `git checkout -- engines/moss_soundeffect_v2` in the pack and
  the next boot re-applies it.

## v26.10.06 (October 6, 2026)

- Bump ComfyUI `v0.37.0` → `v0.38.0`. Manager stays `4.2.2`, which v0.38.0 still pins in
  `manager_requirements.txt`; Manager 4.3 has no fix for the stale node list, so there is no reason to
  get ahead of upstream. Release review: ComfyUI dropped `torchaudio` from its requirements, but the
  pytorch base image ships `torchaudio 2.9.1+cu128` and the build guard still imports it (TTS needs it).
  `--use-sage-attention` and `attention_sage` are unchanged; the new per-block `comfy_attention`
  metadata only applies to model files that carry it. New pins (`comfyui-frontend-package==1.53.6`,
  `comfyui-workflow-templates==0.11.70`, `comfy-kitchen==0.2.36`) are vetted: 6–18 days old, not
  yanked, pinned by upstream.
- CI: the bump and release workflows fail fast with a clear error naming the missing `BUMP_TOKEN`
  secret and its permissions. The weekly bump has failed since 2026-09-14 because the secret was
  never added (`create-pull-request`: "Input 'token' not supplied").
- Bake two texture tiling packs under a new **`texture`** seeding category (`SEED_TEXTURE_NODES`,
  default `1`): [ComfyUI-AdvancedTiling](https://github.com/JosefKuchar/ComfyUI-AdvancedTiling) @
  `3c35bc9` and [ComfyUI-Universal-Seamless-Tiles](https://github.com/OliverCrosby/ComfyUI-Universal-Seamless-Tiles)
  @ `c10836d`. No Python deps. They are staged under the dir names Manager installs to
  (`comfyui-advanced-tiling`, `ComfyUI-Universal-Seamless-Tiles`), and seeding also skips a pack found
  under a known alias or in `custom_nodes/.disabled/`, so an existing install is never clobbered or doubled.
- Fix ComfyUI-Manager not seeing node packs added upstream after its release (e.g.
  `OliverCrosby/ComfyUI-Universal-Seamless-Tiles` → "not found in [default, remote]"). In pip mode
  Manager 4.2.x never fetches lists on lookup; it reads a cache keyed by `hash(channel_url/file)` or
  falls back to the list bundled in the wheel. Its boot refresh keyed that cache on the legacy
  `ltdrdata` `channel_url`, while installs look up the Comfy-Org `default` channel, so the hashes
  never matched. The entrypoint now enforces `channel_url` = the `default` channel URL and
  `default_cache_as_channel_url = True` every boot (override: `MANAGER_CHANNEL_URL`). Manager 4.3
  has the same code path, so a Manager bump would not fix this.
- Switch image versioning to **CalVer `YY.MM.DD`** (replacing SemVer); keep `latest`/`latest-sage`
  and the `comfyui-<ver>` axis. `v0.8.0` is the last SemVer tag.
- Automate the weekly ComfyUI bump end to end: PAT-authed PR (`BUMP_TOKEN`) → CI → auto-merge → a
  dated `vYY.MM.DD` GitHub Release with pinned images. Adds `.github/workflows/release.yml`.
- Fix the on-boot node-requirements loop reinstalling deps for `ComfyUI-Manager.bak` (the backup
  `remove_stale_manager` creates) on every container recreate. The loop now skips any `*.bak`
  backup dir, not just the exact `ComfyUI-Manager` name — backups are never loaded by ComfyUI.

## v0.8.0 (August 17, 2026) — Ultimate creator image

- Bump ComfyUI `v0.29.0` → `v0.33.1`, which ships **native MiniMax-Music3** text-to-music
  (`MiniMaxMusic3TextEncode`, `EmptyMiniMaxMusic3LatentAudio`) as core nodes. **ACE-Step** 1.0/1.5
  stay core. No pack or baked weights for either — weights download into the `models` mount
  (see README "Model weights").
- Bake the [comfyui-ollama](https://github.com/stavsap/comfyui-ollama) node pack (in-graph Ollama
  LLM nodes) under a new **`llm`** seeding category. Toggle with `SEED_LLM_NODES` (default `1`),
  wired across the entrypoint, all compose samples, and `.env.example`. Pins `ollama==0.6.0`.
- Add build-time import guards for the core MiniMax/ACE modules and the comfyui-ollama deps so a
  future ComfyUI bump that breaks them fails the build.
- Folds in the previously-unmerged protobuf/onnx fixes (v0.7.2–v0.7.4): `onnx==1.22.0` pin, on-boot
  `protobuf>=6.31.1` re-assertion, and a root-owned persistent `PIP_CACHE_DIR`.

## v0.7.4 (July 30, 2026)

- Fix the persistent pip cache silently disabling itself on every boot. The on-boot custom-node
  install loop runs pip as **root**, but `chown_app_dirs` chowned `PIP_CACHE_DIR` to the runtime
  user (1000) — and pip refuses a cache dir it doesn't own (`check_path_owner`), logging *"The
  directory ... is not owned or is not writable by the current user. The cache has been disabled"*
  and re-downloading every wheel each boot. The pip cache is root-only (the runtime user never runs
  pip), so `create_cache_dirs` now keeps it root-owned and `chown_app_dirs` no longer chowns it to
  the runtime user. The HuggingFace and torch caches stay user-owned (main.py writes weights there
  as the runtime user). Verified: root-owned cache → pip caches wheels; user-owned → disabled.

## v0.7.3 (July 30, 2026)

- Actually fix the protobuf gencode/runtime skew on real deployments. v0.7.2 pinned onnx in the
  **image**, but that can't survive a boot: the entrypoint's on-boot `pip install -r requirements.txt`
  loop runs user-added packs' requirements, and at least one (`comfyui-rmbg`, pinning
  `protobuf<6.0.0`) **downgrades protobuf to 5.29.6 on every fresh boot** — after the image is built.
  The baked stack's generated code (onnx, tensorboard, WanVideoWrapper's FantasyPortrait) targets
  protobuf gencode 6.31.1, so the downgrade reintroduces `VersionError: incompatible Protobuf
  Gencode/Runtime versions` and silently breaks ChatterBox TTS again.
- The entrypoint now re-asserts a compatible protobuf runtime (`>=6.31.1`, floor set by
  `PROTOBUF_MIN_VERSION`) **after** the custom-node loop, so a user pack's downgrade can't persist.
  It's a cheap version-check no-op when protobuf is already current, keeps the install loop intact,
  and — verified against a reproduction of the deployed failure — restores clean imports for onnx,
  s3tokenizer, tensorboard, onnxruntime, and mediapipe (moving protobuf *up* also clears the
  `comfyui-rmbg`/tensorboard site that pinning onnx down could not).

## v0.7.2 (July 29, 2026)

- Fix a protobuf/onnx version skew that silently broke ChatterBox TTS and threw `VersionError`
  at boot on WanVideoWrapper (FantasyPortrait) and comfyui-rmbg. onnx and protobuf are both
  unpinned transitives (onnx arrives via `s3tokenizer`, pulled by TTS-Audio-Suite's `install.py`,
  which declares a bare `onnx`), so each rebuild resolves them independently. One unlucky pairing
  shipped onnx 1.18 (protobuf **gencode 6.31.1**) against a protobuf **runtime 5.29.6**, so
  `import onnx` raised `Detected incompatible Protobuf Gencode/Runtime versions`. Worse, TTS's
  `UnifiedTTSTextNode` swallowed the exception and returned a **silent** audio track, so jobs
  reported success while producing no speech (masking any downstream lip-sync). Fixed by pinning
  `onnx==1.22.0` — a current release whose generated code carries no runtime-version guard, so it
  imports against whatever protobuf resolves to and the skew cannot recur. protobuf, onnxruntime,
  tensorboard, descript-audiotools and every other consumer are left untouched. The pin lives in
  the image, so it survives a container recreate.

## v0.7.1 (July 29, 2026)

- Fix seeded-pack ownership for packs that **already exist** in `custom_nodes`. The v0.7.0 chown
  only ran on freshly-copied packs, so a pack seeded by an older (pre-chown) image kept its root
  ownership on redeploy and Manager kept logging `unable to create file .git/.cnr-id`. Ownership is
  now re-asserted on existing baked packs too (idempotent, metadata-only).
- Add a persistent `PIP_CACHE_DIR` under the models mount. A container recreate resets the Python
  env, so non-baked custom-node deps reinstall on the next boot; pip now reuses cached wheels
  instead of re-downloading them. Wired into the entrypoint, all compose files, and `.env.example`.

## v0.7.0 (July 29, 2026) — Ownership fork (carmelosantana)

- Forked from lecode-official/comfyui-docker (MIT).
- Ship ComfyUI-Manager v4+ and fix the custom_nodes Manager-shadowing bug.
- Add RTX 3090 runtime defaults, generic + 3090 compose files, per-GPU docs.
- New CI: build/smoke/publish to GHCR + scheduled ComfyUI version bump.
- Bake the creator toolset (7 node packs) into the image, seeded into `custom_nodes` on boot with
  category flags (`SEED_BAKED_NODES` + `SEED_{AUDIO,VIDEO,HELPER}_NODES`).
- Bump ComfyUI `v0.8.2` → `v0.29.0` and ComfyUI-Manager `4.0.5` → `4.2.2`. The stale `v0.8.2` core
  predated ComfyUI's new node-schema API that current KJNodes uses, causing `search_aliases` /
  `advanced`-kwarg errors in the node menu; the bump clears them.
- Fix seeded-pack ownership: baked packs copied into `custom_nodes` are now chowned to the runtime
  user, so pack state (`.cnr-id`, TTS caches) is writable instead of root-owned.
- Document that global `--use-sage-attention` produces black/NaN output on fp8 image models
  (Qwen-Image/Flux); use `USE_SAGE_ATTENTION=0` + the per-workflow "Patch Sage Attention KJ" node.

## v0.6.3 (January 9, 2026)

- This is another emergency release to fix an issue in v0.6.2 where the ComfyUI Docker image failed to build, because the build arguments for the versions of ComfyUI and ComfyUI Manager were defined before the `FROM` instruction in the Dockerfile. This only caused an issue now, because the "v" prefix in the ComfyUI version (e.g., "v0.8.2") was removed and then interpolated directly into the `git checkout` command, which led Git to fail with an error stating that the path spec "v" does not exist. The build arguments for the ComfyUI and ComfyUI Manager versions have now been moved to be defined after the `FROM` instruction in the Dockerfile.
- The ComfyUI, ComfyUI Manager, PyTorch, CUDA, and cuDNN versions were not passed as build arguments in the GitHub Actions workflow file when building the Docker image. This has now been fixed by passing the respective `build-args` to the build-push action.
- The tags with only the ComfyUI Docker major version that included the PyTorch, CUDA, and cuDNN versions were accidentally being created, even though the zero version should not have a tag with only the major version. This has now been fixed by adding the necessary condition to the tag creation step in the GitHub Actions workflow file.
- Instead of using `apt`, which does not have a guaranteed stable interface, the `apt-get` command is now used in the Dockerfile to install dependencies. Also, the cached archives are now being removed after installing the packages in addition to the package lists to further reduce the image size.

## v0.6.2 (January 9, 2026)

- This is an emergency release to fix an issue in v0.6.1 where the GitHub Actions workflow did not correctly set the output variable for the version combinations due to a typo in the variable name. This caused the build process to fail when trying to build images for different CUDA and cuDNN versions. The typo has been fixed by changing `version_combinations` to `version-combinations` in the relevant line of the workflow file.

## v0.6.1 (January 9, 2026)

- In order to allow users to choose a specific CUDA version when pulling the image, the Dockerfile was modified to also allow the specification of the PyTorch, CUDA, and cuDNN versions as build arguments. The GitHub Actions workflow was updated to build images for all available combinations of CUDA and cuDNN for the version of PyTorch used in the Dockerfile. The read me was updated to reflect this change.

## v0.6.0 (January 9, 2026)

- Updated the base image of the Dockerfile to the latest version of PyTorch (from PyTorch 2.8.0, CUDA 12.9, and cuDNN 9 to PyTorch 2.9.1, CUDA 12.8, and cuDNN 9).
- Updated the ComfyUI version to the latest version (from ComfyUI 0.3.49 to ComfyUI 0.8.2).
- Updated the ComfyUI Manager version to the latest version (from ComfyUI Manager 3.35 to ComfyUI Manager 4.0.5).
- Updated the versions of the checkout action, Python setup action, and attest build provenance action in the GitHub Actions workflow to their latest versions.
- The outputs of ComfyUI are now stored outside of the container in a directory on the host system. This prevents the loss of outputs when the container is removed. The read me was updated to reflect this change.
- A Docker Compose file was added to the repository to make running, managing, and updating ComfyUI Docker easier. The read me was updated to include instructions on how to use Docker Compose.
- The ComfyUI and ComfyUI Manager repositories are now fully cloned instead of using the `--depth 1` option. Although this increases the size of the image, the size increase is negligible compared to the overall image size. This change now enables users to update ComfyUI and ComfyUI Manager from within the ComfyUI Manager interface, independent of the Docker image version.
- This version of ComfyUI Docker was made possible by the contributions of [Patrick Kranz](@LokiMidgard) and [Alex Marinov](@alex-marinov).

## v0.5.0 (August 12, 2025)

- The ComfyUI Manager repository has been moved to a new organization and therefore, the URL from which it can be cloned has changed. This URL was updated in the Dockerfile.
- It is now possible to pass additional command line arguments to ComfyUI in the `docker run` command. This was done by moving the `CMD` from the Dockerfile to the `entrypoint.sh` script. Now, users can specify additional command line arguments when starting the container as the command, which are then passed to ComfyUI. The read me was updated to showcase this.
- In the read me, the commands for building and running the image locally had a small issue: After cloning the repository, the current directory was not changed to the cloned repository, which would lead to an error when building the image. This was fixed by adding a `cd comfyui-docker` command after the `git clone` command.
- Updated the base image of the Dockerfile to the latest version of PyTorch (from PyTorch 2.7.1, CUDA 12.6, and cuDNN 9 to PyTorch 2.8.0, CUDA 12.9, and cuDNN 9).
- Updated the ComfyUI version to the latest version (from ComfyUI 0.3.40 to ComfyUI 0.3.49).
- Updated the ComfyUI Manager version to the latest version (from ComfyUI Manager 3.33 to ComfyUI Manager 3.35).
- This version of ComfyUI Docker was made possible by the contributions of [Patrick Kranz](@LokiMidgard), [Alex Reynolds](@primlock), and [Mustafa Hamade](@Mustafa-Hamade).

## v0.4.0 (June 16, 2025)

- Updated the base image of the Dockerfile to the latest version of PyTorch (from PyTorch 2.6.0, CUDA 12.4, and cuDNN 9 to PyTorch 2.7.1, CUDA 12.6, and cuDNN 9).
- Updated the ComfyUI version to the latest version (from ComfyUI 0.3.27 to ComfyUI 0.3.40).
- Updated the ComfyUI Manager version to the latest version (from ComfyUI Manager 3.31.8 to ComfyUI Manager 3.33).
- The version numbers of ComfyUI, ComfyUI Manager, and the base image are now stored in arguments in the Dockerfile. This makes it easier to update the image in the future, because the version numbers can be changed in one place at the top of the Dockerfile.
- The ComfyUI and ComfyUI Manager repositories are now cloned with the `--depth 1` option followed by only fetching the specific tag of the specified version, which reduces the size of the image by not including the full commit history.
- Moved the [`Dockerfile`](source/Dockerfile) and the [`entrypoint.sh`](source/entrypoint.sh) script to a new [`source`](source) directory, which is the standard directory for storing source code in Git repositories.
- A [list of contributors to the project](CONTRIBUTORS.md) was added to the repository.
- This version of ComfyUI Docker was made possible by the contributions of [Chris TenHarmsel](@epchris).

## v0.3.0 (March 24, 2025)

- Updated the base image of the Dockerfile to the latest version of PyTorch (from PyTorch 2.5.1, CUDA 12.4, and cuDNN 9 to PyTorch 2.6.0 CUDA 12.4, and cuDNN 9).
- Updated the ComfyUI version to the latest version (from ComfyUI 0.3.7 to ComfyUI 0.3.27).
- Updated the ComfyUI Manager version to the latest version (from ComfyUI Manager 2.55.5 to ComfyUI Manager 3.31.8).
- Installed the packages `libgl1-mesa-glx` and `libglib2.0-0`, which will hopefully fix issues with the ComfyUI Impact Pack, ComfyUI Impact Subpack, and ComfyUI Inspire Pack custom nodes that were missing the `libGL.so.1` and `libgthread-2.0.so.0` libraries.
- The APT cache is now being cleaned after installing the packages to reduce the image size.

## v0.2.0 (December 16, 2024)

- Previously, only the model files were stored outside of the container, but the custom nodes installed by ComfyUI Manager were not. The reason was that the ComfyUI Manager itself is implemented as a custom node, which means that mounting a host system directory into the custom nodes directory would hide the ComfyUI Manager. This problem was fixed by installing the ComfyUI Manager in a separate directory and symlinking it upon container startup into the mounted directory.
- It is now possible to specify the user ID and group ID of the host system user as environment variables when starting the container. During startup, the container will create a user with the same user ID and group ID, and run ComfyUI with this user. This is helpful, because the model and custom node files downloaded by the ComfyUI Manager will be owned by the host system user instead of `root`. The documentation in the read me was updated to reflect this change.
- Updated the image to the latest version of ComfyUI (from v0.3.4 to v0.3.7).
- In the previous version, the main branch of the ComfyUI Manager was installed and not a specific version. Since the main branch may contain breaking changes or bugs, the ComfyUI Manager is now installed with a specific version (v2.55.5).
- The ComfyUI Manager installs its dependencies when it is first launched. This means that the dependencies have to be installed every time the container is started. To avoid this, the dependencies are now installed manually during the image build process.
- While the custom nodes themselves are installed outside of the container, their requirements are installed inside of the container. This means that stopping and removing the container will remove the installed requirements. Therefore, the dependencies are now installed when the container is started again.
- The directory structure of the ComfyUI models directory is now automatically created upon container startup if it does not exist.
- The Docker image now has two more tags: one with the ComfyUI version and the second with the ComfyUI and ComfyUI Manager versions that are installed in the image. This makes it easier for users to find out which ComfyUI version they are installing before pulling the image.
- A section was added to the read me, which explains how to update the local image to the latest version.

## v0.1.0 (November 28, 2024)

- Created a Docker image for running ComfyUI.
- The image includes ComfyUI and ComfyUI Manager.
- The image is based on the latest version of the PyTorch image.
- A GitHub Actions workflow is used to automatically build and publish the Docker image to the GitHub Container Registry when a release is created.
