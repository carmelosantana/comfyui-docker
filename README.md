# ComfyUI Docker (carmelosantana)

> Forked from [lecode-official/comfyui-docker](https://github.com/lecode-official/comfyui-docker)
> (MIT © David Neumann). This fork actually activates ComfyUI-Manager **v4+** (pip package +
> `--enable-manager`), clears any stale v3 Manager on persistent `custom_nodes` mounts, adds
> RTX 3090 runtime defaults, and publishes to `ghcr.io/carmelosantana/comfyui-docker`.

> **Host requirement:** the image is PyTorch 2.9.1 on **CUDA 13.0**, which needs NVIDIA driver
> **580 or newer** on the host (`nvidia-smi` shows the version). On an older driver CUDA reports no
> device; stay on a `26.10.06` tag (CUDA 12.8) until the driver is updated.

## Why this fork?

Upstream ([lecode-official/comfyui-docker](https://github.com/lecode-official/comfyui-docker))
is a clean, well-built image, but it ships ComfyUI-Manager in a way that never actually turns
Manager on. It bakes Manager `4.2.2` into the image, but it never `pip install`s the Manager
package and never passes `main.py --enable-manager`, so Manager v4's routes never register. The
result is that any tool driving Manager over its API — for example
[ComfyUI-MCP](https://github.com/artokun/comfyui-mcp) — hits dead endpoints:

- programmatic node-pack installs return **HTTP `405`**, and
- arbitrary-URL model downloads return **HTTP `500`** ("… REQUIRES Manager v4+").

This fork fixes that, and adds runtime defaults and version pinning on top. What's different:

- **Manager v4 is actually activated.** Manager v4 is a *pip package* enabled by a launch flag,
  not the v3 mechanism of a git clone symlinked into `custom_nodes` (which v4 rejects as
  `IMPORT FAILED`). So the image `pip install`s the Manager package **and** passes
  `--enable-manager`. On boot the entrypoint also backs up and removes any stale v3
  `custom_nodes/ComfyUI-Manager` (to `ComfyUI-Manager.bak`) so it can't shadow the pip package —
  **no** symlink is created. The `405`/`500` are gone, verified `200`/`200` against the shipped
  image (see [docs/acceptance-2026-07-28.md](docs/acceptance-2026-07-28.md)). The Manager v4 API
  lives under `/v2/manager/*`.
- **Research-backed RTX 3090 runtime defaults**, plus a per-GPU table, in
  [docs/gpu-settings.md](docs/gpu-settings.md).
- **Pinnable versions, tracked by CI.** Pin ComfyUI (`COMFYUI_REF`) and Manager
  (`COMFYUI_MANAGER_VERSION`); CI opens a weekly PR that bumps them to the latest releases.
- **Drop-in replacement.** It keeps lecode's environment-variable interface unchanged, so
  migrating is just swapping the image and redeploying — no compose rewrite.

## What's baked into the image

**All of these node packs are baked into the image and seeded into `custom_nodes` on every boot —
on by default, no setup.** Seeding is a local copy from the image (no git/network), idempotent, and
never overwrites a dir that already exists (your own edits win). Each pack belongs to a category you
can turn off with an env var; `SEED_BAKED_NODES=0` disables all seeding at once.

| Pack | Category (toggle) | Purpose |
| --- | --- | --- |
| [ComfyUI-Manager](https://github.com/Comfy-Org/ComfyUI-Manager) v4.6 | always on | Node/model management API (used by [ComfyUI-MCP](https://github.com/artokun/comfyui-mcp)). Activated as a `pip` package + `--enable-manager`, **not** seeded as a `custom_nodes` directory — see [Why this fork?](#why-this-fork). Keeps `allow_git_url_install` and `allow_pip_install` off by default |
| [TTS-Audio-Suite](https://github.com/diodiogod/TTS-Audio-Suite) v6.1.0 | audio (`SEED_AUDIO_NODES`) | 22 speech, voice-clone, ASR, SFX, and conversion engines: Qwen3-TTS, ChatterBox / 23L V3, Higgs Audio 2 / v3, Fish Audio S2 Pro, IndexTTS 2 / 2.5, TADA, ZONOS3-Mini, VibeVoice, CosyVoice3, Step Audio EditX, Echo-TTS, Dots TTS, DramaBox, OmniVoice, MOSS-TTS, MOSS-SoundEffect v2, F5-TTS, RVC, Granite ASR, GigaAM ASR |
| [ComfyUI-MMAudio](https://github.com/kijai/ComfyUI-MMAudio) (MIT) | audio (`SEED_AUDIO_NODES`) | **`-sage` video images only.** Synchronized video-to-audio / Foley generation (`MMAudioModelLoader` → `MMAudioSampler`). Weights stay user-supplied (CC BY-NC) under `models/mmaudio` |
| [ComfyUI-WanVideoWrapper](https://github.com/kijai/ComfyUI-WanVideoWrapper) | video (`SEED_VIDEO_NODES`) | Wan2.x video generation (S2V / InfiniteTalk) |
| [ComfyUI-VideoHelperSuite](https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite) v1.7.11 | video (`SEED_VIDEO_NODES`) | Video load/combine/encode (needs ffmpeg; includes Dec 2026 widget & path containment hardening) |
| [ComfyUI-Frame-Interpolation](https://github.com/Fannovel16/ComfyUI-Frame-Interpolation) | video (`SEED_VIDEO_NODES`) | RIFE frame interpolation for smooth / 60fps output (works out of the box); cupy-accelerated methods like GIMM-VFI need `cupy` added separately — the image bakes the no-cupy requirements |
| [ComfyUI-KJNodes](https://github.com/kijai/ComfyUI-KJNodes) | helper (`SEED_HELPER_NODES`) | Helper nodes (resize/mask/get-set, `Patch Sage Attention KJ`) the Wan graphs need |
| [ComfyUI_essentials](https://github.com/cubiq/ComfyUI_essentials) | helper (`SEED_HELPER_NODES`) | Common utility nodes many community workflows depend on |
| [ComfyUI_HuggingFace_Downloader](https://github.com/jnxmx/ComfyUI_HuggingFace_Downloader) | helper (`SEED_HELPER_NODES`) | In-graph HuggingFace model downloads |
| [ComfyUI-GGUF](https://github.com/city96/ComfyUI-GGUF) (Apache-2.0) | helper (`SEED_HELPER_NODES`) | GGUF quantized diffusion/CLIP loaders (`UnetLoaderGGUF`, `CLIPLoaderGGUF`) for 24 GB RTX 3090 image & video models |
| [comfyui-ollama](https://github.com/stavsap/comfyui-ollama) | llm (`SEED_LLM_NODES`) | In-graph Ollama LLM nodes (`OllamaGenerateV2`, vision, etc.) for prompt-building / captioning. Needs a reachable Ollama server (host or network) |
| [ComfyUI-AdvancedTiling](https://github.com/JosefKuchar/ComfyUI-AdvancedTiling) | texture (`SEED_TEXTURE_NODES`) | Seamless/tileable generation via circular padding and toroidal attention (GPL-3.0). Seeded as `comfyui-advanced-tiling`, the dir Manager installs it to (ComfyUI v0.49.0 also adds native `SeamlessTiling`/`SeamlessTilingVAE`) |
| [ComfyUI-Universal-Seamless-Tiles](https://github.com/OliverCrosby/ComfyUI-Universal-Seamless-Tiles) | texture (`SEED_TEXTURE_NODES`) | Seamless tiling for DiT models (Flux and friends) |
| [ComfyUI-Direct3D-S2](nodes/ComfyUI-Direct3D-S2) (this repo) | 3d (`SEED_3D_NODES`) | **`-3d` images only.** Image → mesh with [Direct3D-S2](https://github.com/DreamTechAI/Direct3D-S2). See [Direct3D-S2](#direct3d-s2--3d-tags) |

> **Music, SFX, and new image models in ComfyUI `v0.49.0` core (no extra pack needed):**
> - **Music / Song making (core):** **ACE Music V1 Flash** (editable songs via `AceMusicFlashGenerateABC` → `TextEncodeAceMusicFlash` → `EmptyAceMusicFlashLatentAudio`, INT8 ConvRot single checkpoint), **ACE-Step 1.5 / XL** (MIT), **YuE2** (with v0.48's 38-layer checkpoint depth fix for 4.6B models), **MiniMax-Music3**, and **Stable Audio 3** (Medium / Small-Music / Small-SFX).
> - **Image generation & editing (core, 24 GB RTX 3090 friendly):** **FLUX.2 Klein 4B** (Apache-2.0), **Z-Image-Turbo** (Apache-2.0), **FLUX 3 Image Klein 5.6B** (INT8 ConvRot), **Ideogram 4.6** (local open weights + `Ideogram4Scheduler` + `Ideogram46Snapback`), **Qwen Image 2.1** (7B RGBA multi-ref), **BiRefNet-v2**, **SenseNova U1.6 8B**, **Krea 2 Turbo**, and native **`SeamlessTiling`** / **`SeamlessTilingVAE`**. See [docs/research/audio-image-3090-2026-12.md](docs/research/audio-image-3090-2026-12.md) for weights, licenses, and workflow recipes.

> **Node code vs. model weights:** baking a pack installs its **nodes** (they appear in ComfyUI's
> menu), not the model checkpoints/LoRAs it uses. Those are downloaded on demand into the persistent
> `models` mount — TTS engines auto-download their weights on first node use; Wan/SD checkpoints you
> fetch via ComfyUI-Manager or the HuggingFace Downloader. See [model weights](#model-weights-not-baked) below.

> Each `SEED_*_NODES` flag defaults to `1` (on). Set one to `0` to skip that category
> (e.g. `SEED_VIDEO_NODES=0` on an audio-only box), or `SEED_BAKED_NODES=0` to disable all baked-node
> seeding. To add packs beyond the baked set, install them from ComfyUI-Manager, drop them into the
> `custom_nodes` mount, or list them in [`scripts/node-manifest.txt`](scripts/node-manifest.txt) and
> set `BOOTSTRAP_NODES=1` (a runtime git-clone, unlike the baked set).

> Any custom_nodes you drop into the mount — baked, bootstrapped, or your own — get their
> `requirements.txt` (and `install.py`) auto-installed on the next boot, keyed on a content hash
> so it only reinstalls when a pack's deps actually change (`FORCE_NODE_REQS=1` to force it).

> Baked packs are seeded into `custom_nodes` once and never overwrite an existing copy. To pick up
> a newer baked version after an image upgrade, delete that pack's directory from `custom_nodes`
> and reboot the container — it re-seeds from the image.

**System tools (apt):** `ffmpeg` (VideoHelperSuite decode/encode — `ffmpeg -version` works
in-container), `git`, `aria2` (fast model downloads), `espeak-ng` (phonemizer for TTS), plus the
`libgl1`/`libgl1-mesa-glx`/`libglib2.0-0` libraries OpenCV needs.

**Python (baked into the conda env, so they survive a container recreate):** `accelerate==1.16.0`,
`transformers==5.27.1`, `opencv-python-headless==5.1.0.95`, `imageio-ffmpeg==0.8.2`, `deepdiff==9.3.0`,
`ollama==0.6.0` + `dotenv`, `onnxruntime==1.32.0`, `onnx==1.22.0`, `huggingface_hub[cli]==2.8.0`,
`gguf`, plus everything TTS-Audio-Suite v6.1.0 and Frame-Interpolation require (with CVE-patched floors
for `aiohttp>=3.14.4`, `Pillow>=13.0.0`, `urllib3>=2.8.0`, `cryptography>=50.0.0`, `protobuf>=6.33.5`,
`diffusers>=0.38.0`). SageAttention + `ComfyUI-MMAudio` (`open-clip-torch`, `timm`) ship on `-sage`.

### Model weights (not baked)

Baking a pack ships its **node code**, not the models it uses — model weights are **not** baked (that
keeps the image lean). TTS engines and other packs lazy-download their weights on first use into
`HF_HOME`/`TORCH_HOME`, which default to `models/.cache/…` inside the persistent `models` mount — so
first-use downloads survive `docker compose down && up`. Larger checkpoints you fetch yourself via
ComfyUI-Manager or the HuggingFace Downloader into the `models` mount. Prefer `.safetensors` over
pickled `.ckpt`/`.pt` checkpoints (see [docs/research/cve-review-2026-12.md](docs/research/cve-review-2026-12.md)
regarding PyTorch 2.9.1 `CVE-2026-24747`).

**Audio & Music weights (core ComfyUI v0.49.0 + baked packs):**

| Category | Model | Recommended 24 GB weights | Target dir |
| --- | --- | --- | --- |
| Song (editable) | **ACE Music V1 Flash** (core) | `Comfy-Org/ACE-Music-V1-Flash` (`ace_music_v1_flash_int8_convrot.safetensors`) | `models/checkpoints/` |
| Song (MIT) | **ACE-Step 1.5 / XL** (core) | `ace_step_v1_3.5b.safetensors` / XL-Turbo 4B | `models/checkpoints/` |
| Song (lyrics/score) | **YuE2 3B / RS-FTW 4.6B** (core) | `Comfy-Org/YuE2` INT8/BF16 + `SheetSage2` | `models/checkpoints/` + `models/audio_encoders/` |
| Song | **MiniMax-Music3** (core) | `Comfy-Org/MiniMax-Music-3` (`dit_int8_convrot` + pruned text enc + DAV VAE) | `models/diffusion_models/`, `text_encoders/`, `vae/` |
| Beds / SFX | **Stable Audio 3** (core) | `Comfy-Org/stable-audio-3` (Medium / Small-Music / Small-SFX + T5Gemma) | `models/checkpoints/` + `models/text_encoders/` |
| Text-to-SFX | **MOSS-SoundEffect v2** (TTS-Audio-Suite) | Auto-downloaded (`OpenMOSS-Team/MOSS-SoundEffect-v2.0`, Apache-2.0) | `HF_HOME` |
| Video-to-Audio Foley | **MMAudio** (`-sage` only) | `Kijai/MMAudio_safetensors` + BigVGAN (CC BY-NC) | `models/mmaudio/` |
| TTS / Voice Cloning | **TTS-Audio-Suite v6.1.0** (22 engines) | Qwen3-TTS 1.7B, ChatterBox 23L V3, Fish S2 Pro, Higgs v3, IndexTTS 2.5, TADA, ZONOS3-Mini, RVC | Auto-downloaded to `HF_HOME` |

**New Image models (core ComfyUI v0.49.0 + baked `ComfyUI-GGUF`, RTX 3090 24 GB friendly):**

| Use | Model | Recommended 24 GB weights |
| --- | --- | --- |
| General / multi-ref (Apache-2.0) | **FLUX.2 Klein 4B**, **Z-Image-Turbo** | Official safetensors or GGUF via `UnetLoaderGGUF` |
| Compact editor | **FLUX 3 Image Klein 5.6B** | INT8 ConvRot + Qwen3-VL 4B |
| Typography & multi-step edits | **Ideogram 4.6** | INT8 ConvRot + Qwen3-VL 8B + FLUX.2 VAE (`Ideogram4Scheduler` + `Ideogram46Snapback`) |
| RGBA cutouts / multi-object edits | **Qwen Image 2.1** (7B) + **BiRefNet-v2** | INT8 ConvRot DiT + Qwen3-VL 8B + BF16 VAE |
| PBR textures & seamless tiles | **Native `SeamlessTiling`** + **Comfy Tatami** | Core `SeamlessTiling`/`SeamlessTilingVAE` + Tatami PBR LoRAs |

## Quick start (generic)

```bash
cp .env.example .env      # optional; defaults work
docker compose up -d
# open http://localhost:8188
```

Data lives under `./data/` by default (models, custom_nodes, output, input).

## RTX 3090 / TrueNAS

Use `docker-compose-3090-sample.yml`. It is a 1:1 replacement for the old
`lecode-official` stack — only the image owner changed, plus a research-backed 3090
`command:`/env. In Portainer, swap the compose and redeploy; the Manager fix applies on
recreate.

## Environment variables (compatible with lecode's image)

| Var | Default | Meaning |
|---|---|---|
| `IMAGE_TAG` | `latest` | Image tag to run |
| `COMFYUI_BIND_HOST` | `127.0.0.1` | Host interface to bind (`127.0.0.1` by default for safety; set your LAN IP or `0.0.0.0` only on a trusted LAN / behind auth) |
| `COMFYUI_PORT` | `8188` | Host port published to ComfyUI's `8188` |
| `GPU_COUNT` | `1` | Number of GPUs reserved for the container |
| `USER_ID` / `GROUP_ID` | `1000` | Host uid/gid that should own files in the mounts |
| `MODELS_PATH` | `./data/models` | Models mount (the 3090 sample sets its own host default) |
| `CUSTOM_NODES_PATH` | `./data/custom_nodes` | Custom nodes mount |
| `OUTPUT_PATH` | `./data/output` | Output mount |
| `INPUT_PATH` | `./data/input` | Input mount |
| `WORKFLOWS_PATH` | (3090 samples only) | Saved-workflows mount used by the 3090 sample stacks |
| `SEED_BAKED_NODES` | `1` | Baked node packs are seeded into `custom_nodes` on boot. Set `0` to disable all seeding (bare ComfyUI + Manager) |
| `SEED_AUDIO_NODES` | `1` | Set `0` to skip the audio packs (TTS-Audio-Suite, plus ComfyUI-MMAudio in `-sage`) |
| `SEED_VIDEO_NODES` | `1` | Set `0` to skip the video packs (WanVideoWrapper, VideoHelperSuite, Frame-Interpolation) |
| `SEED_HELPER_NODES` | `1` | Set `0` to skip the helper packs (KJNodes, essentials, HuggingFace Downloader, ComfyUI-GGUF) |
| `SEED_LLM_NODES` | `1` | Set `0` to skip the LLM pack (comfyui-ollama) |
| `SEED_TEXTURE_NODES` | `1` | Set `0` to skip the texture tiling packs (AdvancedTiling, Universal-Seamless-Tiles) |
| `SEED_3D_NODES` | `1` | Set `0` to skip the 3D pack (ComfyUI-Direct3D-S2). Only the `-3d` image bakes it |
| `DISABLE_RUNTIME_NODE_REQS` | `0` | Set `1` to disable the on-boot root `pip install` / `install.py` loop completely |
| `ALLOW_RUNTIME_INSTALL_PY` | `1` | Set `0` to skip running `install.py` scripts on boot while still installing `requirements.txt` |
| `BOOTSTRAP_NODES` | unset | Set `1` to git-clone **extra** packs from `scripts/node-manifest.txt` on first boot. The supported packs are already baked in — this is only for additions |
| `MANAGER_NETWORK_MODE` | `personal_cloud` | Manager v4.6 network mode, **enforced** into `user/__manager/config.ini` every boot. `personal_cloud` unlocks registry/model APIs on a non-loopback container listen; set `public` to lock down |
| `MANAGER_SECURITY_LEVEL` | `normal` | Manager v4.6 security level, enforced every boot (`strong` locks down further) |
| `MANAGER_ALLOW_GIT_URL_INSTALL` | `False` | Manager v4.6 explicit opt-in for arbitrary git-URL custom-node installs (off by default) |
| `MANAGER_ALLOW_PIP_INSTALL` | `False` | Manager v4.6 explicit opt-in for arbitrary pip package installs via Manager (off by default) |
| `MANAGER_CHANNEL_URL` | `default` channel URL | Enforced as Manager's `channel_url` every boot (with `default_cache_as_channel_url = True`) so Manager's boot refresh of `custom-node-list.json` lands in the cache file installs read |
| `USE_SAGE_ATTENTION` | `1` in `-sage` images, `0` in `-3d`, else unset | On the `-sage` image, appends `--use-sage-attention` (and drops `--use-pytorch-cross-attention`). Set `0` to disable. No effect on the base image |

## Versioning

Images use **calendar versioning** — the date says *when it was built*, a separate tag says *what
ComfyUI is inside*:

| Tag | Meaning | Mutable? |
| --- | --- | --- |
| `latest` / `latest-sage` / `latest-3d` | Newest build (moves on every `main` merge) | yes |
| `YY.MM.DD` / `YY.MM.DD-sage` | A dated, frozen snapshot | no |
| `comfyui-<ver>` / `-sage` | Newest build of a given ComfyUI version | yes |
| `YY.MM.DD-comfyui-<ver>` / `-sage` | Dated snapshot + its ComfyUI version | no |
| `sha-<sha>` / `-sage` | Exact commit build | no |

Every `-sage` row has a matching `-3d` tag.

- **Track current:** leave `IMAGE_TAG` unset (defaults to `latest` / `latest-sage`) and
  `docker compose pull && docker compose up -d` to refresh.
- **Pin reproducibly:** set `IMAGE_TAG=YY.MM.DD-sage` (or `-comfyui-<ver>-sage`).

Releases are dated (`vYY.MM.DD`). The weekly upstream-ComfyUI bump is automated end to end: it opens a
PR, CI validates the base + sage images, it auto-merges on green, and a dated release is cut
automatically. Cut a manual release any time with
`gh release create v$(date -u +%y.%m.%d) --target main --generate-notes`. (`v0.8.0` is the last
SemVer release; CalVer starts with the next one.)

## Updating

- **Pull a new image:** `docker compose pull && docker compose up -d`.
- **Bump ComfyUI core:** fully automated. A weekly workflow opens a PR bumping `ARG COMFYUI_REF`/
  `COMFYUI_VERSION` to the latest ComfyUI release; CI builds + smoke-tests base and `-sage`; on green
  it auto-merges (moving `latest`/`latest-sage`) and a dated `vYY.MM.DD` release is cut with the
  pinned images. To pin a specific ComfyUI yourself, build with
  `--target base --build-arg COMFYUI_REF=v0.38.0 --build-arg COMFYUI_VERSION=0.38.0`.
  The `-sage` image is `docker build --target sage .`.

The weekly bump requires a repository Actions secret named **`BUMP_TOKEN`**. The owner must
create a fine-grained PAT with resource owner `carmelosantana`, access only to `comfyui-docker`,
and repository permissions **Contents: Read and write** and **Pull requests: Read and write**.
**Workflows: Read and write** is needed only if the bump changes `.github/workflows`.
Paste the token directly into GitHub's repository **Settings → Secrets and variables → Actions**;
do not put it in an issue, chat, or file. A PAT is needed here so the generated PR triggers CI;
PRs created with `GITHUB_TOKEN` do not trigger the normal pull-request workflows.
If the secret is missing, the bump and release workflows now stop at a **Require BUMP_TOKEN** step
that names the secret and its permissions (previously `create-pull-request` failed with
"Input 'token' not supplied").

Auto-merge also needs **Settings → General → Pull Requests → Allow auto-merge** and a protection
rule for `main` under **Settings → Branches** with **Require status checks to pass before merging**:
select both **`build`** and **`build-sage`** from GitHub Actions. These settings were already present
on 2026-09-27; only `BUMP_TOKEN` was missing. The existing bump workflow enables auto-merge on its
generated PRs, so adding the secret restores that existing behavior. Manual upgrade PRs still
require the maintainer's merge decision.

See [the v0.37.0 upgrade review](docs/upgrade-0.37.0.md) for compatibility changes and the
approval-gated shared-GPU deployment checklist.

## Node packs on by default (and how to disable)

The voice, video, helper, LLM, and texture node packs listed in
[What's baked into the image](#whats-baked-into-the-image) are **baked in and on by default** — no
`BOOTSTRAP_NODES` needed. Turn a category off with an env var when you don't need it:

| Env | Default | Effect |
|---|---|---|
| `SEED_BAKED_NODES` | `1` | Set `0` to disable **all** baked-node seeding (bare ComfyUI + Manager) |
| `SEED_AUDIO_NODES` | `1` | Set `0` to skip TTS-Audio-Suite |
| `SEED_VIDEO_NODES` | `1` | Set `0` to skip WanVideoWrapper, VideoHelperSuite, Frame-Interpolation |
| `SEED_HELPER_NODES` | `1` | Set `0` to skip KJNodes, essentials, HuggingFace Downloader |
| `SEED_LLM_NODES` | `1` | Set `0` to skip comfyui-ollama |
| `SEED_TEXTURE_NODES` | `1` | Set `0` to skip AdvancedTiling and Universal-Seamless-Tiles |
| `SEED_3D_NODES` | `1` | Set `0` to skip ComfyUI-Direct3D-S2 (`-3d` images only) |

To add packs **beyond** the baked set, install them from ComfyUI-Manager, drop them into the
`custom_nodes` mount, or list their git URLs in `scripts/node-manifest.txt` and set
`BOOTSTRAP_NODES=1` (a runtime git-clone on first boot, unlike the reliable baked set).

## Custom-node Python dependencies

The image bakes the heavy deps many video/vision packs need — `accelerate`,
`opencv-python-headless` (cv2), `transformers`, `deepdiff`, `ollama` — plus a system **`ffmpeg`**
on `PATH` (VideoHelperSuite shells out to it). On every boot the entrypoint also runs
`pip install -r requirements.txt` and `install.py` for each pack in `custom_nodes`, keyed on a
content hash stored **off** the persistent mount (`$COMFYUI_DIR/.node-deps-state`) — so deps are
reinstalled into the fresh conda env after a `docker compose down && up` (the env is not a mount).
A pack whose install fails logs a warning and never crashes boot. Force a reinstall with
`FORCE_NODE_REQS=1`.

## ComfyUI-MCP / Manager management API

The Manager v4 install/model API needs `network_mode = personal_cloud` (the default here) —
**not** `public` or `private` — because the container listens on `0.0.0.0` (non-loopback); Manager
blocks those actions in any other mode. The config is enforced into `user/__manager/config.ini`
before ComfyUI starts (Manager caches it on first read), so redeploying corrects a stale value.

If a client gets **`405 Method Not Allowed` on `/v2/manager/queue/start`**, that is a *client* bug,
not an image one: that route is **GET-only**. The correct v4 flow is `POST /v2/manager/queue/task`
(kind `install`/`install_model`) then `GET /v2/manager/queue/start`.

## SageAttention build (`-sage` tags)

For video generation on Ampere (RTX 3090), the `*-sage` / `latest-sage` image variant enables
ComfyUI's `--use-sage-attention` — the largest real attention speedup on that hardware. It is the
same image as the default, plus SageAttention 2.x compiled from pinned upstream source
(`thu-ml/SageAttention`) in the matching `pytorch/pytorch:…-devel` build stage — no untrusted
prebuilt wheels.

- **Run it:** point your stack at a `-sage` tag (e.g. `ghcr.io/carmelosantana/comfyui-docker:latest-sage`).
  Sage attention is **on by default** (`USE_SAGE_ATTENTION=1` baked in). Set `USE_SAGE_ATTENTION=0`
  in the environment to A/B against the default backend without a rebuild. `--use-sage-attention`
  replaces `--use-pytorch-cross-attention`, so drop that flag from your `command:`.
- **3090 sample:** `docker-compose-3090-sage-sample.yml` is the swap-and-go stack.
- **Requires an NVIDIA GPU at runtime** (the kernels are CUDA). CI only verifies the package builds
  and installs; real kernel execution is validated on the GPU.

> **⚠️ Do not use the global `--use-sage-attention` flag on fp8 image models.** SageAttention
> produces all-black / NaN output on fp8 **image** checkpoints (Qwen-Image, Flux). It is meant for
> **video** (Wan). On a mixed image+video box, keep `USE_SAGE_ATTENTION=0` (so image generation is
> correct) and enable Sage **per-workflow** on the video model with KJNodes'
> **"Patch Sage Attention KJ"** node — that scopes the speedup to the graph that benefits, instead
> of the process-wide flag that breaks image gen.

## Direct3D-S2 (`-3d` tags)

> Image-to-mesh jobs go through the ComfyUI API: POST the [example workflow](#example-api-workflow)
> to `/prompt`. The shared box is one RTX 3090. Check `/queue` and `/system_stats` before a run, and
> never pre-empt another job.

The `-3d` image (`docker build --target mesh3d .`) is `base` plus
[Direct3D-S2](https://github.com/DreamTechAI/Direct3D-S2) image-to-mesh. It is built from `base`,
not `sage`, and runs with `USE_SAGE_ATTENTION=0`.

- **Why a separate image:** Direct3D-S2 needs flash-attn and a small CUDA extension (`udf_ext`). They are compiled in a devel stage against the image's own torch 2.9.1 / CUDA 13.0
  for the 3090 (sm_86). The sparse-conv backend is torchsparse, built from a pinned commit with
  `FORCE_CUDA=1` (there is no GPU during `docker build`; without it setup.py silently builds a
  CPU-only backend). The published checkpoints were saved with torchsparse: under spconv the sparse
  VAE/DiT weights fail to load (`conv.kernel` vs `conv.weight`). The nodes force
  `SPARSE_BACKEND=torchsparse`, and a build guard fails if the backend lacks its CUDA kernels. Every
  package already in `base` is held at its version while the 3D deps install, so they cannot move
  torch or anything the other packs use. `latest` and `latest-sage` are unchanged.
- **Nodes:** `Direct3DS2ModelLoader` → `Direct3DS2ImageToMesh` → `Direct3DS2SaveMesh`. A small pack
  that lives in this repo ([`nodes/ComfyUI-Direct3D-S2`](nodes/ComfyUI-Direct3D-S2)). It does not
  use a third-party wrapper. Upstream code is pinned to `a1cf235`.
- **Inputs:** wire `LoadImage`'s `IMAGE` *and* `MASK` to pass an RGBA image. The pipeline then
  skips background removal. Without a mask it runs BiRefNet, and so it does when the image has no
  alpha channel (LoadImage's 64x64 placeholder mask) or an alpha that is fully opaque.
- **Licences:** only permissive code ships. Direct3D-S2 code and weights are MIT, flash-attn is
  BSD-3, and torchsparse is MIT (its unused `rootpath` import is dropped, so that package does not ship). The image encoder is DINOv2 (Apache-2.0) and background
  removal is BiRefNet (MIT). Both run remote code on first use, so both are pinned to fixed commits.
  Do not swap in DINOv3 or RMBG (non-commercial). Upstream's optional `remesh` step is removed. It
  needs nvdiffrast (research-only) and pymeshfix/igraph (GPL), so none of those are installed, and
  a build guard fails if they appear.
- **Pickled weights:** the `.ckpt` files are loaded with `torch.load(weights_only=True)`, and a build
  guard keeps it that way. Weights are pinned to HF revision `8b04a8e`. Once they are staged in
  `HF_HOME`, `HF_HUB_OFFLINE=1` loads that same snapshot with no network.
- **Weights:** `wushuang98/Direct3D-S2` (~4.2 GB for one version), DINOv2 ViT-L/14-reg (~1.2 GB),
  and BiRefNet if used. They download on the first loader run into `HF_HOME`/`TORCH_HOME` on the
  `models` mount. Nothing is baked.
- **VRAM:** `sdf_resolution` 512 needs ~10 GB; a 1024 run peaked near 21 GB in the sandboxed
  reference run on the 3090. Inside ComfyUI (torch 2.9 / cuDNN 9) the same job with every model on the
  GPU hit 22 GiB allocated and ran out of memory in the 512-stage refiner, so `ImageToMesh` keeps only
  what is running on the GPU: the stage's VAE, DiT and DINOv2 encoder while it samples, and the
  refiner alone while it refines (upstream holds two DINOv2 ViT-L copies and all three stages at
  once). Models move over PCIe between stages, a few seconds per job. The loader keeps the pipeline in CPU RAM. `ImageToMesh` evicts
  ComfyUI's cached models, moves the pipeline to the GPU for the run, and with `unload_after`
  (default on) moves it back and frees the VRAM, also when the run fails. With `unload_after` off
  the last stage's models (a few GB) stay on the GPU, where ComfyUI's own model manager cannot
  evict them, until the next Direct3D-S2 run unloads them.
- **Sampler settings** (optional inputs, upstream defaults): `dense_steps`/`dense_guidance` (50 /
  7.0), `sparse_512_steps`/`sparse_512_guidance` (30 / 7.0), `sparse_1024_steps`/`sparse_1024_guidance`
  (15 / 7.0), `mc_threshold` (0.2), `remove_interior` (true; upstream applies it to the 1024 stage).
- **`deterministic`** (default off): turns on `torch.use_deterministic_algorithms` (warn-only),
  `cudnn.deterministic` and sets `cudnn.benchmark` off for that run only, then restores
  ComfyUI's settings. Custom CUDA kernels (torchsparse, flash-attn) are outside its reach, so it
  reduces run-to-run drift but does not promise identical meshes: compare the hashes of a
  same-seed re-run to find out.
- **Provenance:** each saved mesh gets a `<file>.json` sidecar. It records the seed, resolution,
  weights version and sha256 of every weight file. It also holds the input's pixel sha256 (hash of
  the exact RGBA pixels passed in, not the source file), the sampler settings, the `deterministic`
  flag, the sparse backend and the mesh's own sha256.
- **Verified:** CI builds the image, runs the pack's unit tests, boots `--cpu` and checks the
  three nodes register. The checkpoint-compat test (`tests/test_direct3d_s2_nodes.py`) strict-loads
  every v1.1 checkpoint into its model under torchsparse when the weights are mounted
  (`D3DS2_WEIGHTS`; see the file's docstring); CI has no weights, so it skips it there. GPU renders
  are not run in CI.

### Known issue: 1024 jobs OOM on a 24 GB card inside ComfyUI

As of v26.10.19 (2026-10-20), a 1024 run on the RTX 3090 still fails with CUDA OOM in the 512-stage
refiner. Stage-wise offload cut peak *allocated* memory from 22,051 MiB to 15,937 MiB. But peak
*reserved* stays at 23,744 MiB, the card's ceiling: about 8 GiB is lost to fragmentation in
ComfyUI's default `cudaMallocAsync` allocator on the refiner's dense 512³ tensors. The sandboxed
reference run used PyTorch's native caching allocator and fit at 21.05 GB. Next thing to try
(untested): start ComfyUI with `--disable-cuda-malloc` and
`PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` (see [docs/gpu-settings.md](docs/gpu-settings.md)).

**Upgrading:** the pack is seeded only when absent. Move `custom_nodes/ComfyUI-Direct3D-S2` aside
(rename it to `ComfyUI-Direct3D-S2.disabled`) before restarting on a new image. Check with
`grep -c 'def staged'` on both `/opt/comfyui-baked-nodes/…/nodes.py` and
`/opt/comfyui/custom_nodes/…/nodes.py`: both should print 1.

### Example API workflow

[`workflows/direct3d-s2-image-to-mesh.api.json`](workflows/direct3d-s2-image-to-mesh.api.json) is
in ComfyUI's API format: `LoadImage` (an RGBA PNG in ComfyUI's `input` folder, its `MASK` wired to
`mask` so BiRefNet is skipped) → `Direct3DS2ModelLoader` (v1.1) → `Direct3DS2ImageToMesh` (1024,
seed 6400, every setting at its default) → `Direct3DS2SaveMesh` (GLB plus `.json` sidecar). Set the
image name and output prefix, then queue it:

```bash
jq '{prompt: (.["1"].inputs.image = "my-rgba.png" | .["4"].inputs.filename_prefix = "3d/my-mesh")}' \
  workflows/direct3d-s2-image-to-mesh.api.json | curl -fsS -X POST -H 'Content-Type: application/json' \
  --data @- http://comfyui:8188/prompt
```

The shipped `example-rgba.png` name is a placeholder, so set `image` before posting. The first run
downloads the weights (see above). A 1024 run took about 135 s in the sandboxed reference run on
the 3090.

## Publishing (maintainer note)

CI publishes to `ghcr.io/carmelosantana/comfyui-docker` on pushes to `main`, version tags, and a
weekly schedule. **First-time setup:** enable Actions on the fork, and after the first publish set
the GHCR package visibility to public. The automated bump/auto-merge/auto-release flow requires a
fine-grained PAT stored as the repo secret `BUMP_TOKEN` (Contents + Pull requests: read/write) —
`GITHUB_TOKEN` cannot trigger CI on its own PRs or create release-triggering tags. It also requires
*Settings → General → Allow auto-merge* on, and a branch-protection rule on `main` requiring the
`build` and `build-sage` checks. Pull requests build + smoke-test but do not push.

On main, CI builds each of base, Sage and 3D once. It pushes temporary
`candidate-<run-id>` tags to GHCR, pulls each image by digest for CPU smoke
tests and attests the results. Use the published tags for deployment.
Only after all three variants pass does CI update `latest`, `latest-sage`,
`latest-3d`, ComfyUI version tags and commit tags. Weekly builds bypass the cache.

Cut dated releases from a successfully published main commit. A tag such as
`v26.12.18` copies the three full-commit image indexes to dated aliases without
rebuilding. CI checks the resulting digests. If a publish fails, rerun failed
jobs on main first, then on the tag. A tag alone cannot build a missing image.

## Cleaning up a migrated install

If you bind-mounted an old full ComfyUI install directory, `scripts/cleanup-legacy-comfyui.sh`
reversibly moves everything except `models input output custom_nodes user` into a timestamped
backup folder. Dry-run first:

```bash
sudo bash scripts/cleanup-legacy-comfyui.sh --dry-run /path/to/ComfyUI
sudo bash scripts/cleanup-legacy-comfyui.sh --apply   /path/to/ComfyUI
```

## Credits

Forked from [lecode-official/comfyui-docker](https://github.com/lecode-official/comfyui-docker)
(MIT © David Neumann).
