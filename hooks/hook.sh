#!/bin/bash
# Claude Runs — Claude Code hook.
# Usage (from ~/.claude/settings.json): hook.sh <EventName>
# Appends one JSON line per event to ~/.claude/menubar/sessions/<session_id>.jsonl.
# The menu bar app tails that folder. Must stay fast and must never fail the session.

export LC_ALL=C
event="${1:-}"
payload=$(cat)
dir="$HOME/.claude/menubar/sessions"
mkdir -p "$dir" 2>/dev/null || exit 0

# session_id from the hook payload (no jq dependency). Escaped quotes inside
# prompts (\"session_id\") cannot match this pattern.
sid=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p' | head -1)
[ -z "$sid" ] && exit 0
[ -z "$event" ] && event=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"hook_event_name"[[:space:]]*:[[:space:]]*"\([A-Za-z]*\)".*/\1/p' | head -1)

esc() { printf '%s' "$1" | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

# The Claude Code process behind this session (lets the app notice a dead session).
pid="${CLAUDE_PID:-}"
if [ -z "$pid" ] && [ "$event" = "UserPromptSubmit" ]; then
  pid=$(/bin/ps -o ppid= -p "$PPID" 2>/dev/null | tr -d ' ')
fi

case "$event" in
  PreToolUse|PostToolUse)
    # Activity ping only: tool inputs/outputs can be huge and private, never store them.
    body="{\"session_id\":\"$sid\",\"hook_event_name\":\"$event\"}"
    ;;
  *)
    body=$(printf '%s' "$payload" | tr '\n\r' '  ')
    ;;
esac

printf '{"ts":%s,"event":"%s","bundle":"%s","host_session":"%s","pid":"%s","payload":%s}\n' \
  "$(/bin/date +%s)" \
  "$(esc "$event")" \
  "$(esc "${__CFBundleIdentifier:-}")" \
  "$(esc "${CLAUDE_CODE_HOST_SESSION_ID:-}")" \
  "$(esc "$pid")" \
  "$body" >> "$dir/$sid.jsonl" 2>/dev/null

exit 0
