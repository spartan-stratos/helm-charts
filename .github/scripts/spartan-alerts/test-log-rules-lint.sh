#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
checkout=$(git -C "$here" rev-parse --show-toplevel)
python3 - "$checkout" <<'PY'
from pathlib import Path
import re
import subprocess
import sys

checkout = Path(sys.argv[1])
command = ['bash', str(checkout / '.github/scripts/spartan-alerts/check.sh'),
           '--chart-dir', str(checkout / 'charts/spartan-alerts'), '--namespace', 'default']
fixture = ['--values-file', str(checkout / 'charts/spartan-alerts/files/tests/log-rules-values.yaml')]


def run(name, args, error=None):
    result = subprocess.run(command + args, capture_output=True, text=True)
    if (result.returncode != 0 if error is None else result.returncode == 0 or error not in result.stderr):
        sys.exit(f'{name}: unexpected exit {result.returncode}\n{result.stdout}{result.stderr}')
    print(f'PASS: {name}')
    return re.sub(r'tmp\.[A-Za-z0-9]+', 'tmp.TMP', result.stdout)


baseline_values = ['--values-file', str(checkout / 'charts/spartan-alerts/ci/test-values.yaml')]
baseline = run('(a) no logRules', baseline_values)
assert run('(a) empty lanes unchanged', baseline_values + ['--log-rule-lanes', '']) == baseline
run('(b) valid rule with namespace fallback', fixture)
run('(b) valid rule with lane', fixture + ['--log-rule-lanes', 'api.yaml=default'])
run('(c) namespace outside allowed lane', fixture + [
    '--set-string', 'logRules.configMaps[0].groups[0].rules[0].labels.namespace=other',
    '--log-rule-lanes', 'api.yaml=default'], 'is not one of: default')
run('(d) lane mismatch', fixture + ['--log-rule-lanes', 'api.yaml=other\n*.yaml=default'],
    "lane but its namespace label is 'default'")
PY
