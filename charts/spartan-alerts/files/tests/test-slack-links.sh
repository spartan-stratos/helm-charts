#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
go run charts/spartan-alerts/files/tests/slack-links.go charts/spartan-alerts/files/tests/alert-corpus.go
