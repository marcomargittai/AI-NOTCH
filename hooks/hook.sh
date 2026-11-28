#!/bin/bash
# AI NOTCH — hook for Claude Code, Codex and Cursor.
# Usage: hook.sh <EventName> [claude|codex|cursor]
#   Claude Code (~/.claude/settings.json) and Codex (~/.codex/hooks.json) use the same event
#   names; Cursor (~/.cursor/hooks.json) uses its own, which are translated below.
# Appends one JSON line per event to ~/.claude/menubar/sessions/<session_id>.jsonl.
# The app tails that folder. Must stay fast and must never fail the session.

export LC_ALL=C
event="${1:-}"
tool="${2:-}"
payload=$(cat)
dir="$HOME/.claude/menubar/sessions"
mkdir -p "$dir" 2>/dev/null || exit 0

# Cursor's hooks expect a JSON answer on stdout: always let things continue.
reply() {
  if [ "$tool" = "cursor" ]; then
    case "$1" in
      beforeSubmitPrompt) printf '{"continue":true}\n' ;;
      *) printf '{}\n' ;;
    esac
  fi
}

# which tool, if the caller didn't say (Claude Code's own entries don't): Cursor can also run
# Claude-style hooks and then sends cursor_version. (The app's bundle can't tell: Claude Code
# often runs inside Cursor's or VS Code's terminal.)
if [ -z "$tool" ]; then
  case "$payload" in
    *'"cursor_version"'*) tool="cursor" ;;
    *) tool="claude" ;;
  esac
fi

# Cursor's event names -> the shared ones
raw="$event"
if [ "$tool" = "cursor" ]; then
  case "$event" in
    beforeSubmitPrompt) event="UserPromptSubmit" ;;
    preToolUse|beforeShellExecution|beforeMCPExecution|beforeReadFile) event="PreToolUse" ;;
    postToolUse|postToolUseFailure|afterShellExecution|afterMCPExecution|afterFileEdit|afterAgentResponse) event="PostToolUse" ;;
    stop) event="Stop" ;;
    sessionEnd) event="SessionEnd" ;;
    UserPromptSubmit|PreToolUse|PostToolUse|Stop|StopFailure|SessionEnd|Notification|PermissionRequest) ;;
    *) reply "$raw"; exit 0 ;;
  esac
fi

# session_id from the hook payload (no jq dependency). Escaped quotes inside
# prompts (\"session_id\") cannot match this pattern. Cursor also sends conversation_id.
sid=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p' | head -1)
[ -z "$sid" ] && sid=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"conversation_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p' | head -1)
[ -z "$sid" ] && { reply "$raw"; exit 0; }
[ -z "$event" ] && event=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"hook_event_name"[[:space:]]*:[[:space:]]*"\([A-Za-z]*\)".*/\1/p' | head -1)

esc() { printf '%s' "$1" | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

# Cursor has no "cwd", only the open workspace folders: use the first one.
cwd_hint=""
if [ "$tool" = "cursor" ]; then
  cwd_hint=$(printf '%s' "$payload" | /usr/bin/sed -n 's/.*"workspace_roots"[[:space:]]*:[[:space:]]*\[[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
fi

# The process behind this session (lets the app notice a dead session).
pid="${CLAUDE_PID:-}"
if [ -z "$pid" ] && [ "$event" = "UserPromptSubmit" ] && [ "$tool" != "cursor" ]; then
  pid=$(/bin/ps -o ppid= -p "$PPID" 2>/dev/null | tr -d ' ')
fi

case "$event" in
  PreToolUse|PostToolUse|PermissionRequest)
    # Activity ping only: tool inputs/outputs can be huge and private, never store them.
    body="{\"session_id\":\"$sid\",\"hook_event_name\":\"$event\"}"
    ;;
  *)
    body=$(printf '%s' "$payload" | tr '\n\r' '  ')
    ;;
esac

printf '{"ts":%s,"event":"%s","tool":"%s","bundle":"%s","host_session":"%s","pid":"%s","cwd_hint":"%s","payload":%s}\n' \
  "$(/bin/date +%s)" \
  "$(esc "$event")" \
  "$(esc "$tool")" \
  "$(esc "${__CFBundleIdentifier:-}")" \
  "$(esc "${CLAUDE_CODE_HOST_SESSION_ID:-}")" \
  "$(esc "$pid")" \
  "$(esc "$cwd_hint")" \
  "$body" >> "$dir/$sid.jsonl" 2>/dev/null

reply "$raw"
exit 0
