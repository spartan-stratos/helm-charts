#!/usr/bin/env bash
set -euo pipefail
chart=''
namespace=''
release=alerts
tests=''
log_rule_lanes=''
values=()
value_files=()
services=()
negative_controls=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --chart-dir) chart=$2; shift 2 ;;
    --values-file) values+=(-f "$2"); value_files+=("$2"); shift 2 ;;
    --values-files) while IFS= read -r value; do [[ -z "$value" ]] || { values+=(-f "$value"); value_files+=("$value"); }; done <<< "$2"; shift 2 ;;
    --namespace) namespace=$2; shift 2 ;;
    --release-name) release=$2; shift 2 ;;
    --service-name) services+=(--service-name "$2"); shift 2 ;;
    --service-names) while IFS= read -r service; do [[ -z "$service" ]] || services+=(--service-name "$service"); done <<< "$2"; shift 2 ;;
    --tests-file) tests=$2; shift 2 ;;
    --log-rule-lanes) log_rule_lanes=$2; shift 2 ;;
    --set-string) values+=(--set-string "$2"); shift 2 ;;
    --negative-controls) negative_controls=true; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done
[[ -n "$chart" && -n "$namespace" ]] || { echo 'Required: --chart-dir and --namespace' >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd -P)
chart=$(cd "$chart" && pwd -P)
checkout=$(git -C "$here" rev-parse --show-toplevel)
[[ "$chart" == "$checkout/"* ]] || { echo 'Chart must be from the script checkout' >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
lanes=()
allowed_namespaces=()
while IFS= read -r lane; do
  [[ -n "$lane" ]] || continue
  if [[ "$lane" != *=* || -z "${lane%%=*}" || -z "${lane#*=}" || "${lane#*=}" == *=* ]]; then
    echo "Invalid log rule lane: $lane (expected <file-glob>=<namespace>)" >&2
    exit 1
  fi
  lanes+=(--lane "$lane")
  lane_namespace=${lane#*=}
  present=false
  for existing in "${allowed_namespaces[@]}"; do
    [[ "$existing" != "$lane_namespace" ]] || present=true
  done
  [[ "$present" == true ]] || allowed_namespaces+=("$lane_namespace")
done <<< "${log_rule_lanes//,/$'\n'}"
[[ ${#allowed_namespaces[@]} -gt 0 ]] || allowed_namespaces+=("$namespace")
if [[ "$negative_controls" == true ]]; then
  python3 - "$here/check.sh" "$chart" "$namespace" "$release" <<'PY'
from pathlib import Path
import subprocess
import sys

script, chart, namespace, release = sys.argv[1:]
fixtures = sorted((Path(chart) / 'files/tests/negative').glob('*.yaml'))
if not fixtures:
    sys.exit('No negative controls found')
for fixture in fixtures:
    result = subprocess.run(['bash', script, '--chart-dir', chart, '--namespace', namespace,
                             '--service-name', 'service',
                             '--release-name', release, '--values-file', str(fixture)],
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(result.stdout, end='')
    if result.returncode != 1 or 'UNPINNED:' not in result.stdout:
        sys.exit(f'Negative control did not fail with UNPINNED: {fixture}')
print('negative controls ok')
PY
  exit 0
fi
helm template "$release" "$chart" --namespace "$namespace" "${values[@]}" > "$tmp/rendered.yaml"
# Merge in Helm values-file order, including defaults, before deriving release pins.
# shellcheck disable=SC2016 # $item belongs to yq, not the shell.
yq eval-all '. as $item ireduce ({}; . * $item)' "$chart/values.yaml" "${value_files[@]}" > "$tmp/values.yaml"
while IFS= read -r service; do
  [[ -n "$service" ]] || continue
  present=false
  for existing in "${services[@]}"; do
    [[ "$existing" != "$service" ]] || present=true
  done
  [[ "$present" == true ]] || services+=(--service-name "$service")
done < <(yq -r '[.service.name, .catalogue.serviceName] | .[] | select(. != null and . != "")' "$tmp/values.yaml")
python3 "$here/check-rendered.py" --namespace "$namespace" "${services[@]}" "$tmp/rendered.yaml"
yq ea -o=json -I=0 'select(.kind == "ConfigMap" and .metadata.labels.loki_rule == "1")' "$tmp/rendered.yaml" > "$tmp/loki-configmaps.json"
if [[ -s "$tmp/loki-configmaps.json" ]]; then
  lint_script="$checkout/charts/lgtm-stack/files/tests/lint-namespaced-rules.sh"
  [[ -f "$lint_script" ]] || { echo "Missing Loki rule lint script: $lint_script" >&2; exit 1; }
  python3 - "$tmp/loki-configmaps.json" "$tmp/loki-rules" <<'PY'
import json
from pathlib import Path
import sys

source, destination = map(Path, sys.argv[1:])
destination.mkdir()
for line in source.read_text().splitlines():
    for name, content in (json.loads(line).get('data') or {}).items():
        if Path(name).name != name or name in {'.', '..'}:
            sys.exit(f'Invalid Loki rule file name: {name}')
        path = destination / name
        if path.exists():
            sys.exit(f'Duplicate Loki rule file name: {name}')
        path.write_text(content)
PY
  bash "$lint_script" "$tmp/loki-rules" "${allowed_namespaces[@]}" "${lanes[@]}"
fi
# All documents contribute groups so a second PrometheusRule cannot escape promtool.
yq ea '[select(.kind == "PrometheusRule") | .spec.groups[]] | {"groups": .}' "$tmp/rendered.yaml" > "$tmp/catalogue-rules.yaml"
"${PROMTOOL:-promtool}" check rules "$tmp/catalogue-rules.yaml"
if [[ -n "$tests" ]]; then
  # Tests must read the merged rules rather than a caller-relative rule path.
  yq '.rule_files = ["catalogue-rules.yaml"]' "$tests" > "$tmp/rules.test.yaml"
  (cd "$tmp" && "${PROMTOOL:-promtool}" test rules rules.test.yaml)
fi
