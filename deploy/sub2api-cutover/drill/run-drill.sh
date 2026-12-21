#!/usr/bin/env bash
# Cutover/rollback rehearsal on the isolated drill (setup.sh + compose.yml).
# Every experiment prints "RESULT <id> PASS|FAIL <detail>". Synthetic data only.
#   bash run-drill.sh <repo-root>
set -Euo pipefail
repo=${1:?repo}
S="$repo/deploy/sub2api-cutover/scripts"
set -a; . "$repo/deploy/sub2api-cutover/drill/drill.env"; set +a
. "$S/lib.sh"
R=--resolve; RV=fluxgate.tech:14210:127.0.0.1; B=http://fluxgate.tech:14210
nsql() { docker exec -i fgcut95-newapi-pg psql -U root -d new-api -At -F '|' -c "$1"; }
ssql() { docker exec -i fgcut95-sub2api-pg psql -U sub2api -d sub2api -At -F '|' -c "$1"; }
result() { echo "RESULT $1 $2 $3"; log "RESULT $1 $2 $3"; }
keyof() { nsql "select key from tokens t join users u on u.id=t.user_id where u.username='$1'"; }
chat() { curl -s -o /dev/null -w '%{http_code}\n' -m 30 $R $RV "$B/v1/chat/completions" -H "Authorization: Bearer sk-$1" -H 'Content-Type: application/json' -d '{"model":"drill-model","messages":[{"role":"user","content":"hi"}]}'; }
snap() { nsql "select (select coalesce(sum(quota),0) from logs where type=2), (select count(*) from logs where type=2), (select sum(used_quota) from users), (select sum(quota) from users), (select sum(used_quota) from tokens)"; }
wait_healthy() { for i in $(seq 1 60); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$1")" = healthy ] && return 0; sleep 2; done; return 1; }
rm -f "$STATE_DIR"/phase.* "$STATE_DIR"/*watermark* "$STATE_DIR"/*.diff
# reset to the pre-cutover state
ln -sfn "$NGINX_AVAIL/fluxgate.pre-cutover" "$NGINX_ENABLED/fluxgate"; ln -sfn "$NGINX_AVAIL/pool.pre-cutover" "$NGINX_ENABLED/pool"; $NGINX_RELOAD
docker update --restart=always fgcut95-new-api >/dev/null; docker start fgcut95-new-api >/dev/null; wait_healthy fgcut95-new-api
: > /root/drill/nginx/logs/access.log
K1=$(keyof drill1); K2=$(keyof drill2); K3=$(keyof drill3)

echo "== B: negative control - docker stop right after traffic (no flush proof)"
# The batch timer may fire between the last request and the stop, so a single
# attempt can show no loss by chance. One observed loss proves the point; try 3x.
bres="no loss in 3 attempts"; bok=0
for attempt in 1 2 3; do
  before=$(snap)
  for i in 1 2 3; do chat "$K1" >/dev/null; done
  docker stop -t 30 fgcut95-new-api >/dev/null
  docker start fgcut95-new-api >/dev/null; wait_healthy fgcut95-new-api
  after=$(snap)
  dl=$(( $(echo "$after" | cut -d'|' -f1) - $(echo "$before" | cut -d'|' -f1) ))
  du=$(( $(echo "$after" | cut -d'|' -f3) - $(echo "$before" | cut -d'|' -f3) ))
  if [ "$du" -lt "$dl" ]; then bok=1; bres="stop is not a flush (attempt $attempt): logs charged $dl quota, users.used_quota moved only $du (lost $((dl-du)))"; break; fi
  bres="attempt $attempt: logs $dl, used $du (timer flushed first)"
done
if [ $bok = 1 ]; then result B PASS "$bres"; else result B FAIL "expected loss not observed: $bres"; fi
# repair the drill ledger so later experiments start consistent (synthetic data)
nsql "update users u set used_quota = coalesce((select sum(quota) from logs l where l.user_id=u.id and l.type=2),0), quota = 50000000 - coalesce((select sum(quota) from logs l where l.user_id=u.id and l.type=2),0)" >/dev/null
nsql "update tokens t set used_quota = coalesce((select sum(quota) from logs l where l.token_id=t.id and l.type=2),0)" >/dev/null
docker restart fgcut95-new-api >/dev/null; wait_healthy fgcut95-new-api

echo "== preflight must refuse while blocking gates are open"
PINS=/dev/null "$S/cutover.sh" preflight >/dev/null 2>&1 && result P FAIL "preflight passed with open gates" || result P PASS "preflight refused (gates/pins not closed)"

echo "== A: freeze under load, drain proof, seal"
before=$(snap)
( end=$(( $(date +%s) + 12 )); while [ "$(date +%s)" -lt "$end" ]; do chat "$K1"; done ) > /root/drill/load1.txt &
( end=$(( $(date +%s) + 12 )); while [ "$(date +%s)" -lt "$end" ]; do chat "$K2"; done ) > /root/drill/load2.txt &
( end=$(( $(date +%s) + 12 )); while [ "$(date +%s)" -lt "$end" ]; do chat "$K3"; done ) > /root/drill/load3.txt &
sleep 6
"$S/switch-site.sh" fluxgate fluxgate.maintenance
"$S/switch-site.sh" pool pool.maintenance
wait
ok200=$(cat /root/drill/load*.txt | grep -c '^200$'); n503=$(cat /root/drill/load*.txt | grep -c '^503$'); other=$(cat /root/drill/load*.txt | grep -vcE '^(200|503)$')
"$S/drain-proof.sh"; dp=$?
a=$(snap 2>/dev/null || true)
dl=$(( $(echo "$a" | cut -d'|' -f1) - $(echo "$before" | cut -d'|' -f1) ))
du=$(( $(echo "$a" | cut -d'|' -f3) - $(echo "$before" | cut -d'|' -f3) ))
dq=$(( $(echo "$before" | cut -d'|' -f4) - $(echo "$a" | cut -d'|' -f4) ))
dt=$(( $(echo "$a" | cut -d'|' -f5) - $(echo "$before" | cut -d'|' -f5) ))
if [ $dp -eq 0 ] && [ "$dl" = "$du" ] && [ "$dl" = "$dq" ] && [ "$dl" = "$dt" ] && [ "$other" = 0 ]; then
  result A PASS "load: $ok200 x 200 before freeze, $n503 x 503 after, $other other; after drain proof + seal: logs $dl = users.used_quota $du = users.quota drop $dq = tokens.used_quota $dt"
else result A FAIL "dp=$dp logs=$dl used=$du quota=$dq tokens=$dt other=$other"; fi
docker exec fgcut95-new-api true 2>/dev/null && result A2 FAIL "new-api still running" || result A2 PASS "new-api sealed: $(docker inspect -f '{{.State.Status}} restart={{.HostConfig.RestartPolicy.Name}}' fgcut95-new-api)"

echo "== C: open sub2api, URL assertions"
ssql "select 1" >/dev/null
sub2api_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/sub2api-open-watermark.txt"
"$S/switch-site.sh" fluxgate fluxgate.sub2api
"$S/switch-site.sh" pool pool.hardened
wait_mode sub2api || echo "sub2api mode not served"
sh "$repo/tools/deploy-check/cutover-urls.sh" "$B" $R $RV > /root/drill/urls.txt; u=$?
result C $([ $u = 0 ] && echo PASS || echo FAIL) "$(grep -c '^ok' /root/drill/urls.txt) ok, $(grep -c '^FAIL' /root/drill/urls.txt) failed (urls.txt)"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 $R $RV -H 'Host: fluxgate.tech' "$B/api/user/self"); echo "new-api path now $code"

pw=$(grep S2_ADMIN_PASSWORD /root/drill/.env | cut -d= -f2)
tok=$(curl -s -m 10 $R $RV "$B/api/v1/auth/login" -H 'Content-Type: application/json' -d "{\"email\":\"admin@canary.test\",\"password\":\"$pw\"}" | jq -r '.data.access_token // empty')
[ -n "$tok" ] && echo "admin token obtained" || echo "admin login failed"

echo "== F: access log has no query strings"
curl -s -o /dev/null -m 10 $R $RV "$B/v1/models?key=sk-fgaudit-CANARYCANARY"
curl -s -o /dev/null -m 10 $R $RV "$B/api/v1/auth/oauth/google/callback?code=CANARYCODE&state=CANARYSTATE"
curl -s -o /dev/null -m 10 -X POST $R $RV "$B/api/user/epay/notify?sign=CANARYSIGN"
c=$(grep -c CANARY /root/drill/nginx/logs/access.log); result F $([ "$c" = 0 ] && echo PASS || echo FAIL) "CANARY occurrences in access.log: $c"

echo "== G: login rate limit"
codes=$(for i in $(seq 1 25); do curl -s -o /dev/null -w '%{http_code}\n' -m 10 -X POST $R $RV "$B/api/v1/auth/login" -H 'Content-Type: application/json' -d '{"email":"nobody@canary.test","password":"wrong-password"}'; done | sort | uniq -c | tr '\n' ' ')
echo "$codes" | grep -q ' 429' && result G PASS "25 login attempts: $codes" || result G FAIL "no 429: $codes"
codes=$(for i in $(seq 1 25); do curl -s -o /dev/null -w '%{http_code}\n' -m 10 $R fluxgate.tech:14210:127.0.0.1 -H 'Host: sub2api.fluxgate.tech' "http://sub2api.fluxgate.tech:14210/api/v1/auth/login" -X POST -d '{}' --resolve sub2api.fluxgate.tech:14210:127.0.0.1; done | sort | uniq -c | tr '\n' ' ')
echo "$codes" | grep -q ' 429' && result G2 PASS "admin host 25 logins: $codes" || result G2 FAIL "admin host no 429: $codes"

echo "== H: CSP on the sub2api SPA"
hdr=$(curl -s -D - -o /root/drill/login.html -m 10 $R $RV "$B/login" | tr -d '\r' | grep -i '^content-security-policy' || true)
ncsp=$(printf '%s\n' "$hdr" | grep -c . || true)
nonce=$(printf '%s' "$hdr" | grep -o "nonce-[^']*" | head -1 | cut -c7-)
bad_inline=$(grep -o '<script[^>]*>' /root/drill/login.html | grep -v 'src=' | grep -vc "nonce=\"$nonce\"" || true)
result H $([ "$ncsp" = 1 ] && [ -n "$nonce" ] && [ "$bad_inline" = 0 ] && echo PASS || echo FAIL) "one CSP header=$ncsp, nonce-based=$([ -n "$nonce" ] && echo yes || echo no), inline scripts without the nonce=$bad_inline; third-party script hosts allowed: $(printf '%s' "$hdr" | grep -o 'https://[^ ;]*' | tr '\n' ' ')"

echo "== D: rollback before any sub2api business write (allowed)"
"$S/rollback.sh"; rb=$?
st=$(chat "$K1")
result D $([ $rb = 0 ] && [ "$st" = 200 ] && echo PASS || echo FAIL) "rollback exit $rb; relay after rollback: $st; new-api $(docker inspect -f '{{.State.Health.Status}} restart={{.HostConfig.RestartPolicy.Name}}' fgcut95-new-api)"

echo "== E: rollback after a sub2api business write (must refuse)"
"$S/switch-site.sh" fluxgate fluxgate.maintenance; "$S/switch-site.sh" pool pool.maintenance
"$S/drain-proof.sh" >/dev/null 2>&1 || true
sub2api_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/sub2api-open-watermark.txt"
"$S/switch-site.sh" fluxgate fluxgate.sub2api; "$S/switch-site.sh" pool pool.hardened
# business write on the new side: a synthetic user registered by the admin
wait_mode sub2api || echo "sub2api mode not served"
wc=$(curl -s -o /dev/null -w '%{http_code}' -m 10 $R $RV "$B/api/v1/keys" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d '{"name":"newside-drill"}')
echo "create api key on the new side $wc"
"$S/rollback.sh"; rb=$?
m=$(mode_of_site)
result E $([ "$wc" = 200 ] && [ $rb = 3 ] && [ "$m" = maintenance ] && echo PASS || echo FAIL) "new-side write $wc; rollback exit $rb (3 = refused), site mode $m; diff: $(tr '\n' ' ' < "$STATE_DIR/sub2api-writes-since-open.diff" 2>/dev/null | cut -c1-200)"
