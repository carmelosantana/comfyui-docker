#!/usr/bin/env python3
"""Read-only smoke check: ComfyUI v0.49.0 audio/image/tiling/GGUF nodes (+ optional MMAudio)."""

import json
import sys
from urllib.request import urlopen


REQUIRED_BASE = {
    # Native ComfyUI v0.49.0 music / audio
    "AceMusicFlashGenerateABC",
    "TextEncodeAceMusicFlash",
    "EmptyAceMusicFlashLatentAudio",
    "TextEncodeAceStepAudio1.5",
    "EmptyAceStep1.5LatentAudio",
    "MiniMaxMusic3TextEncode",
    "EmptyMiniMaxMusic3LatentAudio",
    "YuE2GenerateMusic",
    # Native ComfyUI v0.48-0.49 image & seamless tiling
    "Ideogram4Scheduler",
    "SeamlessTiling",
    "SeamlessTilingVAE",
    # Baked ComfyUI-GGUF (Apache-2.0)
    "UnetLoaderGGUF",
    "CLIPLoaderGGUF",
}

REQUIRED_SAGE = {
    # Baked in -sage video image: kijai/ComfyUI-MMAudio (MIT)
    "MMAudioModelLoader",
    "MMAudioFeatureUtilsLoader",
    "MMAudioSampler",
}


def main():
    args = sys.argv[1:]
    check_sage = False
    if "--sage" in args:
        check_sage = True
        args.remove("--sage")
    base_url = args[0] if args else "http://localhost:8188"
    required = set(REQUIRED_BASE)
    if check_sage:
        required |= REQUIRED_SAGE

    with urlopen(f"{base_url.rstrip('/')}/object_info", timeout=30) as response:
        registered = json.load(response)
    missing = required - registered.keys()
    if missing:
        sys.exit(f"Missing required audio/image/GGUF nodes: {', '.join(sorted(missing))}")
    scope = "base + sage(MMAudio)" if check_sage else "base"
    print(f"All {len(required)} {scope} audio/image/GGUF node classes registered")


if __name__ == "__main__":
    main()
