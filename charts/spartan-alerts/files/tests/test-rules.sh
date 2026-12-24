#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD
bash test-slack-links.sh
root=$(git rev-parse --show-toplevel)
mkdir -p "$root/.compat-tmp"
tmp=$(mktemp -d "$root/.compat-tmp/rules.XXXXXX")
trap 'rm -rf "$tmp"; rmdir "$root/.compat-tmp" 2>/dev/null || true' EXIT
helm template t ../.. -f catalogue-values.yaml -s templates/catalogue-rules.yaml | yq '.spec' > "$tmp/catalogue-rules.yaml"
helm template t ../.. -f catalogue-workloads-values.yaml -s templates/catalogue-rules.yaml | yq '.spec' > "$tmp/catalogue-workloads-rules.yaml"
yq '.tests |= map(select(.name | test("^Workloads ") | not))' catalogue-rules.test.yaml > "$tmp/catalogue-rules.test.yaml"
yq '.rule_files = ["catalogue-workloads-rules.yaml"] | .tests |= map(select(.name | test("^Workloads ")))' catalogue-rules.test.yaml > "$tmp/catalogue-workloads-rules.test.yaml"
helm template t ../.. -f rds-derived-values.yaml -s templates/catalogue-rules.yaml | yq '.spec' > "$tmp/rds-derived-rules.yaml"
cp rds-derived-rules.test.yaml "$tmp/rds-derived-rules.test.yaml"
helm template t ../.. -f slo-values.yaml -s templates/catalogue-rules.yaml | yq '.spec' > "$tmp/slo-rules.yaml"
cp slo-rules.test.yaml "$tmp/slo-rules.test.yaml"
(cd "$tmp" && go run "$here/explore-fixtures.go" catalogue-rules.yaml catalogue-rules.test.yaml catalogue-workloads-rules.yaml catalogue-workloads-rules.test.yaml rds-derived-rules.yaml rds-derived-rules.test.yaml slo-rules.yaml slo-rules.test.yaml)
cd "$tmp"
"${PROMTOOL:-promtool}" check rules catalogue-rules.yaml
"${PROMTOOL:-promtool}" check rules catalogue-workloads-rules.yaml
"${PROMTOOL:-promtool}" test rules catalogue-rules.test.yaml
"${PROMTOOL:-promtool}" test rules catalogue-workloads-rules.test.yaml
"${PROMTOOL:-promtool}" check rules rds-derived-rules.yaml
"${PROMTOOL:-promtool}" test rules rds-derived-rules.test.yaml
"${PROMTOOL:-promtool}" check rules slo-rules.yaml
"${PROMTOOL:-promtool}" test rules slo-rules.test.yaml
[[ -n "${SKIP_MUTATION_CHECK:-}" ]] || bash "$here/mutation-check.sh"
