# Drill helpers (synthetic data only). Sourced by the drill scripts.
D=/root/drill
envv() { grep -E "^$2=" "$1" | head -1 | cut -d= -f2-; }
s2_login() { # base-url email password -> access token
  curl -s -m 15 "$1/api/v1/auth/login" -H 'Content-Type: application/json' -d "{\"email\":\"$2\",\"password\":\"$3\"}" | jq -r '.data.access_token // empty'
}
s2_post() { curl -s -m 20 "$1$2" -H "Authorization: Bearer $3" -H 'Content-Type: application/json' -d "$4"; }
wait_healthy() { for i in $(seq 1 90); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ] && return 0; sleep 2; done; return 1; }
# One upstream account (apikey type -> mock) in a fresh anthropic group. Stands in for
# T's own re-authorized upstream (security: re-authorize on T, do not copy S-old's tokens).
s2_upstream() { # base token label -> prints group id
  local gid aid
  gid=$(s2_post "$1" /api/v1/admin/groups "$2" "{\"name\":\"$3\",\"platform\":\"anthropic\",\"rate_multiplier\":1}" | jq -r '.data.id // empty')
  aid=$(s2_post "$1" /api/v1/admin/accounts "$2" "{\"name\":\"$3-mock\",\"platform\":\"anthropic\",\"type\":\"apikey\",\"credentials\":{\"api_key\":\"sk-ant-CANARY-mock\",\"base_url\":\"https://mock-upstream\"},\"concurrency\":50,\"priority\":1,\"group_ids\":[$gid]}" | jq -r '.data.id // empty')
  [ -n "$gid" ] && [ -n "$aid" ] && echo "$gid"
}
msg() { # base key [client-request-id] -> http code (+ headers file /tmp/msg.h)
  curl -s -o /dev/null -D /tmp/msg.h -w '%{http_code}' -m 30 "$1/v1/messages" -H "x-api-key: $2" -H "Authorization: Bearer $2" \
    -H 'anthropic-version: 2023-06-01' -H 'Content-Type: application/json' ${3:+-H "X-Client-Request-ID: $3"} \
    -d '{"model":"claude-sonnet-4-5","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}'
}
# DRILL FIXTURE ONLY. sub2api's admin API requires the operator's compliance
# acknowledgement. Production S-old already carries the owner's acknowledgement;
# the throwaway drill instances get the same settings row so the admin API works.
# Production T needs the OWNER's own acknowledgement (README §9) - never this fixture.
s2_fixture_compliance() { # pg-container app-container
  local aid; aid=$(docker exec "$1" psql -U sub2api -d sub2api -At -c "select id from users where role='admin' order by id limit 1")
  docker exec "$1" psql -U sub2api -d sub2api -At -c "insert into settings(key, value, updated_at)
    values ('admin_compliance_acknowledgement:$aid', '{\"version\":\"v2026.06.10\",\"document_zh\":\"docs/legal/admin-compliance.zh.md\",\"document_en\":\"docs/legal/admin-compliance.en.md\",\"admin_user_id\":$aid,\"accepted_at\":\"2026-12-21T00:00:00Z\"}', now())
    on conflict (key) do nothing" >/dev/null
  docker restart "$2" >/dev/null; wait_healthy "$2"
}
