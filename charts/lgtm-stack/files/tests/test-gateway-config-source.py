#!/usr/bin/env python3
import argparse
import copy
import json
from pathlib import Path
import subprocess
import unittest

import yaml

CHART = Path(__file__).resolve().parents[2]
BASE_CHART = None


def values() -> dict:
    return dict(
        mode="applications",
        argocd=dict(project="example", destination=dict(name="example-cluster")),
        cluster=dict(name="example-cluster"),
        tenantIsolation=dict(enabled=True),
        receiverDefaults=dict(prod=dict(logEnvironment="example-default")),
        tenants=[dict(id="example", namespaces=["example-prod"], receivers=[
            dict(name="prod", port=4320, namespaces=["example-prod"],
                 htpasswdSecret=dict(name="example-otlp", key="htpasswd")),
            dict(name="ecs", mode="ecs", environment="prod", port=4321,
                 htpasswdSecret=dict(name="example-ecs", key="htpasswd"),
                 ecs=dict(accountId="123456789012",
                          clusterArn="arn:aws:ecs:us-east-1:123456789012:cluster/example",
                          serviceNames=["example-api"]))]),
            dict(id="other", namespaces=["other-prod"], port=4322,
                 htpasswdSecret=dict(name="other-otlp", key="htpasswd"))])


def render(chart: Path, config: dict) -> subprocess.CompletedProcess:
    return subprocess.run(["helm", "template", "test", str(chart), "-f", "-"],
                          input=json.dumps(config), capture_output=True, text=True)


def documents(chart: Path, config: dict) -> list:
    result = render(chart, config)
    if result.returncode:
        raise AssertionError(result.stderr)
    return [doc for doc in yaml.safe_load_all(result.stdout) if doc]


def gateway(docs: list) -> dict:
    return next(doc for doc in docs if doc["metadata"]["name"] == "lgtm-alloy-gateway")


class GatewayConfigSourceTest(unittest.TestCase):
    def config_map(self, config: dict) -> tuple:
        apps = documents(CHART, config)
        app = gateway(apps)
        self.assertNotIn("source", app["spec"])
        sources = app["spec"]["sources"]
        self.assertEqual(len(sources), 2)
        forwarded = sources[1]["helm"]["valuesObject"]
        self.assertEqual(set(forwarded),
                         {"mode", "addon", "namespace", "tenants", "tenantIsolation"}
                         | ({"receiverDefaults"} if "receiverDefaults" in config else set()))
        self.assertEqual(forwarded["mode"], "addon")
        self.assertEqual(forwarded["addon"], "gatewayConfig")
        rendered = documents(CHART, forwarded)
        self.assertEqual(len(rendered), 1)
        cm = rendered[0]
        self.assertEqual(cm["kind"], "ConfigMap")
        self.assertEqual(cm["metadata"]["name"], "alloy-gateway")
        self.assertEqual(cm["metadata"]["namespace"], forwarded["namespace"])
        self.assertEqual(set(cm["data"]), {"config.alloy"})
        for other in apps:
            if other["kind"] == "Application" and other is not app:
                self.assertIn("source", other["spec"])
                self.assertNotIn("sources", other["spec"])
        self.assertFalse(any(doc["metadata"]["name"] == "lgtm-gateway-config" for doc in apps))
        return sources, cm["data"]["config.alloy"]

    def test_sources_and_receiver_round_trip(self) -> None:
        config = values()
        sources, content = self.config_map(config)
        self.assertTrue(content.strip())
        for index, port in enumerate((4320, 4321, 4322)):
            self.assertIn('otelcol.auth.basic "tenant_%d"' % index, content)
            self.assertIn(str(port), content)
        self.assertIn("example-default", content)
        self.assertIn("aws.ecs.task.arn", content)
        self.assertIn("example-api", content)
        self.assertEqual(sources[0]["helm"]["valuesObject"]["alloy"]["configMap"],
                         dict(create=False, name="alloy-gateway", key="config.alloy"))
        changed = copy.deepcopy(config)
        changed["tenants"][0]["receivers"][0]["logDropLevels"] = ["info"]
        changed_sources, changed_content = self.config_map(changed)
        self.assertEqual(sources[0]["helm"]["valuesObject"],
                         changed_sources[0]["helm"]["valuesObject"])
        self.assertNotEqual(content, changed_content)

    def test_self_source_revision(self) -> None:
        config = values()
        config["self"] = dict(repoURL="https://example.invalid/charts", chart="example-stack",
                              targetRevision="stale-version")
        sources, _ = self.config_map(config)
        metadata = yaml.safe_load((CHART / "Chart.yaml").read_text())
        self.assertEqual(sources[1]["targetRevision"], metadata["version"])
        self.assertEqual(sources[1]["repoURL"], config["self"]["repoURL"])
        self.assertEqual(sources[1]["chart"], "example-stack")
        self.assertNotIn("path", sources[1])
        config["self"]["path"] = "charts/example-stack"
        sources, _ = self.config_map(config)
        self.assertEqual(sources[1]["path"], "charts/example-stack")
        self.assertEqual(sources[1]["targetRevision"], "stale-version")
        self.assertNotIn("chart", sources[1])
        config["self"]["targetRevision"] = ""
        result = render(CHART, config)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("self.targetRevision is required with self.path", result.stderr)

    def test_config_map_override_rejected(self) -> None:
        for override in ({}, {"create": True}, {"content": "example"}):
            with self.subTest(override=override):
                config = values()
                config["components"] = dict(alloyGateway=dict(
                    values=dict(alloy=dict(configMap=override))))
                result = render(CHART, config)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("components.alloyGateway.values.alloy.configMap", result.stderr)

    def test_parent_validates_pipeline(self) -> None:
        config = values()
        config["tenants"][0]["receivers"][0]["logKeepPatterns"] = [42]
        result = render(CHART, config)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("logKeepPatterns", result.stderr)

    def test_without_receiver_defaults(self) -> None:
        config = values()
        del config["receiverDefaults"]
        self.config_map(config)

    def test_base_chart_byte_parity(self) -> None:
        if BASE_CHART is None:
            self.skipTest("--base-chart not supplied")
        for drop in (False, True):
            with self.subTest(drop=drop):
                config = values()
                if drop:
                    config["tenants"][0]["receivers"][0]["logDropLevels"] = ["info"]
                _, actual = self.config_map(config)
                original = documents(BASE_CHART, config)
                expected = gateway(original)["spec"]["source"]["helm"]["valuesObject"]
                self.assertEqual(actual, expected["alloy"]["configMap"]["content"])
                old_raw = render(BASE_CHART, config).stdout
                new_raw = render(CHART, config).stdout
                def other_apps(raw: str) -> dict:
                    return {doc["metadata"]["name"]: chunk for chunk in raw.split("---")
                            if chunk.strip() for doc in [yaml.safe_load(chunk)]
                            if doc and doc["kind"] == "Application"
                            and doc["metadata"]["name"] != "lgtm-alloy-gateway"}
                self.assertEqual(other_apps(old_raw), other_apps(new_raw))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-chart", type=Path)
    args, remaining = parser.parse_known_args()
    BASE_CHART = args.base_chart
    unittest.main(argv=[__file__] + remaining)
