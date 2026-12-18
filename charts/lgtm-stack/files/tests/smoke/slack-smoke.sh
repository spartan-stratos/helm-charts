#!/usr/bin/env bash
# Manual only, never wired to CI: runs a local Alertmanager container against the Slack templates.
# Usage: slack-smoke.sh [--context <kube-context> | --config <AlertmanagerConfig-json>] [--live-slack | --self-test]
# Optional env: SLACK_EXPECTED_ORGS=<a JSON file path or inline JSON {namespace: orgId}>, SLACK_SMOKE_NAMESPACE=<tenant namespace> (optional filter; default: every namespace in SLACK_EXPECTED_ORGS, else the first in the config lookup)
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="quay.io/prometheus/alertmanager:v0.34.1"
CONFIG="$HERE/../slack-live-fixture.json"
CONTEXT=""
LIVE=0
[ "${1:-}" = "--self-test" ] && exec python3 -I "$HERE/smoke.py" selftest
while [ "$#" -gt 0 ]; do
  case "$1" in
    --context) CONTEXT="${2:-}"; shift 2 ;;
    --config) CONFIG="${2:-}"; shift 2 ;;
    --live-slack) LIVE=1; shift ;;
    *) echo "usage: $0 [--context <ctx> | --config <json>] [--live-slack]" >&2; exit 2 ;;
  esac
done

umask 077
TMP="$(mktemp -d)"
chmod 700 "$TMP"
NAME="slack-smoke-$$"
CAPTURE_PID=""
cleanup() {
  [ -z "$CAPTURE_PID" ] || kill "$CAPTURE_PID" 2>/dev/null || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir "$TMP/cfg"
if [ "$LIVE" = 1 ]; then
  secret SLACK_TEST_WEBHOOK > "$TMP/cfg/webhook" 2>/dev/null || true
  if [ ! -s "$TMP/cfg/webhook" ]; then
    echo "SLACK_TEST_WEBHOOK is missing or empty; refusing --live-slack" >&2
    exit 2
  fi
  chmod 600 "$TMP/cfg/webhook"
fi

if [ -n "$CONTEXT" ]; then
  # Read-only dump, never printed.
  kubectl --context "$CONTEXT" -n monitoring get alertmanagerconfig slack -o json > "$TMP/config.json"
  CONFIG="$TMP/config.json"
fi
[ -f "$CONFIG" ] || { echo "config not found: $CONFIG" >&2; exit 2; }

free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
if [ -n "$(docker ps -aq --filter "name=^${NAME}\$")" ]; then
  echo "container $NAME already exists" >&2
  exit 2
fi
AM_PORT="$(free_port)"
CAP_PORT="$(free_port)"
MODE=capture
[ "$LIVE" = 1 ] && MODE=live

python3 -I "$HERE/smoke.py" gen "$CONFIG" "$TMP/cfg/alertmanager.yml" "$MODE" "$CAP_PORT"

if [ "$LIVE" = 0 ]; then
  : > "$TMP/captured.jsonl"
  python3 -I "$HERE/capture.py" "$CAP_PORT" "$TMP/captured.jsonl" &
  CAPTURE_PID=$!
fi

docker run -d --name "$NAME" --user "$(id -u):$(id -g)" -p "127.0.0.1:${AM_PORT}:9093" \
  -v "$TMP/cfg:/etc/alertmanager:ro" "$IMAGE" \
  --config.file=/etc/alertmanager/alertmanager.yml --storage.path=/tmp/am >/dev/null

for _ in $(seq 1 30); do
  curl -fs "http://127.0.0.1:${AM_PORT}/-/ready" >/dev/null 2>&1 && break
  sleep 1
done
if ! curl -fs "http://127.0.0.1:${AM_PORT}/-/ready" >/dev/null 2>&1; then
  echo "alertmanager did not become ready; container log tail:" >&2
  docker logs --tail 5 "$NAME" 2>&1 | sed 's#https\?://[^ ]*#<url>#g' >&2 || true
  exit 1
fi

python3 -I "$HERE/smoke.py" run "$CONFIG" "http://127.0.0.1:${AM_PORT}" "$TMP/captured.jsonl" "$MODE"
