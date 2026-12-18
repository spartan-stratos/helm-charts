#!/usr/bin/env bash
# Manual, local only: the values come from the hub repo, which CI does not have.
set -euo pipefail
VALUES="${1:?usage: kps-defaults-matrix.sh <kps-values-file> [chart-version]}"
VERSION="${2:-91.9.0}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$VALUES" ] || { echo "values file not found" >&2; exit 2; }
VALUES="$(cd -- "$(dirname -- "$VALUES")" && pwd)/$(basename -- "$VALUES")"
PULL="$(mktemp -d "${TMPDIR:-/tmp}/kps-pull.XXXXXX")"
RULES="$(mktemp -d "${TMPDIR:-/tmp}/kps-rules.XXXXXX")"
RENDER="$(mktemp "${TMPDIR:-/tmp}/kps-render.XXXXXX")"
trap 'rm -rf "$PULL" "$RULES" "$RENDER"' EXIT
helm repo list 2>/dev/null | grep -q '^prometheus-community' || helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update prometheus-community >/dev/null
helm pull prometheus-community/kube-prometheus-stack --version "$VERSION" --untar --untardir "$PULL"
helm template kps "$PULL/kube-prometheus-stack" --namespace monitoring -f "$VALUES" >"$RENDER"
python3 -I "$SCRIPT_DIR/kps-defaults-split.py" "$RENDER" "$RULES"
rc=0
SLACK_EXTRA_RULES_DIR="$RULES" bash "$SCRIPT_DIR/test-slack-links.sh" || rc=1
SLACK_EXTRA_RULES_DIR="$RULES" bash "$SCRIPT_DIR/test-slack-engine.sh" || rc=1
exit "$rc"
