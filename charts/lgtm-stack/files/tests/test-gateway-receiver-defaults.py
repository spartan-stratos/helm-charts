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
    def test_mixed_lane_comment_parity(self):
        config = values()
        fixture = F["yaml"].safe_load((Path(__file__).with_name("ecs-receiver-values.yaml")).read_text())
        config["tenants"].append(fixture["tenants"][0])
        config["tenants"][0]["receivers"][0].update(
            logDropLevels=["info", "debug", "trace"],
            logKeepPatterns=["OutOfMemoryError|StackOverflowError"],
            traceDropRootDbSpans=True, stampNamespace="example-prod")
        with tempfile.TemporaryDirectory() as directory:
            original = Path(directory) / "chart"
            shutil.copytree(CHART, original)
            for name in ("_gateway.tpl", "_gateway-kubernetes.tpl", "_gateway-ecs.tpl", "_gateway-transport.tpl"):
                source = subprocess.run(
                    ["git", "show", "origin/master:charts/lgtm-stack/templates/" + name],
                    cwd=REPO, capture_output=True, text=True, check=True)
                (original / "templates" / name).write_text(source.stdout)
            def unchanged(content):
                statement = ', ' + F["json"].dumps('set(attributes["service.namespace"], "example-prod")')
                content = content.replace(statement, "")
                lines = F["without_comments"](content).splitlines()
                for index, line in enumerate(lines):
                    if "log_record = [" in line and "severity_text" in line:
                        prefix, encoded = line.split("log_record = [", 1)
                        expression = F["json"].loads(encoded[:-1])
                        expression = F["re"].sub(
                            r' and not IsMatch\(body, "(?:\\.|[^"\\])*"\)', "", expression)
                        selected = "info|debug|trace"
                        old = r"(?i)(^|\s)level=(%s)(\s|$)" % selected
                        new = r"(?i)((^|\s)level=(%s)(\s|$)|%s)" % (
                            selected, F["PLAIN_PREFIX"] % selected)
                        expression = expression.replace(F["json"].dumps(new), F["json"].dumps(old))
                        lines[index] = prefix + "log_record = [" + F["json"].dumps(expression) + "]"
                return "\n".join(lines)
            self.assertEqual(unchanged(render(CHART, config)), unchanged(render(original, config)))

    def test_forty_lane_size(self):
        config = values()
        template = config["tenants"][0]
        config["tenants"] = []
        for index in range(40):
            tenant = copy.deepcopy(template)
            tenant["id"] = f"example-{index}"
            receiver = tenant["receivers"][0]
            receiver.update(port=4320 + index, logDropLevels=["info", "debug", "trace"],
                            logKeepPatterns=["OutOfMemoryError|StackOverflowError"],
                            traceDropRootDbSpans=True, stampNamespace="example-prod", logEnvironment="prod")
            config["tenants"].append(tenant)
        measured = len(render(CHART, config).encode())
        print(f"Gateway config size for 40 Kubernetes lanes: {measured} bytes", flush=True)
        self.assertLessEqual(measured, 247792)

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
                self.assertEqual(F["without_comments"](render(CHART, config)), F["without_comments"](expected))
                config["receiverDefaults"] = {}
                self.assertEqual(F["without_comments"](render(CHART, config)), F["without_comments"](expected))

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
