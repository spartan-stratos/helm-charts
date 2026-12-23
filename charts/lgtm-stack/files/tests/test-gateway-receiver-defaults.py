#!/usr/bin/env python3
"""Compare shared defaults with explicit filters and the base gateway bytes."""
import copy
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest

F = runpy.run_path(str(Path(__file__).with_name("test-gateway-log-drop.py")))
CHART, REPO, render, values = (F[key] for key in ("CHART", "REPO", "render", "values"))


class ReceiverDefaultsTest(unittest.TestCase):
    def test_explicit_parity(self):
        shared = values()
        shared["tenants"].append(copy.deepcopy(shared["tenants"][0]))
        shared["tenants"][2]["id"] = "third"
        shared["tenants"][2]["receivers"][0]["port"] = 4322
        dev = copy.deepcopy(shared["tenants"][0]["receivers"][0])
        dev.update(name="dev", port=4323)
        shared["tenants"][0]["receivers"].append(dev)
        shared["receiverDefaults"] = {
            "prod": dict(logDropLevels=["info", "debug", "trace"],
                         logKeepPatterns=["OutOfMemoryError|StackOverflowError"],
                         traceDropRootDbSpans=True),
            "dev": dict(logDropLevels=["error"], allowDropErrorLevels=True)}
        explicit = copy.deepcopy(shared)
        defaults = explicit.pop("receiverDefaults")
        for tenant in explicit["tenants"]:
            for receiver in tenant.get("receivers", []):
                receiver.update(defaults[receiver["name"]])
        for isolation in (True, False):
            shared["tenantIsolation"]["enabled"] = isolation
            explicit["tenantIsolation"]["enabled"] = isolation
            self.assertEqual(render(CHART, shared), render(CHART, explicit))

    def test_unset_and_empty_parity(self):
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
                self.assertEqual(render(CHART, config), expected)
                config["receiverDefaults"] = {}
                self.assertEqual(render(CHART, config), expected)

    def test_legacy_does_not_inherit(self):
        config = values()
        config["tenants"][1]["id"] = "prod"
        before = render(CHART, config)
        config["receiverDefaults"] = {"prod": dict(traceDropRootDbSpans=True)}
        after = render(CHART, config)
        boundary = 'otelcol.auth.basic "tenant_1"'
        self.assertEqual(before[before.index(boundary):], after[after.index(boundary):])
        self.assertIn('filter "trace_drop_0"', after)


if __name__ == "__main__":
    unittest.main()
