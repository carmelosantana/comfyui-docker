#!/usr/bin/env bash
# Resolve the complete set before changing any public aliases. Copy OCI indexes
# by digest to preserve the tested platform manifests, SBOM and provenance.
set -euo pipefail
version=$(grep -oP '^ARG COMFYUI_VERSION=\K.*' Dockerfile)
ref=$1
suffixes=('' -sage -3d)
if [[ $ref == main ]]; then
    source_tag="candidate-$GITHUB_RUN_ID"
elif [[ $ref =~ ^v[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    source_tag="sha-$GITHUB_SHA"
else
    exit 2
fi

resolve_digest() {
    docker buildx imagetools inspect "$1" | awk '$1=="Digest:" {print $2}'
}

digests=()
for suffix in "${suffixes[@]}"; do
    source_image="$IMAGE:$source_tag$suffix"
    digest=$(resolve_digest "$source_image")
    [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || exit 1
    digests+=("$digest")
done
for i in "${!suffixes[@]}"; do
    suffix=${suffixes[i]}
    if [[ $ref == main ]]; then
        tags=(-t "$IMAGE:latest$suffix" -t "$IMAGE:comfyui-$version$suffix"
              -t "$IMAGE:sha-${GITHUB_SHA:0:7}$suffix" -t "$IMAGE:sha-$GITHUB_SHA$suffix")
    else
        tags=(-t "$IMAGE:${ref#v}$suffix" -t "$IMAGE:${ref#v}-comfyui-$version$suffix")
    fi
    docker buildx imagetools create "${tags[@]}" "$IMAGE@${digests[i]}"
    for ((j=1; j<${#tags[@]}; j+=2)); do
        actual=$(resolve_digest "${tags[j]}")
        if [[ $actual != "${digests[i]}" ]]; then
            echo "Unexpected digest for ${tags[j]}: $actual (expected ${digests[i]})" >&2
            exit 1
        fi
        echo "Verified ${tags[j]} at $actual"
    done
done
