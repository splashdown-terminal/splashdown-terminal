#!/bin/bash
# A stand-in coding agent for demos and UI tests: reports status with OSC 7501 like real agents do.
# Usage: agent.sh [permission|question|work|finish] [task text]
MODE="${1:-permission}"; TASK="${2:-Refactor the retry logic in payments}"
status() { printf '\033]7501;%s\033\\' "$1"; }
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
trap 'status "state=clear"; exit 0' INT TERM
clear
printf '\033[1;38;5;209m✻ Agent\033[0m  demo assistant\n\n\033[2m❯\033[0m %s\n\n' "$TASK"
status "state=working:app=claude-code:msg=$(b64 "$TASK")"
for step in "Reading src/payments/retry.ts" "Searching for callers of withRetry" "Editing src/payments/retry.ts"; do
  printf '\033[38;5;141m●\033[0m %s\n' "$step"; sleep "${STEP:-0.6}"
done
case "$MODE" in
  permission)
    printf '\n\033[1mBash command\033[0m\n\n  npm test -- payments/retry\n  Run the payment retry tests\n\nDo you want to proceed?\n❯ 1. Yes\n  2. Yes, and don'"'"'t ask again for npm test\n  3. No, and tell the agent what to do differently\n\n\033[2mEsc to cancel\033[0m\n'
    status "state=blocked:kind=permission:app=claude-code:msg=$(b64 "npm test -- payments/retry")"
    read -r -n 1 answer
    printf '\n\033[38;5;141m●\033[0m Answer: %s — running tests\n' "$answer"
    status "state=working:app=claude-code:msg=$(b64 "Running npm test")"; sleep "${STEP:-0.6}"
    printf '\033[32m✓\033[0m 14 tests passed\n'
    ;;
  question)
    printf '\nWhich database should the migration target?\n❯ 1. staging\n  2. production\n  3. both\n\n\033[2mEsc to cancel\033[0m\n'
    status "state=blocked:kind=question:app=claude-code:msg=$(b64 "Which database should the migration target?")"
    read -r -n 1 answer
    printf '\n\033[38;5;141m●\033[0m Using option %s\n' "$answer"
    ;;
  work)
    status "state=working:app=claude-code:msg=$(b64 "$TASK")"
    while true; do printf '\033[38;5;141m●\033[0m Still working… (esc to interrupt)\n'; sleep 2; done
    ;;
esac
printf '\n\033[38;5;209m●\033[0m Done. Retry now uses exponential backoff with jitter.\n\n'
status "state=done:app=claude-code:msg=$(b64 "Retry now uses exponential backoff with jitter.")"
while read -r line; do
  status "state=working:app=claude-code:msg=$(b64 "$line")"; printf '\033[38;5;141m●\033[0m Working on: %s\n' "$line"; sleep "${STEP:-0.6}"
  status "state=done:app=claude-code:msg=$(b64 "Finished: $line")"; printf '\033[38;5;209m●\033[0m Finished: %s\n\n' "$line"
done
