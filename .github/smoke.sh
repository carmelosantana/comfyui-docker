#!/usr/bin/env bash
set -euo pipefail
target=$1
image=$2
if [[ $target == mesh3d ]]; then
    docker run --rm --entrypoint python -v "$PWD:/repo:ro" -w /opt/comfyui "$image" \
        /repo/tests/test_direct3d_s2_nodes.py
fi
docker run -d --name smoke -e USE_SAGE_ATTENTION=0 -p 127.0.0.1:8188:8188 "$image" --cpu
trap 'docker logs smoke; docker rm -f smoke' EXIT
curl -fsS --retry 60 --retry-delay 5 --retry-all-errors --retry-max-time 300 --max-time 10 http://127.0.0.1:8188/ >/dev/null
expected=$(grep -oP '^ARG COMFYUI_MANAGER_VERSION=\K.*' Dockerfile)
ver=$(docker exec smoke git -C /opt/comfyui-manager describe --tags --always)
pkg=$(docker exec smoke python -c 'from importlib.metadata import version; print(version("comfyui-manager"))')
echo "Manager git=$ver pkg=$pkg expected=$expected"
[[ ${ver#v} == "${expected#v}" && ${pkg#v} == "${expected#v}" ]]
args=()
if [[ $target == sage ]]; then
    docker exec smoke pip show sageattention
    docker exec smoke python -c "import importlib.util,sys; sys.exit(0 if importlib.util.find_spec('sageattention') else 1)"
    args+=(--sage)
fi
python3 tests/check_sam3d_nodes.py
python3 tests/check_manager_channel.py
python3 tests/check_texture_nodes.py
python3 tests/check_audio_image_nodes.py "${args[@]}"
if [[ $target == mesh3d ]]; then
    python3 tests/check_direct3d_s2_nodes.py
fi
