#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
go run "$SCRIPT_DIR/slack-links.go" "$SCRIPT_DIR/slack-matrix.go" "$SCRIPT_DIR/../.."
