#!/bin/bash
# Starts Splashdown with a staged demo workspace (isolated from your real one) for screenshots and video.
# Usage: scripts/demo/stage.sh [path/to/Splashdown.app]   → prints the automation socket path
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="${1:-$ROOT/dist/Splashdown.app}"
DEMO=/private/tmp/splashdown-demo
CTL="$APP/Contents/MacOS/splashdownctl"
SOCK="$DEMO/auto.sock"
D="$ROOT/scripts/demo"
# Run from inside Splashdown, these point at the live service; the demo must never reach it.
unset SPLASHDOWN_SOCKET SPLASHDOWN_SESSION_ID
SPLASHDOWN_HOME="$DEMO/state" "$CTL" stop --kill-sessions >/dev/null 2>&1 || true
pkill -f "$APP/Contents/MacOS/Splashdown$" 2>/dev/null || true
sleep 0.5
rm -rf "$DEMO"
mkdir -p "$DEMO/home/work"/{checkout-api,web,payments,infra}
cat > "$DEMO/home/.zshrc" <<'RC'
PROMPT='%F{111}%1~%f %F{245}❯%f '
export PATH="$HOME/bin:$PATH"
alias ll='ls -la'
RC
# Stand-ins so the demo shows the commands a real project would run.
mkdir -p "$DEMO/home/bin"
printf '#!/bin/bash\ncase "$2" in worker) echo "worker: connecting to kafka…"; sleep 4; echo "worker: broker not available" >&2; exit 1;; *) RATE=3 exec "%s/service.sh" web 5173;; esac\n' "$D" > "$DEMO/home/bin/npm"
printf '#!/bin/bash\nRATE=2 exec "%s/service.sh" payments 8081\n' "$D" > "$DEMO/home/bin/uvicorn"
printf '#!/bin/bash\nport="${3%%%%:*}"; (nc -lk 127.0.0.1 "$port" >/dev/null 2>&1 &); echo "Forwarding from 127.0.0.1:$port -> $port"; echo "Forwarding from [::1]:$port -> $port"; sleep 100000\n' > "$DEMO/home/bin/kubectl"
chmod +x "$DEMO/home/bin/"*
for repo in checkout-api web payments infra; do
  ( cd "$DEMO/home/work/$repo" && git init -q -b main && echo "# $repo" > README.md \
    && git -c user.name=demo -c user.email=demo@example.com add . \
    && git -c user.name=demo -c user.email=demo@example.com commit -qm init \
    && git checkout -q -b feature/checkout-v2 )
done
printf '#!/bin/bash\nexec "%s/service.sh" checkout-api 8080\n' "$D" > "$DEMO/home/work/checkout-api/gradlew"
chmod +x "$DEMO/home/work/checkout-api/gradlew"
cat > "$DEMO/home/work/checkout-api/app.ts" <<'TS'
export async function createOrder(cart: Cart) {
  return withRetry(() => payments.intent(cart.total))
}
TS
env -i USER="$USER" LANG=en_US.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$DEMO/home" CFFIXED_USER_HOME="$DEMO/home" SHELL=/bin/zsh \
  SPLASHDOWN_HOME="$DEMO/state" SPLASHDOWN_AUTOMATION="$SOCK" SPLASHDOWN_ALLOW_AUTOMATION=1 "$APP/Contents/MacOS/Splashdown" >/dev/null 2>&1 &
b() { python3 "$ROOT/scripts/bfauto.py" "$SOCK" "$1" >/dev/null; }
for _ in $(seq 1 100); do [ -S "$SOCK" ] && python3 "$ROOT/scripts/bfauto.py" "$SOCK" '{"cmd":"state"}' 2>/dev/null | grep -q '"connected": true' && break; sleep 0.1; done
b '{"cmd":"resize","width":1440,"height":900}'
ctl() { SPLASHDOWN_HOME="$DEMO/state" HOME="$DEMO/home" PATH=/usr/bin:/bin "$CTL" "$@" >/dev/null; }
W="$DEMO/home/work"
# Context 1: feature work
ctl new --agent claude --name "Claude · checkout-api" --cwd "$W/checkout-api" -- "STEP=0.3 '$D/agent.sh' permission 'Add retry with backoff to createOrder'"
ctl new --agent claude --name "Claude · web" --cwd "$W/web" -- "STEP=0.4 '$D/agent.sh' work 'Build the new checkout form'"
ctl new --agent codex --name "Codex · payments" --cwd "$W/payments" -- "STEP=0.3 '$D/agent.sh' question 'Write the refunds migration'"
ctl new --agent gemini --name "Gemini · infra" --cwd "$W/infra" -- "STEP=0.2 '$D/agent.sh' finish 'Tidy the Helm values'"
ctl new --kind service --name "checkout-api" --port 8080 --cwd "$W/checkout-api" -- "./gradlew bootRun"
ctl new --kind service --name "payments" --port 8081 --cwd "$W/payments" -- "uvicorn app:app --port 8081"
ctl new --kind service --name "web" --port 5173 --cwd "$W/web" -- "npm run dev"
ctl new --kind service --name "worker" --cwd "$W/checkout-api" -- "npm run worker"
ctl new --kind port-forward --name "postgres" --port 5432 --cwd "$W/infra" -- "kubectl port-forward svc/postgres 5432:5432"
ctl new --kind port-forward --name "kafka" --port 9092 --cwd "$W/infra" -- "kubectl port-forward svc/kafka 9092:9092"
ctl new --kind shell --name "api shell" --cwd "$W/checkout-api"
ctl new --kind shell --name "scratch" --cwd "$W"
echo "$SOCK"
