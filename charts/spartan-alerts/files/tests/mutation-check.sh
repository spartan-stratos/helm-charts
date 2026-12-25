#!/usr/bin/env bash
# shellcheck disable=SC2016 # mutation snippets are literal template text.
# Negative controls: each mutation reintroduces a link defect and test-rules.sh must reject it.
set -euo pipefail
export SKIP_MUTATION_CHECK=1
root=$(git rev-parse --show-toplevel)
src="$root/charts/spartan-alerts"
mkdir -p "$root/.compat-tmp"
work=$(mktemp -d "$root/.compat-tmp/mutation.XXXXXX")
trap 'rm -rf "$work"; rmdir "$root/.compat-tmp" 2>/dev/null || true' EXIT

fresh() {
  rm -rf "$work/charts"
  mkdir -p "$work/charts/lgtm-stack/files/tests"
  cp -R "$src" "$work/charts/spartan-alerts"
  cp "$root"/charts/lgtm-stack/files/tests/*.test.yaml "$work/charts/lgtm-stack/files/tests/"
}
replace() {
  local file=$1 old=$2 new=$3 content
  content=$(<"$file")
  [[ "$content" == *"$old"* ]] || { echo "mutation target not found in $file: $old" >&2; exit 1; }
  printf '%s\n' "${content/"$old"/"$new"}" > "$file"
}
run() {
  bash "$work/charts/spartan-alerts/files/tests/test-rules.sh" > "$work/out.txt" 2>&1 && rc=0 || rc=$?
}
expect_fail() {
  local name=$1 needle=$2
  run
  [[ $rc -ne 0 ]] || { echo "MUTATION SURVIVED: $name"; tail -5 "$work/out.txt"; exit 1; }
  grep -qF -- "$needle" "$work/out.txt" || { echo "MUTATION FAILED FOR THE WRONG REASON: $name (wanted: $needle)"; tail -8 "$work/out.txt"; exit 1; }
  echo "mutation rejected: $name (exit $rc)"
  grep -F -m1 -- "$needle" "$work/out.txt" | cut -c1-240
}

fresh
run
[[ $rc -eq 0 ]] || { echo "unmutated control failed (exit $rc)"; tail -8 "$work/out.txt"; exit 1; }
echo "control: unmutated copy passes (exit 0)"

fresh
replace "$work/charts/spartan-alerts/files/catalogue.yaml" '{{ $value | printf "%.0f" }}%' '{{ $value | humanizePercentage }}'
expect_fail 'percent value multiplied by one hundred' 'RdsCpuHigh summary must format measured value for unit percent'

fresh
replace "$work/charts/spartan-alerts/files/catalogue.yaml" '(sum(kube_pod_status_ready{namespace="${NAMESPACE}",${POD_SELECTOR},condition="true"}) or (vector(0) and on() count(kube_pod_status_phase{namespace="${NAMESPACE}"}) and on() count(last_over_time(kube_pod_status_ready{namespace="${NAMESPACE}"}[1d])))) == ${THRESHOLD}' '(sum(kube_pod_status_phase{namespace="${NAMESPACE}",${POD_SELECTOR},phase="Running"}) or (vector(0) and on() count(kube_pod_status_phase{namespace="${NAMESPACE}"}))) == ${THRESHOLD}'
expect_fail 'Running pods mistaken for Ready pods' 'NoReadyPods fires just beyond threshold'

fresh
replace "$work/charts/spartan-alerts/files/catalogue.yaml" 'count(last_over_time(kube_pod_status_ready{namespace="${NAMESPACE}"}[1d]))' 'count(kube_pod_status_ready{namespace="${NAMESPACE}"})'
expect_fail 'readiness presence forgets stale series' 'NoReadyPods fires when the only pod is unschedulable after readiness goes stale'

tmpl="$work/charts/spartan-alerts/files/slack-explore.tmpl"

fresh
replace "$tmpl" '{{- if and .Annotations.explore_log_selector (not .Labels.pod) -}}' '{{- if and .Annotations.explore_log_selector .Labels.pod -}}'
expect_fail 'Logs link ignores rule selector' 'Logs link ignores explore_log_selector'

fresh
replace "$tmpl" '{{- if .Labels.namespace -}}{{- $sel = printf "%s,namespace=%q" $sel .Labels.namespace -}}{{- end -}}' '{{- $sel = printf "%s,namespace=%q" $sel $ns -}}'
expect_fail 'namespace injected for a namespace-less alert' 'on a label the alert lacks'

fresh
replace "$tmpl" '{{- $queries = printf $q "A" .Annotations.explore_expr -}}' '{{- $queries = printf $q "A" (reReplaceAll "\\s+" " " .Annotations.explore_expr) -}}'
expect_fail 'explore_expr whitespace collapsed' 'explore_expr altered'

fresh
replace "$tmpl" '{{- $queries = printf $q "A" (printf "ALERTS{%s}" $sel) -}}' '{{- $sel = printf "%s,pod=%q" $sel (or .Labels.pod "") -}}{{- $queries = printf $q "A" (printf "ALERTS{%s}" $sel) -}}'
expect_fail 'matcher on a label the alert lacks' 'on a label the alert lacks'

fresh
yq -i 'del(.tests[] | select(.name == "Http5xx fires just beyond threshold"))' "$work/charts/spartan-alerts/files/tests/catalogue-rules.test.yaml"
expect_fail 'catalogue rule without a firing fixture' 'without a firing fixture'

fresh
replace "$work/charts/spartan-alerts/templates/catalogue-rules.yaml" '"explore_expr" $texts.expr' '"explore_expr" (print $texts.expr " and on() vector(0) < 0")'
expect_fail 'explore_expr that returns no series' 'clamp_max(count('
fresh
t="$work/charts/spartan-alerts/files/tests"
yq -i 'del(.catalogue.workloads[].alertPrefix)' "$t/catalogue-workloads-values.yaml"
yq -i '(.tests[] | select(.name == "Workloads alpha fires beta silent") | .alert_rule_test) |= [.[0] | .alertname = "OomKilled"]' "$t/catalogue-rules.test.yaml"
run
[[ $rc -eq 0 ]] || { echo "same-name workload control failed (exit $rc)"; tail -8 "$work/out.txt"; exit 1; }
echo "control: same-name workload copies pass (exit 0)"
replace "$t/explore-fixtures.go" 'return name + "/" + labels["workload"]' 'return name'
expect_fail 'explore expression keyed by alert name only' 'clamp_max(count('
fresh
replace "$work/charts/spartan-alerts/files/catalogue.yaml" '    and (sum(increase(http_server_request_duration_seconds_count{${HTTP_SELECTOR},http_route!~"/health.*"}[5m])) - sum(increase(http_server_request_duration_seconds_bucket{${HTTP_SELECTOR},http_route!~"/health.*",le=~"1|1[.]0"}[5m]))) / sum(increase(http_server_request_duration_seconds_count{${HTTP_SELECTOR},http_route!~"/health.*"}[5m])) > ${THRESHOLD}' ''
expect_fail 'latency fast burn ignores its short window' 'Latency fast burn is silent when only the long window is high'
echo "PASS mutation check: every mutation was rejected"
