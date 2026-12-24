#!/usr/bin/env bash
# Checks the forged-client rules (fluxgate-limits.conf, 5) on a running site. Sends no key and no
# content, so nothing reaches the model: a request that passes the rules gets 401 from sub2api.
#   bash tools/deploy-check/client-check.sh https://fluxgate.tech [status expected for passing requests, 401] [curl options]
set -uo pipefail
base=${1:?usage: client-check.sh <base url> [401]}; pass=${2:-401}; bad=0; path=/v1/messages; extra=("${@:3}")
ua='claude-cli/2.1.337 (external, sdk-cli)'; id=7f3c1a52-9b0e-4c1d-8e2f-5a6b7c8d9e0f; v='anthropic-version: 2023-06-01'
full=(-H 'X-App: cli' -H "$v" -H 'anthropic-beta: claude-code-20250219' -H 'X-Stainless-Lang: js')
t() { local want=$1 name=$2 got; shift 2
  got=$(curl -s -m 15 -o /dev/null -w '%{http_code}' -X POST ${extra[@]+"${extra[@]}"} "$@" "$base$path")
  if [ "$got" = "$want" ]; then echo "ok   $got $name"; else echo "FAIL $got (want $want) $name"; bad=1; fi; }
t "$pass" 'Claude Code' -A "$ua" "${full[@]}" -H "X-Claude-Code-Session-Id: $id"
t "$pass" 'Claude Code with a request id' -A "$ua" "${full[@]}" -H "X-Claude-Code-Session-Id: $id" -H "x-client-request-id: $id"
t "$pass" 'older Claude Code without a session header' -A 'claude-cli/2.0.14 (external, cli)' "${full[@]}"
t "$pass" 'VS Code entry' -A 'claude-cli/2.1.337 (external, claude-vscode, agent-sdk/0.3.1)' "${full[@]}"
t "$pass" 'other client (left to the group switch)' -A 'curl/8.5' -H "$v"
t 400 'only the client name is forged' -A "$ua" -H "$v"
t 400 'another SDK posing as Claude Code' -A "$ua" -H 'X-App: cli' -H "$v" -H 'anthropic-beta: a' -H 'X-Stainless-Lang: python'
t 400 'no X-App' -A "$ua" -H "$v" -H 'anthropic-beta: a' -H 'X-Stainless-Lang: js'
t 400 'wrong API version' -A "$ua" -H 'X-App: cli' -H 'anthropic-version: 2024-01-01' -H 'anthropic-beta: a' -H 'X-Stainless-Lang: js'
t 400 'malformed client name' -A 'claude-cli' "${full[@]}"
t 400 'session id is not a UUID' -A "$ua" "${full[@]}" -H 'X-Claude-Code-Session-Id: test-1'
t 400 'session id of zeros' -A "$ua" "${full[@]}" -H 'X-Claude-Code-Session-Id: 00000000-0000-0000-0000-000000000000'
t 400 'request id is not a UUID' -A "$ua" "${full[@]}" -H 'x-client-request-id: req_1'
t 400 'session id under another client name' -A 'python-requests/2.32' -H "X-Claude-Code-Session-Id: $id"
path=/v1/messages/count_tokens
t "$pass" 'count_tokens: Claude Code' -A "$ua" "${full[@]}" -H "X-Claude-Code-Session-Id: $id"
t 400 'count_tokens: only the client name is forged' -A "$ua" -H "$v"
t 400 'count_tokens: session id of zeros' -A "$ua" "${full[@]}" -H 'X-Claude-Code-Session-Id: 00000000-0000-0000-0000-000000000000'
[ "$bad" = 0 ] && echo 'client-check OK' || { echo 'client-check FAILED'; exit 1; }
