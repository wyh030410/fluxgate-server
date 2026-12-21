#!/usr/bin/env bash
# Give the drill S-old the production shape: one admin with a placeholder balance,
# one upstream account, one key (the one N-old's channel uses in production) and
# history usage made by real calls through S-old. Synthetic data only.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd); . "$here/lib-drill.sh"
B=http://127.0.0.1:14212
n=$(docker exec fgcut95-sub2api-pg psql -U sub2api -d sub2api -At -c "select count(*) from usage_logs")
if [ "$n" -ge 20 ]; then echo "S-old already seeded ($n usage rows)"; else
s2_fixture_compliance fgcut95-sub2api-pg fgcut95-sub2api
tok=$(s2_login "$B" admin@canary.test "$(envv "$D/.env" S2_ADMIN_PASSWORD)"); [ -n "$tok" ] || { echo "S-old admin login failed"; exit 1; }
gid=$(s2_upstream "$B" "$tok" sold-pool) || { echo "S-old upstream setup failed"; exit 1; }
s2_post "$B" /api/v1/admin/users/1/balance "$tok" '{"balance":1000,"operation":"set","notes":"drill placeholder"}' >/dev/null
key=$(s2_post "$B" /api/v1/keys "$tok" "{\"name\":\"channel-1-drill\",\"group_id\":$gid}" | jq -r '.data.key // empty')
[ -n "$key" ] || { echo "S-old key creation failed"; exit 1; }
ok=0; for i in $(seq 1 20); do [ "$(msg "$B" "$key" "sold-hist-$i")" = 200 ] && ok=$((ok+1)); done
echo "S-old seeded: group $gid, history calls 200=$ok"
fi
# Production shape: N-old's channel 1 relays to S-old with S-old's key (anthropic type).
key=$(docker exec fgcut95-sub2api-pg psql -U sub2api -d sub2api -At -c "select key from api_keys where name='channel-1-drill' order by id limit 1")
docker exec fgcut95-newapi-pg psql -U root -d new-api -At -v ON_ERROR_STOP=1 -c \
  "update channels set type = 14, base_url = 'http://fgcut95-sub2api:8080', key = '$key' where id = 1" >/dev/null
docker restart fgcut95-new-api >/dev/null; wait_healthy fgcut95-new-api
echo "N-old channel 1 -> S-old"
