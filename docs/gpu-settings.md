# Per-GPU runtime settings

These are **boot flags** appended to ComfyUI's `main.py` (via the compose `command:`) and a
couple of env vars, verified against ComfyUI `v0.49.0` `comfy/cli_args.py` (see
[docs/research/audio-image-3090-2026-12.md](research/audio-image-3090-2026-12.md)). Golden rule
for a 24 GB card: **pass no VRAM-mode flag** and let ComfyUI's DynamicVRAM/AIMDO smart memory
manage.

## RTX 3090 (24 GB, Ampere `sm_86`) — defaults in `docker-compose-3090-sample.yml`

- **Base image (`latest`):** `command: ["--use-pytorch-cross-attention", "--reserve-vram", "1"]`
- **Sage/video image (`latest-sage`, mixed workload):** `USE_SAGE_ATTENTION=0` + `command: ["--reserve-vram", "1"]`, then enable Sage per video workflow via KJNodes' **"Patch Sage Attention KJ"** node.
- **Allocator env vars:** leave `PYTORCH_ALLOC_CONF` and `PYTORCH_CUDA_ALLOC_CONF` **unset** by default.

### Why these defaults (and what v0.49.0 already turns on for you)

- **Automatic DynamicVRAM + AIMDO 0.6.2 + async offload:** on NVIDIA with torch 2.9+ and CUDA 13.0,
  ComfyUI v0.49.0 automatically enables DynamicVRAM, 2 async weight-offload streams (`--async-offload 2`),
  host-RAM pressure caching (`--cache-ram`, 10% active headroom clamped to 2–10 GB), and
  `comfy-kitchen 0.2.44`'s optimized **CUDA backend** (gated on CUDA ≥ 13.0).
- **No `--highvram`/`--gpu-only`:** pinning a ~16 GB model + TTS + video VAE decode invites OOM and
  bypasses normal DynamicVRAM selection.
- **No `--normalvram`:** that flag does not exist in `comfy/cli_args.py` and crashes startup. "Normal" = no flag.
- **No bare `--fast` or FP8 compute flags:** Ampere (`sm_86`) has **no native FP8 tensor cores**
  (`comfy/model_management.py` gates FP8 compute at `sm_89+`). FP8 is storage-only on 3090 (saves VRAM,
  zero compute speedup). Bare `--fast` turns on all experimental flags including `autotune`, which
  also disables automatic `cudaMallocAsync`.
- **Prefer INT8 ConvRot or GGUF quants on 24 GB:** for newer models (ACE Music V1 Flash, FLUX 3
  Image Klein, Ideogram 4.6, Qwen Image 2.1, MiniMax-Music3), prefer official **INT8 ConvRot**
  safetensors or **GGUF** quants (supported out of the box via baked `ComfyUI-GGUF`).
- **`--use-pytorch-cross-attention`:** selects PyTorch SDPA (FlashAttention / memory-efficient
  Ampere kernels) with zero extra dependencies.
- **`--reserve-vram 1`:** 1 GiB OS/display safety margin; drop to `0` on a dedicated headless GPU.
- **Allocator truth on PyTorch 2.9.1 (`cudaMallocAsync` vs `expandable_segments`):** ComfyUI's
  `cuda_malloc.py` automatically appends `backend:cudaMallocAsync` to `PYTORCH_CUDA_ALLOC_CONF`
  on torch `2.9.1+cu130`. PyTorch 2.9.1's `CUDACachingAllocator` selects its CUDA backend from
  `PYTORCH_CUDA_ALLOC_CONF`, and `cudaMallocAsync` does **not** implement `expandable_segments` —
  so exporting `PYTORCH_ALLOC_CONF=expandable_segments:True` alongside default `cudaMallocAsync`
  was a no-op and has been removed from the 3090 sample compose files.

### Verified opt-in optimizations & diagnostics (ComfyUI v0.49.0)

| Flag / Node | When to use on RTX 3090 | Caveats |
| --- | --- | --- |
| `--cuda-malloc --fast diffusion_graphs` | Repeated fixed-shape runs on **Qwen Image 2.1**, **Krea 2**, or **LTXAV** | Opt-in only; requires `cudaMallocAsync`; avoid bare `--fast` |
| `BlockSparseAttention` (Spark) node | Long video sequences (per-workflow node, not a CLI flag) | Default 20% keep; test quality vs dense SDPA (check edges/flicker) |
| `Patch Sage Attention KJ` node (`-sage` image) | Video models (Wan) on a mixed image+video server | Keep `USE_SAGE_ATTENTION=0` globally so FP8 image models don't produce black/NaN frames |
| `--vram-headroom 1` | Shared GPU where another process periodically claims VRAM | Extra free-VRAM target under DynamicVRAM; don't stack large margins |
| `--enable-triton-backend` | Experimenting with `comfy-kitchen`'s Triton backend (on `-sage` which ships Triton 3.5.1) | Off by default; inspect startup backend log first |
| `--disable-cuda-malloc` + `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` | **Diagnostic only** for repeatable `cudaMallocAsync` fragmentation OOMs (e.g. Direct3D-S2 1024 dense 512³ refiner) | Do not combine with `--fast diffusion_graphs` |

## Per-GPU table

| GPU (arch) | VRAM mode | Attention | Precision notes | reserve-vram | Other |
|---|---|---|---|---|---|
| RTX 3090 24 GB (Ampere `sm_86`) | none (DynamicVRAM default) | `--use-pytorch-cross-attention` (+per-workflow Sage on video) | bf16 native; prefer INT8 ConvRot / GGUF; fp8 = storage-only | `1` (`0` if dedicated) | Keep automatic `cudaMallocAsync`; never `--highvram` / bare `--fast` |
| RTX 4090 24 GB (Ada `sm_89`) | none (DynamicVRAM default) | `--use-pytorch-cross-attention` (+sage if built) | native fp8 tensor cores → `--fast fp8_matrix_mult`/`fp16_accumulation` help | `1` | fp8 gives real compute speedup here |
| RTX 4080 16 GB (Ada `sm_89`) | none (DynamicVRAM auto-offload) | `--use-pytorch-cross-attention` | prefer fp8/INT8/GGUF weights to fit 16 GB; native fp8 speedup | `0.5`–`1` | more offload / tiled VAE |
| RTX 3060 12 GB (Ampere `sm_86`) | none (DynamicVRAM offload); `--novram` only if needed | `--use-pytorch-cross-attention` | INT8/GGUF/fp8 storage to fit; no fp8 speedup | `0.5` | heavy offload; slow but works |

Sources: ComfyUI `v0.49.0` `comfy/cli_args.py`, `cuda_malloc.py`, `comfy/model_management.py`;
PyTorch `v2.9.1` `CUDACachingAllocator.cpp`; https://docs.comfy.org/development/comfyui-server/startup-flags .
