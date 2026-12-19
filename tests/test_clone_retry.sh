#!/bin/bash
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH" LOG="$tmp/log"
cat > "$tmp/git" <<'MOCK'
#!/bin/bash
echo "$*" >> "$LOG"
[[ $1 == clone && $2 == example && $3 == dest ]] || exit 2
[[ $(grep -c '^clone' "$LOG") -ge $SUCCESS_AT ]] || exit 128
MOCK
# shellcheck disable=SC2016
printf '#!/bin/bash\necho "sleep $1" >> "$LOG"\n' > "$tmp/sleep"
chmod +x "$tmp/git" "$tmp/sleep"
SUCCESS_AT=3 source/clone-retry example dest
diff -u <(printf '%s\n' 'clone example dest' 'sleep 2' 'clone example dest' 'sleep 4' 'clone example dest') "$LOG"
: > "$LOG"
status=0
SUCCESS_AT=5 source/clone-retry example dest || status=$?
[[ $status == 128 && $(grep -c '^clone' "$LOG") == 4 && $(tail -1 "$LOG") == 'clone example dest' ]]
! grep -q 'git clone ' Dockerfile || exit 1
echo 'Clone retry tests passed'
