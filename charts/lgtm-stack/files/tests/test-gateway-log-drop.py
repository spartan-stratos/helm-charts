"""Render parity and a reference evaluator for the generated OTTL regexes."""
import copy
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

import yaml

CHART = Path(__file__).resolve().parents[2]
REPO = CHART.parents[1]
SEVERITY = r"(?i)^(info)$"
JSON_DROP = r'(?i)"level"\s*:\s*"(info)"'
JSON_PRESENT = r'(?i)"level"\s*:\s*"[^"]*"'
PLAIN_PREFIX = (r'^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}'
                r'([,.]\d+)?(Z|[+-]\d{2}:?\d{2})?\s+\[?(%s)\]?(\s|$)')
LOGFMT = r"(?i)((^|\s)level=(info)(\s|$)|%s)" % (PLAIN_PREFIX % "info")
KEPT = "trace|debug|warn|warning|error|err|fatal|critical|panic"
BODY_KEEP = (r'(?i)("level"\s*:\s*"(%s)"|(^|\s)level="?(%s)"?(\s|$)|%s)'
             % (KEPT, KEPT, PLAIN_PREFIX % KEPT))
PLAIN_CASES = [
    (f"2026-01-02{separator}05:39:58{suffix} {level} a.b :: message", level)
    for separator, suffix in ((" ", ",123"), (" ", ".123"), (" ", ""),
                              ("T", "Z"), ("T", "+07:00"))
    for level in ("DEBUG", "INFO", "WARN", "WARNING", "ERROR", "FATAL")
] + [
    ("2026-01-02 05:39:58,123 [DEBUG] a.b :: message", "DEBUG"),
    ("2026-01-02 05:39:58,123 ERROR a.b :: changed level=info", "ERROR"),
    ("2026-01-02 05:39:58,123 INFO a.b :: level=error", "ERROR"),
    ("2026-01-02 05:39:58,123 WARN a.b :: DEBUG mode on", "WARN"),
    ("request at 2026-01-02 05:39:58 DEBUG", ""),
    ("    at example.logger.method(Logger.java:42)", ""),
    ("2026-01-02 05:39:58 DEBUGGER a.b :: message", ""),
    ('2026-01-02 05:39:58 DEBUG {"level":"unknown"}', ""),
]
NESTED_CASES = [
    (body, False)
    for level in ("error", "warn", "warning", "err", "fatal", "critical", "panic")
    for body in (
        '{"level":"%s","payload":{"level":"info"}}' % level,
        '{"payload":{"level":"info"},"level":"%s"}' % level,
        'level=%s msg="changed level=info now"' % level,
        'msg="changed level=info now" level=%s' % level,
        'level="%s" msg="changed level=info now"' % level,
        'msg="changed level=info now" level="%s"' % level,
        '{"level":"info"} level="%s"' % level,
        'level="%s" {"level":"info"}' % level,
    )
] + [('{"level":"info"}', True),
     ('{"level":"info","payload":{"level":"info"}}', True),
     ('{"payload":{"level":"info"},"level":"info"}', True),
     ('level=info msg="changed level=info now"', True)]
KEEP = "OutOfMemoryError|StackOverflowError"


def condition():
    patterns = [json.dumps(p) for p in (SEVERITY, BODY_KEEP, JSON_DROP, JSON_PRESENT, LOGFMT)]
    return ('(IsMatch(severity_text, %s) or ((severity_text == nil or severity_text == "") '
            'and IsString(body) and not IsMatch(body, %s) and (IsMatch(body, %s) or (not IsMatch(body, %s) '
            'and IsMatch(body, %s)))))' % tuple(patterns)
            + " and not (IsString(body) and IsMatch(body, " + json.dumps(KEEP) + "))")


def drops(body, severity="", levels=("info",)):
    selected = "|".join(levels)
    kept = "|".join(level for level in "trace|debug|info|warn|warning|error|err|fatal|critical|panic".split("|")
                    if level not in levels)
    if isinstance(body, str) and re.search(KEEP, body):
        return False
    if severity:
        return bool(re.search(r"(?i)^(%s)$" % selected, severity))
    if not isinstance(body, str):
        return False
    guard = (r'(?i)("level"\s*:\s*"(%s)"|(^|\s)level="?(%s)"?(\s|$)|%s)'
             % (kept, kept, PLAIN_PREFIX % kept))
    if re.search(guard, body):
        return False
    if re.search(JSON_PRESENT, body):
        return bool(re.search(r'(?i)"level"\s*:\s*"(%s)"' % selected, body))
    return bool(re.search(r"(?i)((^|\s)level=(%s)(\s|$)|%s)"
                          % (selected, PLAIN_PREFIX % selected), body))


def values():
    return dict(argocd=dict(project="example", destination=dict(name="example-cluster")),
                cluster=dict(name="example-cluster"), tenantIsolation=dict(enabled=True),
                tenants=[dict(id="example", namespaces=["example-prod"], receivers=[
                    dict(name="prod", port=4320, namespaces=["example-prod"],
                         htpasswdSecret=dict(name="example-otlp", key="htpasswd"))]),
                    dict(id="other", namespaces=["other-prod"], port=4321,
                         htpasswdSecret=dict(name="other-otlp", key="htpasswd"))])


def gateway_config(chart, application):
    forwarded = application["spec"]["sources"][1]["helm"]["valuesObject"]
    result = subprocess.run(["helm", "template", "test", str(chart), "-f", "-"],
                            input=json.dumps(forwarded), capture_output=True, text=True, check=True)
    content = next((d["data"].get("config.alloy") for d in yaml.safe_load_all(result.stdout)
                    if d and d["kind"] == "ConfigMap" and d["metadata"]["name"] == "alloy-gateway"), None)
    if not (content or "").strip():
        raise AssertionError("rendered ConfigMap alloy-gateway has no config.alloy")
    return content


def render(chart, config):
    result = subprocess.run(["helm", "template", "test", str(chart), "-f", "-"],
                            input=json.dumps(config), capture_output=True, text=True, check=True)
    documents = list(yaml.safe_load_all(result.stdout))
    application = next(d for d in documents if d and d["metadata"]["name"] == "lgtm-alloy-gateway")
    return gateway_config(chart, application)


def without_comments(content):
    return "\n".join(line for line in content.splitlines()
                     if line.strip() and not line.lstrip().startswith("//"))


class LogDropTest(unittest.TestCase):
    def test_plain_prefixes(self):
        for levels in (("info",), ("info", "debug", "trace"), ("debug", "trace")):
            config = values()
            config["tenants"][0]["receivers"][0]["logDropLevels"] = list(levels)
            content = render(CHART, config)
            expression = next(json.loads(line.split("log_record = [", 1)[1][:-1])
                              for line in content.splitlines() if "severity_text" in line)
            cases = [(body, "", level.lower() in levels) for body, level in PLAIN_CASES]
            cases += [("2026-01-02 05:39:58 DEBUG a.b :: message", "WARN", False)]
            for body, severity, expected in cases:
                with self.subTest(levels=levels, body=body, severity=severity):
                    self.assertEqual(drops(body, severity, levels), expected)
                    self.assertEqual(eval(expression.replace("nil", "None"),
                                          {"__builtins__": {}},
                                          {"body": body, "severity_text": severity,
                                           "IsString": lambda value: isinstance(value, str),
                                           "IsMatch": lambda value, pattern: bool(re.search(pattern, value))}),
                                     expected)

    def test_samples(self):
        for body, severity, expected in [
            ('{"level":"INFO","message":"hello"}', "", True),
            ('{"level" : "iNfO"}', "", True),
            ("level=info message=hello", "", True),
            ('{"level":"WARN"}', "", False),
            ('{"level":"ERROR","message":"stack trace"}', "", False),
            ('{"level":"FATAL"}', "", False),
            ("ok", "", False), ("Caused by:", "", False), ("", "", False),
            ('{"level":""} level=info', "", False),
            ('{"level":"WARN"} level=info', "", False),
            ("level=information", "", False), (None, "", False),
            ('{"level":"INFO"}', "ERROR", False),
            ('{"level":"ERROR"}', "INFO", True),
            ("plain", "unknown", False),
            ('{"level":"INFO","message":"OutOfMemoryError"}', "", False),
            ("level=info StackOverflowError", "INFO", False),
        ]:
            with self.subTest(body=body, severity=severity):
                self.assertEqual(drops(body, severity), expected)

    def test_rendered_expression_and_lane_scope(self):
        config = values()
        before = render(CHART, config)
        lane = config["tenants"][0]["receivers"][0]
        lane.update(logDropLevels=["info"], logKeepPatterns=[KEEP])
        after = render(CHART, config)
        expression = next(line.split("log_record = [", 1)[1][:-1]
                          for line in after.splitlines() if "log_record = [" in line
                          and "severity_text" in line)
        self.assertEqual(json.loads(expression), condition())
        for body, expected in NESTED_CASES:
            with self.subTest(body=body):
                self.assertEqual(drops(body), expected)
                self.assertEqual(eval(json.loads(expression).replace("nil", "None"),
                                      {"__builtins__": {}},
                                      {"body": body, "severity_text": "",
                                       "IsString": lambda value: isinstance(value, str),
                                       "IsMatch": lambda value, pattern: bool(re.search(pattern, value))}),
                                 expected)
        self.assertIn("logs = [otelcol.processor.filter.log_drop_0.input]", after)
        self.assertNotIn("log_drop_1", after)
        self.assertEqual(before[before.index('otelcol.auth.basic "tenant_1"'):],
                         after[after.index('otelcol.auth.basic "tenant_1"'):])
        print("Rendered filter condition:", json.loads(expression))

    def test_default_output_matches_original_templates(self):
        config = values()
        base = os.environ.get("BASE_REF", "origin/master")
        with tempfile.TemporaryDirectory() as directory:
            original = Path(directory) / "chart"
            shutil.copytree(CHART, original)
            for name in ("_gateway.tpl", "_gateway-kubernetes.tpl"):
                source = subprocess.run(["git", "show", base + ":charts/lgtm-stack/templates/" + name],
                                        cwd=REPO, capture_output=True, text=True, check=True)
                (original / "templates" / name).write_text(source.stdout)
            expected = render(original, config)
            self.assertEqual(without_comments(render(CHART, config)), without_comments(expected))
            explicit = copy.deepcopy(config)
            explicit["tenants"][0]["receivers"][0].update(logDropLevels=[], logKeepPatterns=[])
            self.assertEqual(without_comments(render(CHART, explicit)), without_comments(expected))


if __name__ == "__main__":
    unittest.main()
