#!/usr/bin/env bash
# First run downloads the Alertmanager module (go.sum is committed); later runs work offline.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DUMP="$(mktemp "${TMPDIR:-/tmp}/slack-fixtures.XXXXXX")"
trap 'rm -f "$DUMP"' EXIT
SLACK_DUMP_FIXTURES="$DUMP" go run "$SCRIPT_DIR/slack-links.go" "$SCRIPT_DIR/slack-matrix.go" "$SCRIPT_DIR/../.."
cd "$SCRIPT_DIR/amtmpl"
go run . "$DUMP"
