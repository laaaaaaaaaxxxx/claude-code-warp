#!/bin/bash
# Hook script for Claude Code Stop event
# Sends a structured Warp notification when Claude completes a task

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/should-use-structured.sh"

# Legacy fallback for old Warp versions
if ! should_use_structured; then
    [ "$TERM_PROGRAM" = "WarpTerminal" ] && exec "$SCRIPT_DIR/legacy/on-stop.sh"
    exit 0
fi

source "$SCRIPT_DIR/build-payload.sh"
source "$SCRIPT_DIR/listening-tasks.sh"

# Read hook input from stdin
INPUT=$(cat)

# Skip if a stop hook is already active (prevents double-notification)
STOP_HOOK_ACTIVE=$(echo "$INPUT" | jq -r '.stop_hook_active // false' 2>/dev/null)
if [ "$STOP_HOOK_ACTIVE" = "true" ]; then
    exit 0
fi

# Extract the last user prompt and assistant response from the transcript.
# Small delay to allow Claude Code to flush the current turn to the transcript file.
# The Stop hook fires before the transcript is fully written.
TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)
sleep 0.3
QUERY=""
RESPONSE=""
if [ -n "$TRANSCRIPT_PATH" ] && [ -f "$TRANSCRIPT_PATH" ]; then
    # Get the last human prompt from the transcript.
    # "user" type messages include both human prompts and tool-result messages.
    # Human prompts have content that is either a plain string or an array
    # containing {type:"text"} blocks. Tool-result messages have content arrays
    # containing only {type:"tool_result"} blocks. We filter to messages that
    # have at least one "text" block (or are a plain string).
    QUERY=$(jq -rs '
        [
            .[] | select(.type == "user") |
            if .message.content | type == "string" then .
            elif [.message.content[] | select(.type == "text")] | length > 0 then .
            else empty
            end
        ] | last |
        if .message.content | type == "array"
        then [.message.content[] | select(.type == "text") | .text] | join(" ")
        else .message.content // empty
        end
    ' "$TRANSCRIPT_PATH" 2>/dev/null)

    # Get the last assistant response
    RESPONSE=$(jq -rs '
        [.[] | select(.type == "assistant" and .message.content)] | last |
        [.message.content[] | select(.type == "text") | .text] | join(" ")
    ' "$TRANSCRIPT_PATH" 2>/dev/null)

    # Truncate for notification display
    if [ -n "$QUERY" ] && [ ${#QUERY} -gt 200 ]; then
        QUERY="${QUERY:0:197}..."
    fi
    if [ -n "$RESPONSE" ] && [ ${#RESPONSE} -gt 200 ]; then
        RESPONSE="${RESPONSE:0:197}..."
    fi
fi

# Claude Code wakes the agent again when a background task finishes or a session cron fires,
# and runs a prompt queued during the turn right after Stop without another UserPromptSubmit,
# so a Stop with any of them pending is a pause rather than the end of the session. Background
# shells (Bash run_in_background, Monitor) are not counted: the agent is idle while they run.
# Default to 0 so --argjson always receives a number and the notification is never dropped.
BACKGROUND_TASK_COUNT=$(echo "$INPUT" | jq -r '[.background_tasks // [] | .[] | select(.type != "shell" and .type != "monitor")] | length' 2>/dev/null)
# A task without a command has no shell behind it, such as the monitor for a published artifact.
BACKGROUND_SHELLS=$(echo "$INPUT" | jq -c '[.background_tasks // [] | .[] | select((.type == "shell" or .type == "monitor") and .command) | {id, description, command}]')
if [ "$BACKGROUND_SHELLS" != "[]" ]; then
    # A shell that listens on a port is most likely a service meant to stay up.
    BACKGROUND_SHELLS=$(echo "$BACKGROUND_SHELLS" | jq -c --arg listening "$(listening_task_ids)" \
        '($listening | split("\n")) as $ids | map({description, command, is_service: (.id | IN($ids[]))})')
fi
# Services never finish, so only the other shells are worth waiting on. With none of those, null
# leaves the notification text to Warp.
COMPLETION_MESSAGE=$(echo "$BACKGROUND_SHELLS" | jq -c '
    map(select(.is_service | not) | [.description, .command] | map(select(. != null and . != "")) | first // "" | split("\n")[0] // "")
    | if length == 0 then null
      elif length == 1 then "Waiting on: \(.[0])"
      else "Waiting on: \(.[0]) +\(length - 1)" end')
SESSION_CRON_COUNT=$(echo "$INPUT" | jq -r '.session_crons // [] | length' 2>/dev/null)
QUEUED_PROMPT_COUNT=$(jq -n '[inputs | select(.type == "queue-operation") | .operation] | (map(select(. == "enqueue")) | length) - (map(select(. == "dequeue" or . == "remove")) | length)' "$TRANSCRIPT_PATH")

BODY=$(build_payload "$INPUT" "stop" \
    --arg query "$QUERY" \
    --arg response "$RESPONSE" \
    --arg transcript_path "$TRANSCRIPT_PATH" \
    --argjson background_task_count "$(( ${BACKGROUND_TASK_COUNT:-0} + QUEUED_PROMPT_COUNT ))" \
    --argjson session_cron_count "${SESSION_CRON_COUNT:-0}" \
    --argjson background_shells "$BACKGROUND_SHELLS" \
    --argjson completion_message "$COMPLETION_MESSAGE")

"$SCRIPT_DIR/warp-notify.sh" "warp://cli-agent" "$BODY"
