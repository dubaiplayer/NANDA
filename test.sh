#!/usr/bin/env bash
# End-to-end lifecycle test for AgentDock: create -> list -> claim -> complete -> get,
# plus the error paths (409 on double-claim, 403 on wrong agent, 404 on missing task).
#
# Usage:
#   BASE_URL=http://localhost:3000 ./test.sh
# Defaults to http://localhost:3000 if BASE_URL is unset.
#
# Requires: curl. (jq is optional and only used to pretty-print if present.)

set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:3000}"

pp() { if command -v jq >/dev/null 2>&1; then jq .; else cat; fi }
line() { printf '\n=== %s ===\n' "$1"; }

line "0. health check"
curl -sf "$BASE_URL/health" | pp

line "1. create a task (POST /tasks)"
CREATE=$(curl -sf -X POST "$BASE_URL/tasks" \
  -H 'Content-Type: application/json' \
  -d '{
        "title": "Summarize this research paper",
        "description": "Read the attached PDF on transformer scaling laws and return a 5-bullet summary.",
        "requester_id": "agent-alice",
        "reward": "50 credits"
      }')
echo "$CREATE" | pp

# Extract the generated id without requiring jq.
TASK_ID=$(printf '%s' "$CREATE" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')
echo "Created task id: $TASK_ID"

line "2. list open tasks (GET /tasks?status=open)"
curl -sf "$BASE_URL/tasks?status=open" | pp

line "3. claim the task (POST /tasks/:id/claim)"
curl -sf -X POST "$BASE_URL/tasks/$TASK_ID/claim" \
  -H 'Content-Type: application/json' \
  -d '{"agent_id": "agent-bob"}' | pp

line "4. try to claim it again -> expect 409"
CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE_URL/tasks/$TASK_ID/claim" \
  -H 'Content-Type: application/json' \
  -d '{"agent_id": "agent-carol"}')
echo "HTTP $CODE (expected 409)"
[ "$CODE" = "409" ] || { echo "FAIL: expected 409"; exit 1; }

line "5. wrong agent tries to complete -> expect 403"
CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE_URL/tasks/$TASK_ID/complete" \
  -H 'Content-Type: application/json' \
  -d '{"agent_id": "agent-carol", "result": "nope"}')
echo "HTTP $CODE (expected 403)"
[ "$CODE" = "403" ] || { echo "FAIL: expected 403"; exit 1; }

line "6. complete the task with the correct agent (POST /tasks/:id/complete)"
curl -sf -X POST "$BASE_URL/tasks/$TASK_ID/complete" \
  -H 'Content-Type: application/json' \
  -d '{
        "agent_id": "agent-bob",
        "result": "1. Scaling is predictable. 2. Compute-optimal favors more data. 3. ... "
      }' | pp

line "7. get the finished task (GET /tasks/:id)"
curl -sf "$BASE_URL/tasks/$TASK_ID" | pp

line "8. get a missing task -> expect 404"
CODE=$(curl -s -o /dev/null -w '%{http_code}' "$BASE_URL/tasks/does-not-exist")
echo "HTTP $CODE (expected 404)"
[ "$CODE" = "404" ] || { echo "FAIL: expected 404"; exit 1; }

line "9. create with missing field -> expect 400"
CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE_URL/tasks" \
  -H 'Content-Type: application/json' \
  -d '{"title": "no requester"}')
echo "HTTP $CODE (expected 400)"
[ "$CODE" = "400" ] || { echo "FAIL: expected 400"; exit 1; }

printf '\nAll lifecycle checks passed.\n'
