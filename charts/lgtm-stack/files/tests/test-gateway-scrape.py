#!/usr/bin/env python3
import argparse
import json
from pathlib import Path
import subprocess
import unittest

import yaml

CHART = Path(__file__).resolve().parents[2]
ALLOY_CHART = None
NAMESPACE = "monitoring"


def values(receivers: list = None) -> dict:
    tenant = dict(id="example", namespaces=["example-prod"])
    if receivers is None:
        tenant.update(port=4320, htpasswdSecret=dict(name="example-otlp", key="htpasswd"))
    else:
        tenant["receivers"] = receivers
    return dict(
        mode="applications",
        argocd=dict(project="example", destination=dict(name="example-cluster")),
        cluster=dict(name="example-cluster"),
        tenantIsolation=dict(enabled=True),
        tenants=[tenant])


def ecs_receiver() -> dict:
    return dict(name="ecs", mode="ecs", environment="prod", port=4321,
                htpasswdSecret=dict(name="example-ecs", key="htpasswd"),
                ecs=dict(accountId="123456789012",
                         clusterArn="arn:aws:ecs:us-east-1:123456789012:cluster/example",
                         serviceNames=["example-api"]))


def helm(args: list, config: dict) -> list:
    result = subprocess.run(["helm", "template", *args, "-f", "-"],
                            input=json.dumps(config), capture_output=True, text=True, timeout=120)
    if result.returncode:
        raise AssertionError(result.stderr)
    return [doc for doc in yaml.safe_load_all(result.stdout) if doc]


def component(apps: list, name: str) -> list:
    app = next(doc for doc in apps if doc["metadata"]["name"] == name)
    source = app["spec"]["sources"][0] if "sources" in app["spec"] else app["spec"]["source"]
    chart = [str(ALLOY_CHART)] if ALLOY_CHART else [
        source["chart"], "--repo", source["repoURL"], "--version", source["targetRevision"]]
    return helm([source["helm"]["releaseName"], *chart, "--namespace", NAMESPACE],
                source["helm"]["valuesObject"])


def kind(docs: list, name: str) -> list:
    return [doc for doc in docs if doc["kind"] == name]


def selects(monitor: dict, service: dict) -> bool:
    labels = service["metadata"]["labels"]
    ports = {port["name"] for port in service["spec"]["ports"]}
    return (monitor["metadata"]["namespace"] == service["metadata"]["namespace"]
            and monitor["spec"]["selector"]["matchLabels"].items() <= labels.items()
            and any(endpoint["port"] in ports for endpoint in monitor["spec"]["endpoints"]))


class GatewayScrapeTest(unittest.TestCase):
    def rendered(self, config: dict) -> tuple:
        apps = helm(["test", str(CHART)], config)
        return component(apps, "lgtm-alloy"), component(apps, "lgtm-alloy-gateway")

    def assert_scraped_once(self, config: dict) -> None:
        node, gateway = self.rendered(config)
        node_service, = kind(node, "Service")
        gateway_service, = kind(gateway, "Service")
        node_monitor, = kind(node, "ServiceMonitor")
        gateway_monitor, = kind(gateway, "ServiceMonitor")
        monitors = [node_monitor, gateway_monitor]
        self.assertEqual([m for m in monitors if selects(m, gateway_service)], [gateway_monitor])
        self.assertEqual([m for m in monitors if selects(m, node_service)], [node_monitor])

    def test_default_render(self) -> None:
        self.assert_scraped_once(values())

    def test_mixed_receivers(self) -> None:
        kubernetes = dict(name="prod", port=4320, namespaces=["example-prod"],
                          htpasswdSecret=dict(name="example-otlp", key="htpasswd"))
        self.assert_scraped_once(values([ecs_receiver(), kubernetes]))

    def test_ecs_only_render(self) -> None:
        _, gateway = self.rendered(values([ecs_receiver()]))
        self.assertEqual(kind(gateway, "ServiceMonitor"), [])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--alloy-chart", type=Path, help="local alloy chart, instead of the pinned repo")
    args, remaining = parser.parse_known_args()
    ALLOY_CHART = args.alloy_chart
    unittest.main(argv=[__file__] + remaining)
