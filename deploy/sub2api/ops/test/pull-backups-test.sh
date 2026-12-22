#!/usr/bin/env bash
# Negative tests for ops/pull-backups.sh against a stub SFTP server (security S7).
# No network: a fake "sftp" on PATH serves files from a temp folder.
#   bash ops/test/pull-backups-test.sh        exits non-zero if any case fails
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); pull="$here/../pull-backups.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/pull-test.XXXXXX"); T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT   # POSIX path: it goes on PATH
mkdir -p "$T/bin"
cat > "$T/bin/sftp" <<'STUB'
#!/usr/bin/env bash
# stub: reads the batch from stdin; serves $STUB_ROOT; $STUB_FAIL=ls|get|all makes that fail
rc=0
while read -r cmd a b; do
  case "$cmd" in
    ls) [ "${STUB_FAIL:-}" = ls ] || [ "${STUB_FAIL:-}" = all ] && exit 1
        echo "sftp> ls -1 $b"; for f in "$STUB_ROOT$b"/*; do [ -e "$f" ] && echo "$b/$(basename "$f")"; done ;;
    get) [ "${STUB_FAIL:-}" = all ] && exit 1
         case "$a" in */MANIFEST) ;; *) [ "${STUB_FAIL:-}" = get ] && exit 1 ;; esac
         [ -f "$STUB_ROOT$a" ] || exit 1; cp "$STUB_ROOT$a" "$b" || rc=1 ;;
  esac
done
exit $rc
STUB
chmod +x "$T/bin/sftp"
export PATH="$T/bin:$PATH" PULL_SRC=/srv/bk
pass=0; fail=0
srv() { rm -rf "$T/root" "$T/dst"; mkdir -p "$T/root/srv/bk" "$T/dst"; export STUB_ROOT="$T/root"; unset STUB_FAIL; }
put() { # name content -> adds file and its MANIFEST line
  printf '%s' "$2" > "$T/root/srv/bk/$1"
  printf '20261222T000000Z %s size=%s sha256=%s keyid=%s\n' "$1" "${#2}" "$(sha256sum "$T/root/srv/bk/$1" | cut -d' ' -f1)" none >> "$T/root/srv/bk/MANIFEST"
}
check() { # name expected-rc condition...
  local name=$1 want=$2; shift 2
  bash "$pull" stubhost "$T/dst" > "$T/out" 2>&1; local rc=$?
  local ok=1; { [ "$want" = 0 ] && [ $rc = 0 ]; } || { [ "$want" = 1 ] && [ $rc != 0 ]; } || ok=0
  for c in "$@"; do eval "$c" || ok=0; done
  if [ $ok = 1 ]; then pass=$((pass+1)); echo "ok   $name (rc=$rc)"; else fail=$((fail+1)); echo "FAIL $name (rc=$rc)"; sed 's/^/     /' "$T/out"; fi
}
G=sub2api-20261222T000000Z-daily
# 1. good set: all three files fetched and verified
srv; put $G.db.dump.gpg dbdata; put $G.appdata.tgz.gpg appdata; put $G.counts "t1|3"
check "good set" 0 '[ -s "$T/dst/$G.db.dump.gpg" ] && [ -s "$T/dst/$G.counts" ] && [ -s "$T/dst/$G.appdata.tgz.gpg" ]'
# 2. path traversal in a MANIFEST name: rejected, nothing written outside dst
srv; put $G.db.dump.gpg dbdata
printf '20261222T000000Z ../../evil.gpg size=1 sha256=%064d keyid=x\n' 0 >> "$T/root/srv/bk/MANIFEST"
check "traversal name rejected" 1 '[ ! -e "$T/evil.gpg" ] && [ ! -e "$T/../evil.gpg" ]' 'grep -q "rejected MANIFEST name" "$T/out"' '[ -s "$T/dst/$G.db.dump.gpg" ]'
# 3. a name with a slash
srv; printf '20261222T000000Z sub/%s.db.dump.gpg size=1 sha256=%064d keyid=x\n' $G 0 >> "$T/root/srv/bk/MANIFEST"
check "slash name rejected" 1 'grep -q "rejected MANIFEST name" "$T/out"' '[ -z "$(ls -A "$T/dst" | grep -v "pull.log\|MANIFEST")" ]'
# 4. a server file that is not in the MANIFEST is never fetched
srv; put $G.db.dump.gpg dbdata; printf x > "$T/root/srv/bk/sub2api-20261222T010000Z-manual.db.dump.gpg"
check "unlisted file ignored" 0 '[ ! -e "$T/dst/sub2api-20261222T010000Z-manual.db.dump.gpg" ]' 'grep -q "not in MANIFEST were ignored" "$T/out"'
# 5. .counts tampered after the MANIFEST was written: discarded
srv; put $G.counts "t1|3"; printf 't1|4' > "$T/root/srv/bk/$G.counts"
check "counts mismatch rejected" 1 '[ ! -e "$T/dst/$G.counts" ] && [ ! -e "$T/dst/$G.counts.partial" ]' 'grep -q "sha256 mismatch: $G.counts" "$T/out"'
# 6. encrypted file tampered: discarded
srv; put $G.db.dump.gpg dbdata; printf 'other' > "$T/root/srv/bk/$G.db.dump.gpg"
check "gpg mismatch rejected" 1 '[ ! -e "$T/dst/$G.db.dump.gpg" ]'
# 7. listing fails: non-zero
srv; put $G.db.dump.gpg dbdata; export STUB_FAIL=ls
check "listing failure" 1 'grep -q "cannot list" "$T/out"'
# 8. MANIFEST unreadable: non-zero
srv; export STUB_FAIL=all
check "manifest failure" 1 'grep -q "cannot read" "$T/out"'
# 9. get fails: non-zero, no partial left
srv; put $G.db.dump.gpg dbdata; export STUB_FAIL=get
check "get failure" 1 '[ ! -e "$T/dst/$G.db.dump.gpg.partial" ]'
# 10. MANIFEST line without a sha256
srv; printf 'data' > "$T/root/srv/bk/$G.db.dump.gpg"; printf '20261222T000000Z %s size=4 keyid=x\n' $G.db.dump.gpg >> "$T/root/srv/bk/MANIFEST"
check "missing sha256 rejected" 1 '[ ! -e "$T/dst/$G.db.dump.gpg" ]'
echo "pull-backups tests: pass=$pass fail=$fail"
[ $fail = 0 ]
