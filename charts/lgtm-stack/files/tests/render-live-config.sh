#!/usr/bin/env bash
# Read-only: renders every chart alert through the Slack receiver deployed in a cluster.
# Usage: render-live-config.sh <kube-context> ; optional SLACK_EXPECTED_ORGS=<json file {namespace: orgId}>
set -euo pipefail
if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: $0 <kube-context>" >&2
  exit 2
fi
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DUMP="$(mktemp)"
trap 'rm -f "$DUMP"' EXIT
chmod 600 "$DUMP"
kubectl --context "$1" -n monitoring get alertmanagerconfig slack -o json > "$DUMP"
SLACK_LIVE_CONFIG="$DUMP" go run "$SCRIPT_DIR/slack-links.go" "$SCRIPT_DIR/slack-matrix.go" "$SCRIPT_DIR/../.."
