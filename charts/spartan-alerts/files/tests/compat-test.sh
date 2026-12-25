#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -gt 1 ]; then
  echo 'Usage: compat-test.sh [base-ref]' >&2
  exit 2
fi
cd "$(git rev-parse --show-toplevel)"
mkdir -p .compat-tmp
tmp=$(mktemp -d .compat-tmp/compat.XXXXXX)
trap 'rm -rf "$tmp"; rmdir .compat-tmp 2>/dev/null || true' EXIT
git archive "${1:-origin/master}" charts/spartan-alerts | tar -x -C "$tmp"
chart=charts/spartan-alerts
base="$tmp/$chart"

project() {
  yq -o=json -I=0 '{"kind": .kind, "name": .metadata.name, "labels": [.spec.groups[]?.rules[]?.labels]}' "$1"
}

# The default-on sources are the one intended rule difference from the base.
new_sources_off=(--set catalogue.sources.podsMissing=false --set catalogue.sources.errorBudget=false --set catalogue.sources.latencyBudget=false)

render_pair() {
  helm template compatibility "$base" --namespace example-dev -f "$1" --set grafanaOrgId=7 "${new_sources_off[@]}" > "$tmp/base.yaml"
  helm template compatibility "$chart" --namespace example-dev -f "$2" --set grafanaOrgId=7 "${new_sources_off[@]}" "${@:3}" > "$tmp/current.yaml"
  # Known intended change vs base: the unreachable service configuration is removed.
  yq 'select(.kind != "AlertmanagerConfig" or ([.spec.route.matchers[] | select(.name == "namespace" and .matchType == "!=")] | length) == 0)' "$tmp/base.yaml" > "$tmp/base-compatible.yaml"
  project "$tmp/base-compatible.yaml" > "$tmp/base.json"
  project "$tmp/current.yaml" > "$tmp/current.json"
}

count=0
# Fixtures that must fail rendering are named *-invalid.yaml so this loop skips them.
for fixture in "$base"/files/tests/*values*.yaml; do
  [ -f "$fixture" ] || continue
  name=$(basename "$fixture")
  render_pair "$fixture" "$fixture"
  diff -u "$tmp/base.json" "$tmp/current.json"
  helm template compatibility "$base" --namespace example-dev -f "$fixture" --set grafanaOrgId=7 -s templates/log-catalogue-rules.yaml > "$tmp/base-log-catalogue.yaml"
  helm template compatibility "$chart" --namespace example-dev -f "$fixture" --set grafanaOrgId=7 -s templates/log-catalogue-rules.yaml > "$tmp/current-log-catalogue.yaml"
  # The chart label changes on every release and is not rule content.
  sed -i.bak '/^    helm\.sh\/chart: /d' "$tmp/base-log-catalogue.yaml" "$tmp/current-log-catalogue.yaml"
  # Known intended change vs base: log rules carry their expanded selector.
  sed -i.bak '/^[[:space:]]*explore_log_selector:/d' "$tmp/base-log-catalogue.yaml" "$tmp/current-log-catalogue.yaml"
  diff -u "$tmp/base-log-catalogue.yaml" "$tmp/current-log-catalogue.yaml"
  helm template compatibility "$base" --namespace example-dev -f "$fixture" --set grafanaOrgId=7 -s templates/alertmanager.yaml > "$tmp/base-alertmanager.yaml"
  helm template compatibility "$chart" --namespace example-dev -f "$fixture" --set grafanaOrgId=7 -s templates/alertmanager.yaml > "$tmp/current-alertmanager.yaml"
  # Known intended change vs base: the pod log filter matches either pod label.
  sed -i.bak 's/| k8s_pod_name=%q" \("[^"]*"\) \.Labels\.pod/| pod=%q or k8s_pod_name=%q" \1 .Labels.pod .Labels.pod/' "$tmp/base-alertmanager.yaml"
  # Known intended change vs base: level annotations add a detected-level matcher.
  sed -i.bak -e '/^[[:space:]]*{{- if \.Annotations\.explore_log_level -}}{{- [$]query = printf "%s | detected_level=~%q" [$]query \.Annotations\.explore_log_level -}}{{- end -}}$/d' -e 's/{{- if \.Annotations\.explore_log_level -}}{{- [$]query = printf "%s | detected_level=~%q" [$]query \.Annotations\.explore_log_level -}}{{- end -}}//g' "$tmp/base-alertmanager.yaml" "$tmp/current-alertmanager.yaml"
  # Known intended change vs base: selector annotations replace the service fallback.
  sed -i.bak -e '/^[[:space:]]*{{- if and \.Annotations\.explore_log_selector (not \.Labels\.pod) -}}{{- [$]query = \.Annotations\.explore_log_selector -}}{{- end -}}$/d' -e 's/{{- if and \.Annotations\.explore_log_selector (not \.Labels\.pod) -}}{{- [$]query = \.Annotations\.explore_log_selector -}}{{- end -}}//g' "$tmp/base-alertmanager.yaml" "$tmp/current-alertmanager.yaml"
  # Known intended change vs base: only the namespace configuration can match OnNamespace routes.
  yq -o=json 'select([.spec.route.matchers[] | select(.name == "namespace" and .matchType == "!=")] | length == 0)' "$tmp/base-alertmanager.yaml" > "$tmp/base-alertmanager-namespace.yaml"
  yq -o=json '.' "$tmp/current-alertmanager.yaml" > "$tmp/current-alertmanager-namespace.yaml"
  diff -u "$tmp/base-alertmanager-namespace.yaml" "$tmp/current-alertmanager-namespace.yaml"
  echo "PASS existing fixture: $name"
  count=$((count + 1))
done
[ "$count" -gt 0 ] || { echo 'No base fixtures inspected' >&2; exit 1; }
render_pair "$chart/files/tests/tenant-envsubst-values.yaml" "$chart/files/tests/tenant-platform-values.yaml"
diff -u "$tmp/base.json" "$tmp/current.json"
echo 'PASS tenant envsubst vs platform'
render_pair "$chart/files/tests/tenant-envsubst-values.yaml" "$chart/files/tests/tenant-platform-values.yaml" --set service.name=service-renamed
if diff -u "$tmp/base.json" "$tmp/current.json" > "$tmp/rename.diff"; then
  echo 'FAIL rename negative control did not detect a difference' >&2
  exit 1
fi
[ -s "$tmp/rename.diff" ] || { echo 'FAIL rename diff is empty' >&2; exit 1; }
echo 'PASS rename negative control detected a difference'
if helm template compatibility "$chart" --namespace example-dev -f "$chart/files/tests/tenant-envsubst-values.yaml" 2> "$tmp/missing-org.stderr"; then
  echo 'FAIL missing grafanaOrgId rendered successfully' >&2
  exit 1
fi
if ! grep -qF 'grafanaOrgId is required for Slack evidence links' "$tmp/missing-org.stderr"; then
  cat "$tmp/missing-org.stderr" >&2
  exit 1
fi
echo 'PASS missing grafanaOrgId is rejected'
