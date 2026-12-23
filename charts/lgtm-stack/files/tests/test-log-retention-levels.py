#!/usr/bin/env python3
import copy
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
import unittest

import yaml

F = runpy.run_path(str(Path(__file__).with_name("test-gateway-log-drop.py")))
CHART, REPO, values = (F[key] for key in ("CHART", "REPO", "values"))


def render(config, chart=CHART):
    result = subprocess.run(["helm", "template", "test", str(chart), "-f", "-"],
                            input=json.dumps(config), text=True, capture_output=True)
    if result.returncode:
        raise ValueError(result.stderr)
    documents = {d["metadata"]["name"]: d for d in yaml.safe_load_all(result.stdout) if d}
    gateway = component(documents, "alloy-gateway")["alloy"]["configMap"]
    content = F["gateway_config"](chart, documents["lgtm-alloy-gateway"])
    gateway["content"] = F["without_comments"](content)
    return documents


def component(documents, name):
    spec = documents["lgtm-" + name]["spec"]
    source = spec["sources"][0] if "sources" in spec else spec["source"]
    return source["helm"]["valuesObject"]


class LogRetentionLevelsTest(unittest.TestCase):
    def test_plain_prefix_selectors(self):
        for levels in (("info",), ("info", "debug", "trace"), ("debug", "trace")):
            config = values()
            config["podLogs"] = {"dropLevels": list(levels)}
            content = component(render(config), "alloy")["alloy"]["configMap"]["content"]
            selectors = [json.loads(line.split("=", 1)[1].strip())
                         for line in content.splitlines() if line.strip().startswith("selector =")]
            for body, level in F["PLAIN_CASES"]:
                with self.subTest(levels=levels, body=body):
                    actual = any(all(bool(re.search(json.loads(pattern), body)) == (operator == "|~")
                                     for operator, pattern in re.findall(
                                         r'(!~|\|~)\s*("(?:\\.|[^"\\])*")', selector))
                                 for selector in selectors)
                    self.assertEqual(actual, level.lower() in levels)

    def test_namespace_overrides(self):
        config = values()
        config["podLogs"] = dict(dropLevels=["info", "debug", "trace"],
                                 keepPatterns=["OutOfMemoryError"], overrides={
                                     "example-prod": {"dropLevels": ["debug", "trace"]},
                                     "disabled": {"dropLevels": []},
                                     "custom": {"keepPatterns": []},
                                     "errors": {"dropLevels": ["error"], "allowDropErrorLevels": True}})
        content = component(render(config), "alloy")["alloy"]["configMap"]["content"]
        selectors = [json.loads(line.split("=", 1)[1].strip()) for line in content.splitlines()
                     if line.strip().startswith("selector =")]
        default = [s for s in selectors if 'namespace!=' in s]
        self.assertEqual(len(default), 3)
        for selector in default:
            for namespace in config["podLogs"]["overrides"]:
                self.assertIn('namespace!="' + namespace + '"', selector)
        overridden = [s for s in selectors if 'namespace="example-prod"' in s]
        self.assertEqual(len(overridden), 2)
        self.assertTrue(all("debug|trace" in s and "OutOfMemoryError" in s for s in overridden))
        self.assertFalse(any('namespace="disabled"' in s for s in selectors))
        self.assertTrue(all("OutOfMemoryError" not in s for s in selectors if 'namespace="custom"' in s))
        self.assertTrue(any('namespace="errors"' in s for s in selectors))
        config["podLogs"]["allowDropErrorLevels"] = True
        config["podLogs"]["dropLevels"] = ["fatal"]
        config["podLogs"]["overrides"] = {"inherited": {}}
        self.assertIn('namespace=\\"inherited\\"', component(render(config), "alloy")["alloy"]["configMap"]["content"])
        config["podLogs"]["overrides"]["inherited"]["allowDropErrorLevels"] = False
        with self.assertRaises(ValueError):
            render(config)
        for overrides in ([], {"bad.name": {}}, {"Upper": {}}, {"a" * 64: {}},
                          {"bad": []}, {"bad": {"unknown": []}},
                          {"bad": {"dropLevels": ["error"]}},
                          {"bad": {"dropLevels": ["fatal"]}},
                          {"bad": {"dropLevels": "debug"}},
                          {"bad": {"keepPatterns": [3]}},
                          {"bad": {"allowDropErrorLevels": "true"}}):
            config["podLogs"] = {"overrides": overrides}
            with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                render(config)

    def test_off_parity(self):
        def without_positions(documents):
            node = component(documents, "alloy")
            node["alloy"].pop("storagePath", None)
            for path in (("alloy", "mounts"), ("controller", "volumes")):
                parent = node.get(path[0], {})
                settings = parent.get(path[1], {})
                if "extra" in settings:
                    settings["extra"] = [entry for entry in settings["extra"]
                                         if entry.get("name") != "alloy-data"]
                    if not settings["extra"]:
                        settings.pop("extra")
                if not settings:
                    parent.pop(path[1], None)
                if not parent:
                    node.pop(path[0], None)
            return documents

        with tempfile.TemporaryDirectory() as directory:
            chart = Path(directory) / "chart"
            shutil.copytree(CHART, chart)
            for name in ("templates/_gateway.tpl", "templates/_gateway-kubernetes.tpl",
                         "templates/_helpers.tpl", "presets/alloy.yaml", "presets/loki.yaml"):
                result = subprocess.run(["git", "show", "origin/master:charts/lgtm-stack/" + name],
                                        cwd=REPO, text=True, capture_output=True, check=True)
                # Helpers without this addon cannot render the second source of the current Application.
                if name == "templates/_helpers.tpl" and "gatewayConfig:" not in result.stdout:
                    continue
                (chart / name).write_text(result.stdout)
            for isolation in (True, False):
                config = values()
                config["tenantIsolation"]["enabled"] = isolation
                expected = without_positions(render(config, chart))
                self.assertEqual(without_positions(render(config)), expected)
                config.update(logRetention={"environments": {}},
                              podLogs={"dropLevels": [], "keepPatterns": []})
                self.assertEqual(without_positions(render(config)), expected)

    def test_environment_defaults_and_escaping(self):
        config = values()
        config["receiverDefaults"] = {"prod": {"logEnvironment": 'dev"\\name'}}
        gateway = component(render(config), "alloy-gateway")["alloy"]["configMap"]["content"]
        lines = [line for line in gateway.splitlines() if 'deployment.environment' in line]
        self.assertEqual(len(lines), 1)
        statement = json.loads(lines[0].strip()[len("statements = ["):-1])
        self.assertIn(json.dumps('dev"\\name'), statement)
        self.assertIn('attributes["deployment.environment.name"] == nil and attributes["deployment.environment"] == nil', statement)
        explicit = copy.deepcopy(config)
        explicit.pop("receiverDefaults")
        explicit["tenants"][0]["receivers"][0]["logEnvironment"] = 'dev"\\name'
        self.assertEqual(component(render(config), "alloy-gateway"),
                         component(render(explicit), "alloy-gateway"))
        config["tenants"][0]["receivers"][0]["logEnvironment"] = ""
        self.assertNotIn('deployment.environment', component(render(config), "alloy-gateway")["alloy"]["configMap"]["content"])

    def test_retention(self):
        config = values()
        config["logRetention"] = {"environments": {"dev": "72h", "test": "1d"}}
        rules = component(render(config), "loki")["loki"]["limits_config"]["retention_stream"]
        self.assertEqual(rules, [dict(selector='{'+label+'="'+name+'"}', period=period, priority=1)
                                 for name, period in (("dev", "72h"), ("test", "1d"))
                                 for label in ("deployment_environment_name", "deployment_environment")])

    def test_invalid(self):
        for setting in (
                {"logRetention": {"environments": {"dev": "23h59m"}}},
                {"logRetention": {"environments": {"dev": "bogus"}}},
                {"logRetention": {"environments": {"dev": "24h1h"}}},
                {"logRetention": {"environments": {"dev": "1s24h"}}},
                {"logRetention": {"environments": {"dev": "999999999999999999999999h"}}},
                {"logRetention": {"environments": {"dev": 72}}},
                {"logRetention": {"environments": {'bad"': "72h"}}},
                {"podLogs": {"dropLevels": ["error"]}},
                {"podLogs": {"dropLevels": ["fatal"]}},
                {"podLogs": {"dropLevels": ["unknown"]}},
                {"podLogs": {"keepPatterns": [3]}},
                {"podLogs": {"dropLevels": "info"}},
                {"receiverDefaults": {"prod": {"logEnvironment": 42}}}):
            with self.subTest(setting=setting), self.assertRaises(ValueError):
                render(dict(values(), **setting))
        for override in ({"compactor": {"retention_enabled": False}},
                         {"structuredConfig": {"compactor": {"retention_enabled": False}}},
                         {"structuredConfig": {"limits_config": {"retention_stream": []}}},
                         {"limits_config": {"retention_stream": []}}):
            config = values()
            config.update(logRetention={"environments": {"dev": "72h"}},
                          components={"loki": {"values": {"loki": override}}})
            with self.subTest(override=override), self.assertRaises(ValueError):
                render(config)

    def test_selected_aliases_share_the_body_guard(self):
        for selected, aliases in (("warn", ("warn", "warning")),
                                  ("error", ("error", "err")),
                                  ("fatal", ("fatal", "critical", "panic"))):
            config = values()
            config["podLogs"] = {"dropLevels": [selected], "allowDropErrorLevels": True}
            config["tenants"][0]["receivers"][0].update(
                logDropLevels=[selected], allowDropErrorLevels=True)
            documents = render(config)
            node = component(documents, "alloy")["alloy"]["configMap"]["content"]
            selector = next(json.loads(line.split("=", 1)[1].strip())
                            for line in node.splitlines() if line.strip().startswith("selector ="))
            guard = json.loads(re.findall(r'!~\s*("(?:\\.|[^"\\])*")', selector)[-1])
            gateway = component(documents, "alloy-gateway")["alloy"]["configMap"]["content"]
            expression = next(json.loads(line.split("log_record = [", 1)[1][:-1])
                              for line in gateway.splitlines() if "severity_text" in line)
            self.assertIn("and not IsMatch(body, " + json.dumps(guard) + ")", expression)
            for alias in aliases:
                self.assertIsNone(re.search(guard, '{"level":"%s"}' % alias))
                self.assertIsNone(re.search(guard, 'level="%s"' % alias))
            self.assertIsNotNone(re.search(guard, '{"level":"info"}'))

    def test_rendered_node_filters(self):
        config = values()
        config["podLogs"] = {"dropLevels": ["INFO", "debug", "trace"],
                             "keepPatterns": [r'keep"\\marker']}
        content = component(render(config), "alloy")["alloy"]["configMap"]["content"]
        selectors = [json.loads(line.split("=", 1)[1].strip()) for line in content.splitlines()
                     if line.strip().startswith("selector =")]
        self.assertEqual(len(selectors), 3)
        def drops(line):
            for selector in selectors:
                filters = re.findall(r'(!~|\|~)\s*("(?:\\.|[^"\\])*")', selector)
                if all(bool(re.search(json.loads(pattern), line)) == (operator == "|~")
                       for operator, pattern in filters):
                    return True
            return False
        for line, expected in (
                ('{"level":"INFO"}', True), ('level=debug message=hello', True),
                ('I1223 12:00:00 info', True), ('W1223 warning', False),
                ('E1223 error listing rules', False), ('level=error failed to list rules', False),
                ('{"level":"error","msg":"failed to list rules"}', False),
                ('F1223 fatal', False), ('plain continuation', False),
                ('{"level":"unknown"} level=info', False),
                ('I1223 level=warn', False), ('{"level":"warn"} level=info', False),
                ('{"level":"info"} keep"\\marker', False), ('level=information', False)):
            with self.subTest(line=line):
                self.assertEqual(drops(line), expected)
        for line, expected in F["NESTED_CASES"]:
            with self.subTest(line=line):
                self.assertEqual(F["drops"](line), expected)
                self.assertEqual(drops(line), expected)
        config["podLogs"] = {"dropLevels": ["ERROR", "fatal"], "allowDropErrorLevels": True}
        self.assertIn('action = "drop"', component(render(config), "alloy")["alloy"]["configMap"]["content"])


if __name__ == "__main__":
    unittest.main()
