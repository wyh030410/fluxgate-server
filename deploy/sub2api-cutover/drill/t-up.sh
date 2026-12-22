#!/usr/bin/env bash
# Reset and start T from ../target/docker-compose.yml (the production file), then give
# it its own upstream (mock) as a stand-in for re-authorization. Synthetic data only.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd); . "$here/lib-drill.sh"
TC="$here/../target/docker-compose.yml"
docker compose --env-file "$D/t.env" -f "$TC" -f "$here/t-override.yml" down -v --remove-orphans >/dev/null 2>&1 || true
docker compose --env-file "$D/t.env" -f "$TC" -f "$here/t-override.yml" up -d --quiet-pull >/dev/null
wait_healthy sub2api-t || { docker logs --tail 30 sub2api-t; exit 1; }
docker network connect --alias mock-upstream fluxgate-sub2api-t-net fgcut95-mock-upstream 2>/dev/null || true
s2_fixture_compliance sub2api-t-postgres sub2api-t
tok=$(s2_login http://127.0.0.1:18090 "$(envv "$D/t.env" T_ADMIN_EMAIL)" "$(envv "$D/t.env" T_ADMIN_PASSWORD)")
[ -n "$tok" ] || { echo "T admin login failed"; exit 1; }
# N3: groups are matched by name (REVERSE-SOURCE-CONTRACT.md §2). N-old's customers use
# group "default", so the drill's upstream group on T takes that name; T's built-in
# empty group of the same name is renamed out of the way.
docker exec -i sub2api-t-postgres psql -q -U sub2api -d sub2api -c "update groups set name = 'builtin-default' where name = 'default'" >/dev/null
gid=$(s2_upstream http://127.0.0.1:18090 "$tok" default) || { echo "T upstream setup failed"; exit 1; }
echo "$gid" > "$D/t-group-id"
echo "T up: group $gid, $(docker port sub2api-t | tr '\n' ' ')"
