#!/bin/bash
# Prints believable service logs for demos. Usage: service.sh <name> [port]
NAME="${1:-api}"; PORT="${2:-}"
c() { printf '\033[%sm%s\033[0m' "$1" "$2"; }
if [ -n "$PORT" ]; then
  (nc -lk 127.0.0.1 "$PORT" >/dev/null 2>&1 &)
  echo "$(c '32' '✓') $NAME listening on http://localhost:$PORT"
fi
PATHS=(/health /api/orders /api/payments/intent /api/users/me /api/cart /metrics /api/checkout)
i=0
while true; do
  i=$((i+1)); p=${PATHS[$((RANDOM % ${#PATHS[@]}))]}; ms=$((RANDOM % 180 + 4))
  ts=$(date +%H:%M:%S)
  if [ $((i % 17)) -eq 0 ]; then
    echo "$(c '2' "$ts") $(c '33' 'WARN ') $NAME slow query on orders (${ms}0 ms)"
  else
    echo "$(c '2' "$ts") $(c '36' 'INFO ') $NAME $(c '32' '200') GET $p ${ms}ms"
  fi
  sleep "${RATE:-1.3}"
done
