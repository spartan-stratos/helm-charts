#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git -C "$root" archive a096fcc charts/spartan-alerts | tar -x -C "$tmp"
base="$tmp/charts/spartan-alerts"
chart="$root/charts/spartan-alerts"
# Compare template bytes at the same chart version, including existing chart-version labels.
yq -i '.version = "0.9.0"' "$base/Chart.yaml"
for fixture in catalogue-values.yaml catalogue-workloads-values.yaml rds-derived-values.yaml tenant-platform-values.yaml log-rules-values.yaml; do
  helm template alerts "$base" --namespace tenant-dev -f "$chart/files/tests/$fixture" > "$tmp/base.yaml"
  helm template alerts "$chart" --namespace tenant-dev -f "$chart/files/tests/$fixture" > "$tmp/current.yaml"
  python3 - "$tmp/base.yaml" "$tmp/current.yaml" <<'PY'
from pathlib import Path
import sys
base, current = (Path(p).read_text() for p in sys.argv[1:])
documents = current.split('---\n')
current = '---\n'.join(d for d in documents if not d.startswith('# Source: spartan-alerts/templates/log-catalogue-rules.yaml\n'))
assert base == current, 'Existing rendered bytes changed'
PY
  echo "PASS unchanged existing resources: $fixture"
done
for environment in dev prod; do
  mkdir -p "$tmp/$environment"
  helm template alerts "$chart" --namespace "tenant-$environment" -f "$chart/files/tests/catalogue-values.yaml" --set "env=$environment" --set catalogue.alertPrefix=Api > "$tmp/rendered.yaml"
  python3 - "$tmp/rendered.yaml" "$tmp/$environment/log-catalogue.yaml" "$environment" <<'PY'
from pathlib import Path
import re
import sys
import yaml
rendered, destination, environment = sys.argv[1:]
maps = [d for d in yaml.safe_load_all(Path(rendered).read_text()) if d and d.get('kind') == 'ConfigMap' and d['metadata'].get('labels', {}).get('loki_rule') == '1']
assert len(maps) == 1
content = maps[0]['data']['log-catalogue.yaml']
Path(destination).write_text(content)
group, = yaml.safe_load(content)['groups']
assert group['name'] == 'Api-log-' + environment
rules = group['rules']
assert [r['alert'] for r in rules] == ['ApiLogOutOfMemory', 'ApiLogErrorBurst', 'ApiLogVolumeHigh', 'ApiLogVolumeHigh', 'ApiLogVolumeSpike']
assert [r['for'] for r in rules] == ['0m', '10m', '15m', '15m', '30m']
assert [r['labels']['tier'] for r in rules] == ['P2', 'P3', 'P3', 'P2', 'P3']
assert [r['labels']['severity'] for r in rules] == ['critical', 'warning', 'warning', 'critical', 'warning']
for rule in rules:
    assert rule['labels']['namespace'] == 'tenant-' + environment
    assert 'k8s_namespace_name="tenant-' + environment + '"' in rule['expr']
    assert '${' not in rule['expr']
    assert rule['annotations']['explore_log_selector'] == '{service_name=~".+"} | k8s_namespace_name="tenant-' + environment + '"'
    assert rule['annotations']['explore_log_selector'] in rule['expr']
assert '|~ "\\\\b(OutOfMemoryError|StackOverflowError)" [5m])) > 0' in rules[0]['expr']
oom = re.compile(rules[0]['annotations']['explore_log_filter'])
for line in ('java.lang.OutOfMemoryError: Java heap space', 'Caused by: java.lang.StackOverflowError', '{"msg":"OutOfMemoryError"}'):
    assert oom.search(line), line
for line in ('     bool HeapDumpOnOutOfMemoryError               = false', 'ccstrlist OnOutOfMemoryError =', '-XX:+ExitOnOutOfMemoryError'):
    assert not oom.search(line), line
assert '|~ "(?i)(\\\\bERROR\\\\b|\\\\bFATAL\\\\b|Exception)" [10m])) > 200' in rules[1]['expr']
assert float(rules[2]['expr'].rsplit(' > ', 1)[1]) == 100000000
assert float(rules[3]['expr'].rsplit(' > ', 1)[1]) == 500000000
assert '> 5 * sum(bytes_over_time(' in rules[4]['expr']
assert '[1h] offset 1d)' in rules[4]['expr']
assert float(rules[4]['expr'].rsplit(' > ', 1)[1].rstrip(')')) == 25000000
print('PASS ' + environment + ': ' + ', '.join(r['alert'] for r in rules))
PY
  bash "$root/charts/lgtm-stack/files/tests/lint-namespaced-rules.sh" "$tmp/$environment" "tenant-$environment"
  if [[ "${1:-}" == --runtime ]]; then
    bash "$root/charts/lgtm-stack/files/tests/test-loki-rules-load.sh" "$tmp/$environment" catalogue-test
  fi
done
if [[ "${1:-}" == --runtime || "${1:-}" == --volume-only ]]; then
  python3 - "$chart" "$tmp" <<'PY'
import http.client
import json
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import yaml

chart, temporary = sys.argv[1:]
rendered = subprocess.check_output(['helm', 'template', 'volume-test', chart, '--namespace', 'volume-test', '--set', 'env=test', '--set', 'logCatalogue.volume.warnBytes=100', '--set', 'logCatalogue.volume.critBytes=500', '--show-only', 'templates/log-catalogue-rules.yaml'], text=True)
rules = yaml.safe_load(yaml.safe_load(rendered)['data']['log-catalogue.yaml'])['groups'][0]['rules']
expressions = [r['expr'] for r in rules if r['alert'] == 'LogVolumeHigh']
config = Path(temporary) / 'volume-loki.yaml'
config.write_text('''auth_enabled: true
server: {http_listen_port: 3100, grpc_listen_port: 9096, log_level: error}
common:
  instance_addr: 127.0.0.1
  path_prefix: /tmp/loki
  replication_factor: 1
  ring: {kvstore: {store: inmemory}}
  storage: {filesystem: {chunks_directory: /tmp/loki/chunks, rules_directory: /tmp/loki/rules}}
schema_config:
  configs:
    - {from: "2024-01-01", store: tsdb, object_store: filesystem, schema: v13, index: {prefix: loki_index_, period: 24h}}
limits_config: {allow_structured_metadata: true}
''')
config.chmod(0o644)
container = subprocess.check_output(['docker', 'run', '-d', '-p', '127.0.0.1::3100', '-v', str(config) + ':/etc/loki/loki.yaml:ro', 'docker.io/grafana/loki:3.7.8', '-config.file=/etc/loki/loki.yaml'], text=True).strip()
try:
    port = subprocess.check_output(['docker', 'port', container, '3100/tcp'], text=True).strip()
    base = 'http://' + port
    def request(path, tenant='fire', payload=None):
        data = None if payload is None else json.dumps(payload).encode()
        req = urllib.request.Request(base + path, data=data, headers={'X-Scope-OrgID': tenant, 'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as response:
            return response.read()
    deadline = time.monotonic() + 120
    while True:
        try:
            request('/ready')
            break
        except (urllib.error.URLError, TimeoutError, http.client.RemoteDisconnected, ConnectionError):
            assert time.monotonic() < deadline, 'Volume Loki readiness timeout'
            time.sleep(1)
    def push(line, namespace='volume-test'):
        request('/loki/api/v1/push', payload={'streams': [{'stream': {'service_name': 'volume-app'}, 'values': [[str(time.time_ns()), line, {'k8s_namespace_name': namespace}]]}]})
    def result(expr, tenant='fire'):
        response = json.loads(request('/loki/api/v1/query?' + urllib.parse.urlencode({'query': expr}), tenant))
        assert response['status'] == 'success', response
        return response['data']['result']
    push('x' * 1000, 'other-namespace')
    assert all(not result(expr) for expr in expressions), 'Other namespace triggered volume alert'
    push('x' * 200)
    assert result(expressions[0]), 'Warning expression did not fire above 100 bytes'
    assert not result(expressions[1]), 'Critical expression fired below 500 bytes'
    push('x' * 400)
    assert all(result(expr) for expr in expressions), 'Volume expressions did not fire above thresholds'
    assert all(not result(expr, 'quiet') for expr in expressions), 'Quiet tenant triggered volume alert'
    print('PASS volume expressions: warning fires, critical stays quiet below threshold then fires, foreign namespace and quiet tenant stay quiet')
finally:
    subprocess.run(['docker', 'rm', '-fv', container], check=True, stdout=subprocess.DEVNULL)
PY
fi
