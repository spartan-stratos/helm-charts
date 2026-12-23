#!/usr/bin/env python3
"""Compare generated lane routing and default bytes with the base templates."""
import copy
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest

F = runpy.run_path(str(Path(__file__).with_name("test-gateway-log-drop.py")))
CHART, REPO, render, values = (F[key] for key in ("CHART", "REPO", "render", "values"))
CONDITION = ('kind == SPAN_KIND_CLIENT and IsRootSpan() and status.code != STATUS_CODE_ERROR '
             'and (attributes["db.system"] != nil or attributes["db.system.name"] != nil)')


class TraceDropTest(unittest.TestCase):
    def test_default_parity(self):
        with tempfile.TemporaryDirectory() as directory:
            original = Path(directory) / "chart"
            shutil.copytree(CHART, original)
            for name in ("_gateway.tpl", "_gateway-kubernetes.tpl"):
                source = subprocess.run(
                    ["git", "show", "origin/master:charts/lgtm-stack/templates/" + name],
                    cwd=REPO, capture_output=True, text=True, check=True)
                (original / "templates" / name).write_text(source.stdout)
            for isolation in (True, False):
                config = values()
                config["tenantIsolation"]["enabled"] = isolation
                expected = render(original, config)
                self.assertEqual(F["without_comments"](render(CHART, config)), F["without_comments"](expected))
                config["tenants"][0]["receivers"][0]["traceDropRootDbSpans"] = False
                config["tenants"][1]["traceDropRootDbSpans"] = False
                self.assertEqual(F["without_comments"](render(CHART, config)), F["without_comments"](expected))

    def test_lane_scope_and_other_signals(self):
        config = values()
        before = render(CHART, config)
        enabled = copy.deepcopy(config)
        enabled["tenants"][0]["receivers"][0]["traceDropRootDbSpans"] = True
        after = render(CHART, enabled)
        boundary = 'otelcol.auth.basic "tenant_1"'
        self.assertEqual(before[before.index(boundary):], after[after.index(boundary):])
        self.assertNotIn("trace_drop_1", after)
        block = ('otelcol.processor.filter "trace_drop_0" {\n'
                 '  error_mode = "ignore"\n  traces {\n'
                 '    span = [' + json.dumps(CONDITION) + ']\n  }\n  output {\n'
                 '    traces = [otelcol.processor.attributes.tenant_0.input]\n  }\n}\n')
        self.assertIn(block, after)
        restored = after.replace(block, "").replace(
            "traces = [otelcol.processor.filter.trace_drop_0.input]",
            "traces = [otelcol.processor.attributes.tenant_0.input]")
        self.assertEqual(restored, before)


if __name__ == "__main__":
    unittest.main()
