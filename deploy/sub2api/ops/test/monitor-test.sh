#!/usr/bin/env bash
# Tests for ops/monitor.sh, ops/alert.sh and ops/upstream-state.sql. Run from anywhere:
#   bash deploy/sub2api/ops/test/monitor-test.sh
# A. stub docker, curl, openssl, journalctl and df (no server, no database):
#    every check on and off, texts that stay the same while a fault lasts, state only after a sent
#    alert, the repeat after 6 hours, the off-site state file, the public status file
# B. upstream-state.sql on a real PostgreSQL, as a read-only role (needs docker; SQL_TEST=0 skips)
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); pg=; trap 'rm -rf "$work"; [ -z "$pg" ] || docker rm -f "$pg" >/dev/null 2>&1' EXIT
pass=0; failn=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; failn=$((failn + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; sed 's/^/     /' "$work/out.log"; fi; }
S=$work/stack; mkdir -p "$S/ops" "$work/bin" "$work/backup" "$work/www"
cp "$ops/monitor.sh" "$ops/alert.sh" "$ops/lib.sh" "$ops/upstream-state.sql" "$S/ops/"
cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "inspect "*) case "$*" in *" fg-sub2api") echo "$APP" ;; *) echo running/healthy ;; esac ;;
  *redis-cli*) echo "$REDIS" ;;
  *"psql -U sub2api_backup"*) printf '%s\n' "$*" > "$STUB/psql.args"; cat > "$STUB/psql.sql"
    [ "$UPSTREAM" != fail ] || exit 1; echo "$UPSTREAM" ;;
  *) exit 1 ;;
esac
STUB
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"-K -"*) while [ $# -gt 1 ]; do [ "$1" = --data-binary ] && printf '%s\n' "$2" >> "$STUB/posts"; shift; done
    cat >/dev/null; printf '%s' "${HOOK:-200}" ;;
  *127.0.0.1*) printf '%s' "$LOCAL" ;;
  *) printf '%s' "$PUBLIC" ;;
esac
STUB
cat > "$work/bin/openssl" <<'STUB'
#!/usr/bin/env bash
case "$1 $CERT" in
  "s_client none") exit 1 ;;
  "s_client "*) printf '%s\n' "$*" > "$STUB/s_client.args"; echo "-----BEGIN CERTIFICATE-----" ;;
  "x509 ends") exit 1 ;;
esac
STUB
cat > "$work/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB/journal.args"
[ "$JOURNAL" != fail ] || exit 1
[ -z "$JOURNAL" ] || printf '%s\n' "$JOURNAL"
STUB
cat > "$work/bin/df" <<'STUB'
#!/usr/bin/env bash
printf 'h\nx 1 1 1 %s%% /\n' "$DISK"
STUB
printf '#!/bin/sh\nexit 0\n' > "$work/bin/logger"
chmod +x "$work"/bin/*

env_file() { # extra lines
  printf '%s\n' "PUBLIC_HEALTH_URL=https://site.test/health" "BACKUP_DIR=$work/backup" "NGINX_ACCESS_LOG=$work/access.log" "$@" > "$S/.env"
}
fresh() { # a healthy server with a webhook, no state
  env_file "ALERT_WEBHOOK_URL=https://hook.test/x" "STATUS_FILE=$work/www/status.json" "BACKUP_PULL_GROUP=g"
  rm -f "$S"/.monitor-* "$work/posts" "$work"/www/* "$work"/www/.[!.]* 2>/dev/null
  : > "$work/access.log"; : > "$work/posts"; touch "$work/backup/sub2api-x.db.dump.gpg"
  UPSTREAM='f|f|f|f' CERT=good JOURNAL='' DISK=40 HOOK=200
  APP=running/healthy REDIS=PONG LOCAL=200 PUBLIC=200
}
run() {
  PATH="$work/bin:$PATH" STUB="$work" UPSTREAM="$UPSTREAM" CERT="$CERT" JOURNAL="$JOURNAL" DISK="$DISK" HOOK="$HOOK" \
    APP="$APP" REDIS="$REDIS" LOCAL="$LOCAL" PUBLIC="$PUBLIC" \
    STACK_DIR="$S" bash "$S/ops/monitor.sh" > "$work/out.log" 2>&1; rc=$?
  now=$(sed -n 's/^.* monitor: //p' "$work/out.log")
}
public() { sed -nE 's/^\{"state":"([a-z]+)".*/\1/p' "$work/www/status.json"; }
posts() { grep -c . "$work/posts" || true; }
is() { [ "$now" = "$1" ] && [ "$rc" = 1 ]; }
back() { touch -d "@$(($(date +%s) - $2))" "$1"; } # file, seconds
msg() { for _ in $(seq "$1"); do printf '1.2.3.4 - - [x] "POST /v1/%s HTTP/1.1" %s 5 "-" "ua" rt=1\n' "$2" "$3"; done >> "$work/access.log"; }

fresh; run
check "A1 all well: ok, exit 0, no alert" '[ "$now" = ok ] && [ "$rc" = 0 ] && [ "$(posts)" = 0 ]'
check "A1 the query is read-only, as the backup role, with a time limit" \
  'grep -q "default_transaction_read_only=on" "$work/psql.args" && grep -q "statement_timeout=" "$work/psql.args" && grep -q "psql -U sub2api_backup -d sub2api" "$work/psql.args" && cmp -s "$work/psql.sql" "$ops/upstream-state.sql"'
check "A1 the certificate is asked for by name" 'grep -q -- "-connect site.test:443 -servername site.test" "$work/s_client.args"'
check "A1 status file: exactly state and time, nothing left beside it" \
  'grep -qxE "\{\"state\":\"ok\",\"time\":\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\"\}" "$work/www/status.json" && [ "$(wc -l < "$work/www/status.json")" = 1 ] && [ "$(ls -A "$work/www")" = status.json ] && [ "$(stat -c %a "$work/www/status.json")" = 644 ]'

while IFS='#' read -r set text; do
  fresh; eval "$set"; run
  check "A2 $text" 'is "$text" && grep -qF "\"text\": \"$text\"" "$work/posts" && grep -q "\"state\":\"problem\"" "$work/www/status.json" && ! grep -q upstream "$work/www/status.json"'
done <<'CASES'
APP=exited/unhealthy#fg-sub2api: not healthy
REDIS=#redis: no answer
LOCAL=000#local-health: failed
PUBLIC=502#public-health: failed
UPSTREAM='t|f|f|f'#upstream: a group has no usable account
UPSTREAM='f|t|f|f'#upstream: an account is in status error
UPSTREAM='f|f|t|f'#upstream: every account of a group is limited or paused
UPSTREAM='f|f|f|t'#upstream: the proxy of an account is missing, off or expired
UPSTREAM='t|t|f|f'#upstream: a group has no usable account; upstream: an account is in status error
UPSTREAM=fail#upstream: check failed
UPSTREAM=''#upstream: check failed
CERT=ends#certificate ends within 21 days
CERT=none#certificate: check failed
JOURNAL=fail#off-site copy: check failed
CASES

fresh; DISK=91; back "$work/backup/sub2api-x.db.dump.gpg" 100000; run; a=$now
DISK=93; back "$work/backup/sub2api-x.db.dump.gpg" 110000; run
check "A3 disk and backup age move, the text does not: one alert" '[ "$a" = "$now" ] && [[ "$now" == "disk />=85%"*"newest backup older than 26 h" ]] && [ "$(posts)" = 1 ]'
fresh; APP=restarting/unhealthy REDIS=LOADING LOCAL=000 PUBLIC=502; run; a=$now
check "A3 the moving values are in the output" 'grep -q "container fg-sub2api: restarting/unhealthy" "$work/out.log" && grep -q "redis PING: LOADING" "$work/out.log" && grep -q "local health: HTTP 000" "$work/out.log" && grep -q "public health: HTTP 502" "$work/out.log"'
APP=running/starting REDIS= LOCAL=503 PUBLIC=504; run
check "A3 container state and HTTP codes move, the text does not: one alert" '[ "$a" = "$now" ] && [ "$now" = "fg-sub2api: not healthy; redis: no answer; local-health: failed; public-health: failed" ] && [ "$(posts)" = 1 ]'
fresh; DISK=93; back "$work/backup/sub2api-x.db.dump.gpg" 110000; run
HOOK=500; back "$S/.monitor-state" 21000; run
check "A4 before 6 hours: no repeat" '[ "$(posts)" = 1 ]'
back "$S/.monitor-state" 21500; run; run
check "A4 after 6 hours: repeated, and again while sending fails" '[ "$(posts)" = 3 ]'
HOOK=200; run; run
check "A4 once sent, quiet again" '[ "$(posts)" = 4 ]'
DISK=40; touch "$work/backup/sub2api-x.db.dump.gpg"; HOOK=500; run
check "A5 a recovery that could not be sent stays open" '[ "$now" = ok ] && [ "$(cat "$S/.monitor-state")" != ok ]'
HOOK=200; run; run
check "A5 then it is sent once" '[ "$(cat "$S/.monitor-state")" = ok ] && [ "$(grep -c RECOVERED "$work/posts")" = 2 ]'
n=$(posts); run
check "A5 after the recovery nothing is said again" '[ "$now" = ok ] && [ "$(posts)" = "$n" ] && ! grep -q "disk\|backup" "$work/out.log"'
CERT=ends; run
check "A5 the next fault tells only itself" '[ "$(posts)" = $((n + 1)) ] && tail -1 "$work/posts" | grep -qF "\"text\": \"certificate ends within 21 days\""'

fresh; CERT=ends; run; CERT=good; run
check "A9 a fault of one run stays public, the alert says recovered at once" '[ "$now" = ok ] && [ "$rc" = 0 ] && [ "$(public)" = problem ] && grep -q RECOVERED "$work/posts"'
t=$(date +%s); echo "$((t - 1700))" > "$S/.monitor-last-fault"; run
check "A9 28 minutes after the fault: still problem, not counted from the ok runs" '[ "$(public)" = problem ] && [ "$(cat "$S/.monitor-last-fault")" = "$((t - 1700))" ]'
echo "$((t - 1800))" > "$S/.monitor-last-fault"; run
check "A9 after 30 minutes: ok, state removed" '[ "$(public)" = ok ] && [ ! -e "$S/.monitor-last-fault" ]'
for x in "$((t + 9000))" junk ""; do
  echo "$x" > "$S/.monitor-last-fault"; run
  check "A9 unusable time '$x': ok" '[ "$(public)" = ok ]'
done

fresh; env_file; CERT=ends; run
check "A6 no webhook, no status file: alert fails, state not written" '[ ! -e "$S/.monitor-state" ] && [ ! -e "$work/www/status.json" ]'
env_file "STATUS_FILE=$work/www/status.json"; run
check "A6 no webhook, status file set: state written" '[ -s "$S/.monitor-state" ] && [ -s "$work/www/status.json" ]'

fresh; run; msg 20 messages 503; msg 80 messages 200; run
check "A7 20 of 100 answers 5xx: alert" 'is "messages-5xx>=20-per-run"'
run; check "A7 the same lines are counted once" '[ "$now" = ok ]'
msg 19 messages 502; run; check "A7 19 answers 5xx: ok" '[ "$now" = ok ]'
msg 20 messages 500; msg 81 messages 200; run; check "A7 under 20 percent: ok" '[ "$now" = ok ]'
msg 50 models 500; run; check "A7 other paths do not count" '[ "$now" = ok ]'
echo "MESSAGES_5XX_ALERT=5" >> "$S/.env"; echo "MESSAGES_5XX_SHARE=50" >> "$S/.env"
msg 5 messages 500; msg 5 messages 200; run; check "A7 own threshold and share" 'is "messages-5xx>=5-per-run"'
msg 100 messages 429; run; check "A7 the 429 count still works" 'is "nginx-429>=100-per-run"'

t=$(date +%s)
login() { printf '%s.123456 host sshd%s[77]: Accepted publickey for %s from 192.0.2.1 port 5 ssh2: ED25519 x' "$1" "${3:-}" "$2"; }
fresh; run
check "A8 empty journal on the first run: ok, 72 h read" '[ "$now" = ok ] && s=$(sed "s|.*--since @\([0-9]*\) .*|\1|" "$work/journal.args") && [ $((s - t + 259200)) -ge 0 ] && [ $((s - t + 259200)) -lt 60 ]'
echo "$((t - 260000)) $((t - 300))" > "$S/.monitor-offsite"; run
check "A8 no login for 72 h: alert, journal read from the last run on" 'is "no off-site copy fetched for 72 h" && grep -q -- "--since @$((t - 300)) " "$work/journal.args"'
JOURNAL=$(login "$t" root; echo; printf '%s.1 host sshd[7]: Invalid user Accepted publickey for fluxgate-pull from 192.0.2.1' "$t"); run
check "A8 other logins do not count" 'is "no off-site copy fetched for 72 h"'
JOURNAL=$(login "$((t - 60))" fluxgate-pull -session); run
check "A8 a pull login ends it" '[ "$now" = ok ] && [ "$(cut -d" " -f1 "$S/.monitor-offsite")" = "$((t - 60))" ]'
before=$(cat "$S/.monitor-offsite"); JOURNAL=fail; run
check "A8 unreadable journal: the state stays" '[ "$(cat "$S/.monitor-offsite")" = "$before" ]'
fresh; JOURNAL=$(login "$((t - 200000))" fluxgate-pull); run
check "A8 the first run takes over an old login" '[ "$now" = ok ] && [ "$(cut -d" " -f1 "$S/.monitor-offsite")" = "$((t - 200000))" ]'
env_file; JOURNAL=fail; run
check "A8 no pull group: skipped, state removed" '[ "$now" = ok ] && [ ! -e "$S/.monitor-offsite" ]'

if [ "${SQL_TEST:-1}" = 1 ] && command -v docker >/dev/null 2>&1; then
  pg=$(docker run -d -e POSTGRES_PASSWORD=x -e POSTGRES_DB=sub2api "${PG_IMAGE:-postgres:17-alpine}")
  for _ in $(seq 1 60); do docker exec "$pg" pg_isready -h 127.0.0.1 -U postgres -d sub2api >/dev/null 2>&1 && break; sleep 1; done
  q() { docker exec -i "$pg" psql -U postgres -d sub2api -q -At -v ON_ERROR_STOP=1 "$@"; }
  q > "$work/out.log" 2>&1 <<'SQL'
create role sub2api_backup login in role pg_read_all_data;
create table proxies (id bigint, status text, expires_at timestamptz, deleted_at timestamptz);
create table groups (id bigint, status text, deleted_at timestamptz);
create table account_groups (account_id bigint, group_id bigint);
create table accounts (id bigint, status text, schedulable boolean, rate_limit_reset_at timestamptz, overload_until timestamptz,
  temp_unschedulable_until timestamptz, expires_at timestamptz, auto_pause_on_expired boolean, proxy_id bigint, deleted_at timestamptz);
SQL
  sql() { # name, expected row, change to the healthy data (accounts 1 and 2 in group 1, 3 deleted, group 2 empty)
    { echo "truncate proxies, groups, account_groups, accounts;
        insert into proxies values (1, 'active', null, null);
        insert into groups values (1, 'active', null), (2, 'active', null), (3, 'inactive', null);
        insert into account_groups values (1, 1), (2, 1), (3, 1);
        insert into accounts select i, 'active', true, null, null, now() - interval '1 hour', null, true, 1, null from generate_series(1, 2) i;
        insert into accounts values (3, 'error', false, null, null, null, null, true, null, now());"
      echo "$3"; } | q > "$work/out.log" 2>&1
    got=$(docker exec -i -e PGOPTIONS='-c default_transaction_read_only=on' "$pg" psql -U sub2api_backup -d sub2api -At -v ON_ERROR_STOP=1 < "$ops/upstream-state.sql" 2>&1)
    [ "$got" = "$2" ] && ok "B $1" || no "B $1: got '$got' want '$2' $(cat "$work/out.log")"
  }
  sql "healthy; a deleted account, an empty group and an old pause do not count" 'f|f|f|f' ""
  sql "one of two accounts limited" 'f|f|f|f' "update accounts set rate_limit_reset_at = now() + interval '1 hour' where id = 1;"
  sql "both limited, one by rate, one by overload" 'f|f|t|f' "update accounts set rate_limit_reset_at = now() + interval '1 hour' where id = 1; update accounts set overload_until = now() + interval '1 hour' where id = 2;"
  sql "both paused for a minute" 'f|f|f|f' "update accounts set overload_until = now() + interval '1 minute', rate_limit_reset_at = now() + interval '4 minutes';"
  sql "a short and a long pause of the same accounts" 'f|f|t|f' "update accounts set overload_until = now() + interval '1 minute', rate_limit_reset_at = now() + interval '1 hour';"
  sql "one off, the other paused" 'f|f|t|f' "update accounts set schedulable = false where id = 1; update accounts set temp_unschedulable_until = now() + interval '1 hour' where id = 2;"
  sql "all switched off" 't|f|f|f' "update accounts set schedulable = false;"
  sql "all switched off, in a group that is off" 'f|f|f|f' "update accounts set schedulable = false; update groups set status = 'inactive';"
  sql "one in error" 'f|t|f|f' "update accounts set status = 'error' where id = 1;"
  sql "both in error" 't|t|f|f' "update accounts set status = 'error';"
  sql "expired, with and without the automatic pause" 't|f|f|f' "update accounts set expires_at = now() - interval '1 hour'; update account_groups set group_id = 2 where account_id = 2; update accounts set auto_pause_on_expired = false where id = 2;"
  sql "no proxy" 'f|f|f|t' "update accounts set proxy_id = null where id = 1;"
  sql "proxy deleted" 'f|f|f|t' "update proxies set deleted_at = now();"
  sql "proxy off" 'f|f|f|t' "update proxies set status = 'inactive';"
  sql "proxy expired" 'f|f|f|t' "update proxies set expires_at = now() - interval '1 minute';"
  sql "proxy ends later" 'f|f|f|f' "update proxies set expires_at = now() + interval '1 day';"
  sql "an account that is off may be without a proxy" 'f|f|f|f' "update accounts set status = 'inactive', proxy_id = null where id = 1;"
else echo "skip B (no docker)"; fi

echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
