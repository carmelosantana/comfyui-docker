#!/bin/bash
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH" LOG="$tmp/log" IMAGE=ghcr.io/example/app GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 GITHUB_RUN_ID=123
cat > "$tmp/docker" <<'MOCK'
#!/bin/bash
echo "$*" >> "$LOG"
case "$3" in
  inspect)
    [[ $4 != *"$MISSING" ]] || exit 1
    if [[ $4 == *:latest && ${DRIFT:-} == yes ]]; then exit 1; fi
    printf 'Digest: sha256:%064d\n' 1 ;;
  create) [[ $* == *"@sha256:"* ]] ;;
  *) exit 2 ;;
esac
MOCK
chmod +x "$tmp/docker"
export MISSING=none
bash .github/publish.sh main
grep -q 'create .*:latest-sage .*:comfyui-[0-9.]*-sage .*:sha-0123456-sage ' "$LOG"
[[ $(grep -c 'imagetools create' "$LOG") == 3 ]]
: > "$LOG"
bash .github/publish.sh v26.12.18.1
grep -q 'inspect .*:sha-0123456789abcdef0123456789abcdef01234567-3d' "$LOG"
grep -q 'create .*:26.12.18.1-3d .*:26.12.18.1-comfyui-[0-9.]*-3d ' "$LOG"
! grep -q latest "$LOG" || exit 1
: > "$LOG"
if MISSING=-3d bash .github/publish.sh main; then exit 1; fi
! grep -q create "$LOG" || exit 1
if DRIFT=yes bash .github/publish.sh main; then echo "Undetected missing alias"; exit 1; fi
echo 'Promotion tests passed'
workflow=.github/workflows/build.yml
[[ $(grep -c 'uses: docker/build-push-action@' .github/actions/build/action.yml) == 1 ]]
grep -Fq 'needs: [unit-tests, stage]' "$workflow"
grep -Fq 'if: github.ref == '\''refs/heads/main' "$workflow"
# shellcheck disable=SC2016
grep -Fq 'docker pull "$IMAGE@$DIGEST"' .github/actions/build/action.yml
echo 'Build workflow tests passed'
