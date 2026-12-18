#!/bin/bash
# Tests for the Warp Claude Code plugin hook scripts.
#
# Validates that each hook script produces correctly structured JSON payloads
# by piping mock Claude Code hook input into the scripts and checking the output.
#
# Usage: ./tests/test-hooks.sh
#
# Since the hook scripts write OSC sequences to /dev/tty (not stdout),
# we test build-payload.sh directly — it's the shared JSON construction logic
# that all hook scripts use.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"
source "$SCRIPT_DIR/build-payload.sh"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$PLUGIN_DIR/../.." && pwd)"

PASSED=0
FAILED=0

# --- Test helpers ---

assert_eq() {
    local test_name="$1"
    local expected="$2"
    local actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  ✓ $test_name"
        PASSED=$((PASSED + 1))
    else
        echo "  ✗ $test_name"
        echo "    expected: $expected"
        echo "    actual:   $actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_json_field() {
    local test_name="$1"
    local json="$2"
    local field="$3"
    local expected="$4"
    local actual
    actual=$(echo "$json" | jq -r "$field" 2>/dev/null)
    assert_eq "$test_name" "$expected" "$actual"
}

# --- Tests ---

echo "=== plugin configuration ==="

PLUGIN_VERSION=$(jq -r '.version' "$PLUGIN_DIR/.claude-plugin/plugin.json")
MARKETPLACE_VERSION=$(jq -r '.plugins[] | select(.name == "warp") | .version' \
    "$REPO_DIR/.claude-plugin/marketplace.json")
NOTIFICATION_MATCHER=$(jq -r '.hooks.Notification[0].matcher' "$PLUGIN_DIR/hooks/hooks.json")

assert_eq "plugin version bumped" "2.4.0" "$PLUGIN_VERSION"
assert_eq "marketplace version matches plugin" "$PLUGIN_VERSION" "$MARKETPLACE_VERSION"
assert_eq "notification matcher includes input-required events" \
    "idle_prompt|agent_needs_input" \
    "$NOTIFICATION_MATCHER"

echo ""
echo "=== build-payload.sh ==="

echo ""
echo "--- Common fields ---"
PAYLOAD=$(build_payload '{"session_id":"sess-123","cwd":"/Users/alice/my-project"}' "stop")
assert_json_field "v is 1" "$PAYLOAD" ".v" "1"
assert_json_field "agent is claude" "$PAYLOAD" ".agent" "claude"
assert_json_field "event is stop" "$PAYLOAD" ".event" "stop"
assert_json_field "session_id extracted" "$PAYLOAD" ".session_id" "sess-123"
assert_json_field "cwd extracted" "$PAYLOAD" ".cwd" "/Users/alice/my-project"
assert_json_field "project is basename of cwd" "$PAYLOAD" ".project" "my-project"

echo ""
echo "--- Common fields with missing data ---"
PAYLOAD=$(build_payload '{}' "stop")
assert_json_field "empty session_id" "$PAYLOAD" ".session_id" ""
assert_json_field "empty cwd" "$PAYLOAD" ".cwd" ""
assert_json_field "empty project" "$PAYLOAD" ".project" ""

echo ""
echo "--- Extra args are merged ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj"}' "stop" \
    --arg query "hello" \
    --arg response "world")
assert_json_field "query merged" "$PAYLOAD" ".query" "hello"
assert_json_field "response merged" "$PAYLOAD" ".response" "world"
assert_json_field "common fields still present" "$PAYLOAD" ".session_id" "s1"

echo ""
echo "--- Stop event ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj"}' "stop" \
    --arg query "write a haiku" \
    --arg response "Memory is safe, the borrow checker stands guard" \
    --arg transcript_path "/tmp/transcript.jsonl")
assert_json_field "event is stop" "$PAYLOAD" ".event" "stop"
assert_json_field "query present" "$PAYLOAD" ".query" "write a haiku"
assert_json_field "response present" "$PAYLOAD" ".response" "Memory is safe, the borrow checker stands guard"
assert_json_field "transcript_path present" "$PAYLOAD" ".transcript_path" "/tmp/transcript.jsonl"

echo ""
echo "--- Stop event pending background work ---"
STOP_INPUT='{"session_id":"s1","cwd":"/tmp/proj","background_tasks":[{"id":"t1","type":"shell","status":"running","description":"Start dev server","command":"npm run dev"},{"id":"t2","type":"subagent","status":"running","description":"Review diff"},{"id":"t3","type":"monitor","status":"running","description":"Watch build log","command":"tail -f build.log"}],"session_crons":[{"id":"c1","schedule":"* * * * *"}]}'
PAYLOAD=$(build_payload "$STOP_INPUT" "stop" \
    --argjson background_task_count "$(echo "$STOP_INPUT" | jq -r '[.background_tasks // [] | .[] | select(.type != "shell" and .type != "monitor")] | length')" \
    --argjson session_cron_count "$(echo "$STOP_INPUT" | jq -r '.session_crons // [] | length')")
assert_json_field "background_task_count is numeric" "$PAYLOAD" ".background_task_count | type" "number"
assert_json_field "background_task_count excludes shell and monitor" "$PAYLOAD" ".background_task_count" "1"
assert_json_field "session_cron_count merged" "$PAYLOAD" ".session_cron_count" "1"
assert_eq "missing arrays count as 0" "0" "$(echo '{"session_id":"s1"}' | jq -r '[.background_tasks // [] | .[] | select(.type != "shell" and .type != "monitor")] | length')"

echo ""
echo "--- Permission request event ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj"}' "permission_request" \
    --arg summary "Wants to run Bash: rm -rf /tmp" \
    --arg tool_name "Bash" \
    --argjson tool_input '{"command":"rm -rf /tmp"}')
assert_json_field "event is permission_request" "$PAYLOAD" ".event" "permission_request"
assert_json_field "summary present" "$PAYLOAD" ".summary" "Wants to run Bash: rm -rf /tmp"
assert_json_field "tool_name present" "$PAYLOAD" ".tool_name" "Bash"
assert_json_field "tool_input.command present" "$PAYLOAD" ".tool_input.command" "rm -rf /tmp"

echo ""
echo "--- Idle prompt event ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj","notification_type":"idle_prompt"}' "idle_prompt" \
    --arg summary "Claude is waiting for your input")
assert_json_field "event is idle_prompt" "$PAYLOAD" ".event" "idle_prompt"
assert_json_field "summary present" "$PAYLOAD" ".summary" "Claude is waiting for your input"
echo ""
echo "--- Agent needs input event ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj","notification_type":"agent_needs_input"}' "agent_needs_input" \
    --arg summary "Agent requires user input")
assert_json_field "event is agent_needs_input" "$PAYLOAD" ".event" "agent_needs_input"
assert_json_field "generic summary present" "$PAYLOAD" ".summary" "Agent requires user input"

echo ""
echo "--- JSON special characters in values ---"
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp/proj"}' "stop" \
    --arg query 'what does "hello world" mean?' \
    --arg response 'It means greeting. Use: printf("hello")')
assert_json_field "quotes in query preserved" "$PAYLOAD" ".query" 'what does "hello world" mean?'
assert_json_field "parens in response preserved" "$PAYLOAD" ".response" 'It means greeting. Use: printf("hello")'

echo ""
echo "--- Protocol version negotiation ---"

# Default: no env var set → falls back to plugin max (1)
unset WARP_CLI_AGENT_PROTOCOL_VERSION
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp"}' "stop")
assert_json_field "defaults to v1 when env var absent" "$PAYLOAD" ".v" "1"

# Warp declares v1 → use 1
export WARP_CLI_AGENT_PROTOCOL_VERSION=1
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp"}' "stop")
assert_json_field "v1 when warp declares 1" "$PAYLOAD" ".v" "1"

# Warp declares a higher version than the plugin knows → capped to plugin current
export WARP_CLI_AGENT_PROTOCOL_VERSION=99
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp"}' "stop")
assert_json_field "capped to plugin current when warp is ahead" "$PAYLOAD" ".v" "1"

# Warp declares a lower version than the plugin knows → use warp's version
# (not testable with PLUGIN_MAX=1 since there's no v0, but we verify the min logic
# by temporarily overriding the variable)
PLUGIN_CURRENT_PROTOCOL_VERSION=5
export WARP_CLI_AGENT_PROTOCOL_VERSION=3
PAYLOAD=$(build_payload '{"session_id":"s1","cwd":"/tmp"}' "stop")
assert_json_field "uses warp version when plugin is ahead" "$PAYLOAD" ".v" "3"
PLUGIN_CURRENT_PROTOCOL_VERSION=1

# Clean up
unset WARP_CLI_AGENT_PROTOCOL_VERSION

echo ""
echo "=== should-use-structured.sh ==="

source "$SCRIPT_DIR/../scripts/should-use-structured.sh"

echo ""
echo "--- No protocol version → legacy ---"
unset WARP_CLI_AGENT_PROTOCOL_VERSION
unset WARP_CLIENT_VERSION
should_use_structured
assert_eq "no protocol version returns false" "1" "$?"

echo ""
echo "--- Protocol set, no client version → legacy ---"
export WARP_CLI_AGENT_PROTOCOL_VERSION=1
unset WARP_CLIENT_VERSION
should_use_structured
assert_eq "missing WARP_CLIENT_VERSION returns false" "1" "$?"

echo ""
echo "--- Protocol set, dev version → always structured (dev was never broken) ---"
export WARP_CLI_AGENT_PROTOCOL_VERSION=1
export WARP_CLIENT_VERSION="v0.2026.03.30.08.43.dev_00"
should_use_structured
assert_eq "dev version returns true" "0" "$?"

echo ""
echo "--- Protocol set, broken stable version → legacy ---"
export WARP_CLIENT_VERSION="v0.2026.03.25.08.24.stable_05"
should_use_structured
assert_eq "exact broken stable version returns false" "1" "$?"

echo ""
echo "--- Protocol set, newer stable version → structured ---"
export WARP_CLIENT_VERSION="v0.2026.04.01.08.00.stable_00"
should_use_structured
assert_eq "newer stable version returns true" "0" "$?"

echo ""
echo "--- Protocol set, broken preview version → legacy ---"
export WARP_CLIENT_VERSION="v0.2026.03.25.08.24.preview_05"
should_use_structured
assert_eq "exact broken preview version returns false" "1" "$?"

echo ""
echo "--- Protocol set, newer preview version → structured ---"
export WARP_CLIENT_VERSION="v0.2026.04.01.08.00.preview_00"
should_use_structured
assert_eq "newer preview version returns true" "0" "$?"

# Clean up
unset WARP_CLI_AGENT_PROTOCOL_VERSION
unset WARP_CLIENT_VERSION

echo ""
echo "=== emit-terminal-sequence.sh ==="

source "$SCRIPT_DIR/../scripts/emit-terminal-sequence.sh"

echo ""
echo "--- Version comparison ---"
_version_at_least "2.1.141" "2.1.141"
assert_eq "equal versions" "0" "$?"
_version_at_least "2.1.142" "2.1.141"
assert_eq "newer patch" "0" "$?"
_version_at_least "2.2.0" "2.1.141"
assert_eq "newer minor" "0" "$?"
_version_at_least "3.0.0" "2.1.141"
assert_eq "newer major" "0" "$?"
_version_at_least "2.1.140" "2.1.141"
assert_eq "older patch" "1" "$?"
_version_at_least "2.0.999" "2.1.141"
assert_eq "older minor" "1" "$?"
_version_at_least "1.9.999" "2.1.141"
assert_eq "older major" "1" "$?"

echo ""
echo "--- Version parsing ---"
assert_eq "bare version" "2.1.141" "$(_parse_cc_version '2.1.141')"
assert_eq "prefixed with name" "2.1.141" "$(_parse_cc_version 'claude 2.1.141')"
assert_eq "prefixed with v" "2.1.141" "$(_parse_cc_version 'Claude Code v2.1.141')"
assert_eq "empty string" "" "$(_parse_cc_version '')"
assert_eq "no version" "" "$(_parse_cc_version 'no version here')"

echo ""
echo "--- _supports_terminal_sequence ---"

unset CLAUDE_CODE_VERSION
_supports_terminal_sequence
assert_eq "unset version → false" "1" "$?"

export CLAUDE_CODE_VERSION="2.1.141"
_supports_terminal_sequence
assert_eq "exact min version → true" "0" "$?"

export CLAUDE_CODE_VERSION="claude 2.1.150"
_supports_terminal_sequence
assert_eq "newer with prefix → true" "0" "$?"

export CLAUDE_CODE_VERSION="2.1.100"
_supports_terminal_sequence
assert_eq "older version → false" "1" "$?"

export CLAUDE_CODE_VERSION="garbage"
_supports_terminal_sequence
assert_eq "unparseable version → false" "1" "$?"

unset CLAUDE_CODE_VERSION

echo ""
echo "--- emit_terminal_sequence output ---"

# With known new version → outputs terminalSequence JSON
export CLAUDE_CODE_VERSION="2.1.141"
OUTPUT=$(emit_terminal_sequence "test-seq")
assert_json_field "new CC outputs terminalSequence" "$OUTPUT" ".terminalSequence" "test-seq"
unset CLAUDE_CODE_VERSION

# --- Routing tests ---
# These test the hook scripts as subprocesses to verify routing behavior.
# We override /dev/tty writes since they'd fail in CI.

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"

echo ""
echo "=== Routing ==="

echo ""
echo "--- SessionStart routing ---"

# Legacy Warp (TERM_PROGRAM=WarpTerminal, no protocol version)
OUTPUT=$(TERM_PROGRAM=WarpTerminal bash "$HOOK_DIR/on-session-start.sh" < /dev/null 2>/dev/null)
SYS_MSG=$(echo "$OUTPUT" | jq -r '.systemMessage // empty' 2>/dev/null)
assert_eq "legacy Warp shows active message" \
    "🔔 Warp plugin active. You'll receive native Warp notifications when tasks complete or input is needed." \
    "$SYS_MSG"

echo ""
echo "--- Modern-only hooks exit silently without protocol version ---"

for HOOK in on-permission-request.sh on-prompt-submit.sh on-post-tool-use.sh; do
    echo '{}' | bash "$HOOK_DIR/$HOOK" 2>/dev/null
    assert_eq "$HOOK exits 0 without protocol version" "0" "$?"
done

echo ""
echo "--- Stop hook end to end ---"

STOP_DIR=$(mktemp -d)
mkdir "$STOP_DIR/tasks"
: > "$STOP_DIR/transcript.jsonl"

# Prints the terminal sequence on-stop.sh hands Claude Code for the given background tasks and
# session crons.
stop_sequence() {
    jq -nc --arg transcript "$STOP_DIR/transcript.jsonl" --argjson tasks "$1" --argjson crons "${2:-[]}" \
        '{session_id: "s1", cwd: "/tmp/proj", transcript_path: $transcript, background_tasks: $tasks, session_crons: $crons}' |
        WARP_CLI_AGENT_PROTOCOL_VERSION=1 WARP_CLIENT_VERSION=local CLAUDE_CODE_VERSION=2.1.141 \
            bash "$HOOK_DIR/on-stop.sh" | jq -r '.terminalSequence'
}

# Prints the JSON body Warp receives when Claude Code stops with the given background tasks and
# session crons.
stop_body() {
    stop_sequence "$@" |
        cut -d ';' -f 4-16 | tr -d '\007'    # Warp keeps 16 fields and the body starts at the 4th
}

# The server runs under a shell with its own output redirected, like `npm run dev > dev.log`.
bash -c 'python3 -c "
import socket, time
s = socket.socket(); s.bind((\"127.0.0.1\", 0)); s.listen()
open(\"$0/ready\", \"w\"); time.sleep(60)" > "$0/server.log" 2>&1; true' "$STOP_DIR" > "$STOP_DIR/tasks/server1.output" 2>&1 &
SERVER_PID=$!
until [ -e "$STOP_DIR/ready" ]; do sleep 0.1; done

SERVER='{"id":"server1","type":"shell","description":"Start dev server","command":"npm run dev"}'
TESTS='{"id":"tests1","type":"shell","description":"","command":"pytest -q\necho done"}'
WATCH='{"id":"watch1","type":"monitor","description":"Watch build log","command":"tail -f build.log"}'
# Claude Code arms this one itself after publishing an artifact; no shell is behind it.
ARTIFACT='{"id":"artifact1","type":"monitor","description":"live updates for artifact","command":null}'
LONG=$(jq -nc --arg c "$(printf 'step %s; ' $(seq 20))find . -exec rm {} \\;" '{id:"long1",type:"shell",description:"Long command",command:$c}')

BODY=$(stop_body "[$SERVER,$TESTS,$WATCH]")
assert_json_field "shells and monitors are listed" "$BODY" ".background_shells | length" "3"
assert_json_field "shell that listens on a port is a service" "$BODY" ".background_shells[0].is_service" "true"
assert_json_field "shell without a port is not a service" "$BODY" ".background_shells[1].is_service" "false"
assert_json_field "task id stays out of the message" "$BODY" ".background_shells[0] | has(\"id\")" "false"
assert_json_field "multi-line command sends only its first line" "$BODY" ".background_shells[1].command" "pytest -q"
BODY=$(stop_body "[]")
assert_json_field "no shells report an empty list" "$BODY" ".background_shells | tojson" "[]"
BODY=$(stop_body "[$ARTIFACT,$WATCH]")
assert_json_field "task without a command is not a shell" "$BODY" ".background_shells | map(.description) | tojson" '["Watch build log"]'
assert_json_field "task without a command does not keep the session in progress" "$BODY" ".background_task_count" "0"
BODY=$(stop_body "[$LONG]")
assert_json_field "command with many semicolons arrives cut to 120 characters" "$BODY" ".background_shells[0].command" "$(echo "$LONG" | jq -r '.command[:117] + "..."')"
# Claude Code drops a terminal sequence over 4096 bytes and the hook never learns of it.
HEAVY=$(for i in 1 2 3 4 5; do
    jq -nc --arg i "$i" --arg c "$(printf 'until [ -e /tmp/flag-%s ]; do sleep 300; done; ' $(seq 25))" \
        '{id: ("heavy" + $i), type: "shell", description: "Wait for flag", command: $c}'
done | jq -sc .)
SEQUENCE_BYTES=$(stop_sequence "$HEAVY" | tr -d '\n' | wc -c | tr -d ' ')
assert_eq "five long-running shells fit in 4096 bytes ($SEQUENCE_BYTES)" "true" "$([ "$SEQUENCE_BYTES" -le 4096 ] && echo true || echo false)"
CRON='{"id":"cron1","schedule":"43 9 19 12 *","recurring":false,"prompt":"Recheck tomorrow"}'
BODY=$(stop_body "[]" "[$CRON]")
assert_json_field "pending cron does not keep the session in progress" "$BODY" "has(\"session_cron_count\")" "false"

# Writes the transcript's queue operations, one "<operation> <content>" argument each.
queue_ops() {
    for OP in "$@"; do
        jq -nc --arg op "${OP%% *}" --arg c "${OP#* }" \
            '{type: "queue-operation", operation: $op} + (if $c == "" then {} else {content: $c} end)'
    done > "$STOP_DIR/transcript.jsonl"
}
NOTE_A=$'<task-notification>\n<task-id>a1</task-id>\n</task-notification>'
NOTE_B=$'<task-notification>\n<task-id>b1</task-id>\n</task-notification>'
NOTE_AB=$'<task-notification>\n<task-id>a1</task-id>\n<task-id>b1</task-id>\n</task-notification>'

queue_ops "enqueue $NOTE_A" "enqueue $NOTE_B" "enqueue $NOTE_AB" "dequeue "
BODY=$(stop_body "[]")
assert_json_field "merged task notifications leave nothing queued" "$BODY" ".background_task_count" "0"
: > "$STOP_DIR/transcript.jsonl"

pkill -P "$SERVER_PID"
wait "$SERVER_PID" 2>/dev/null
rm -rf "$STOP_DIR"

# --- Summary ---

echo ""
echo "=== Results: $PASSED passed, $FAILED failed ==="

if [ "$FAILED" -gt 0 ]; then
    exit 1
fi
