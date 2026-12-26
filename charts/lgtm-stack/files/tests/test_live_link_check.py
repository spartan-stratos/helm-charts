#!/usr/bin/env python3
"""Offline contracts for the read-only live link checker."""

import contextlib
import copy
import importlib.util
import io
import itertools
import json
import pathlib
import shutil
import subprocess
import threading
import unittest
import urllib.parse
from unittest import mock


HERE = pathlib.Path(__file__).parent
SPEC = importlib.util.spec_from_file_location("live_link_check", HERE / "live-link-check.py")
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)
FIXTURE = json.loads((HERE / "live-link-fixtures.json").read_text())


class LiveLinkCheckTest(unittest.TestCase):
    def setUp(self):
        ports = mock.patch.object(CHECK, "FORWARD_PORTS", set())
        ports.start()
        self.addCleanup(ports.stop)
        self.sample = copy.deepcopy(FIXTURE["sample"])
        self.url = "https://grafana.example.com/explore?" + urllib.parse.urlencode({"orgId": "9", "panes": json.dumps(FIXTURE["tracePane"])})
        self.rows = [{"sample": 0, "title": "Latency", "titleLink": self.url, "text": "<" + self.url + "|Traces>"}]
        self.output = []
        self.configmaps = []

    def evaluate(self, query, dashboards=()):
        return CHECK.evaluate([self.sample], self.rows, dashboards, query, 1700001000, self.output.append)

    def test_real_trace_without_namespace_data_fails(self):
        calls = []
        def query(org, uid, item, start, end):
            calls.append((org, uid, item["query"], start, end))
            return CHECK.nonempty({"traces": []}, "tempo")
        self.assertEqual(self.evaluate(query), 1)
        self.assertEqual(calls[0], ("9", "tempo", '{ resource.k8s.namespace.name = "empty" }', 1700000000, 1700000900))
        self.assertTrue(all(json.loads(row)["verdict"] == "FAIL" for row in self.output))

    def test_empty_synthetic_is_unproven(self):
        self.sample["synthetic"] = True
        self.assertEqual(self.evaluate(lambda *args: False), 0)
        self.assertEqual(json.loads(self.output[0])["verdict"], "UNPROVEN")

    def test_query_error_is_fail_even_for_synthetic(self):
        self.sample["synthetic"] = True
        def query(*args):
            raise ValueError("query rejected")
        self.assertEqual(self.evaluate(query), 1)

    def test_nonempty_trace_passes(self):
        self.assertEqual(self.evaluate(lambda *args: CHECK.nonempty({"traces": [{"traceID": "123"}]}, "tempo")), 0)

    def test_zero_links_is_exit_two(self):
        self.rows = []
        self.assertEqual(self.evaluate(lambda *args: True), 2)

    def test_nonquery_links_do_not_pass_vacuously(self):
        self.rows[0]["titleLink"] = "https://grafana.example.com/alerting/list"
        self.rows[0]["text"] = "<https://grafana.example.com/alerting/silence/new|Silence>"
        self.assertEqual(self.evaluate(lambda *args: True), 2)

    def test_dashboard_absent_from_config_is_unproven(self):
        self.rows[0].update(titleLink="https://grafana.example.com/d/example/view", text="")
        self.assertEqual(self.evaluate(lambda *args: True), 0)
        row = json.loads(self.output[-1])
        self.assertEqual((row["verdict"], row["reason"], row["dashboard"]), ("UNPROVEN", "dashboard-not-in-config", "example"))
        self.assertEqual(self.evaluate(lambda *args: True, {"example"}), 0)
        self.assertEqual(json.loads(self.output[-1])["verdict"], "PASS")

    def test_prometheus_without_datasource_config_uses_discovered_service(self):
        services = {("metrics", "prom"), ("metrics", "prom-label-proxy-example")}
        def resolve(org, tenants, known=services):
            return CHECK.resolve(org, "prometheus", [], tenants, known, ("metrics", "prom"))
        self.assertEqual(resolve("1", {}), ("prometheus", ("metrics", "prom", 9090), "", {}))
        self.assertEqual(resolve("9", {"9": "example"}), ("prometheus", ("metrics", "prom-label-proxy-example", 8080), "", {}))
        with self.assertRaisesRegex(CHECK.LinkError, "unknown-datasource-backend"):
            resolve("9", {"9": "example"}, {("metrics", "prom")})
        with self.assertRaisesRegex(CHECK.LinkError, "unknown-org-tenant"):
            resolve("5", {})

    def test_query_error_reports_http_status_without_body(self):
        def search(params):
            raise CHECK.urllib.error.HTTPError("http://127.0.0.1", 422, "private body", {}, io.BytesIO(b"private body"))
        status, _, _, err = self.run_main(self.rows, search=search)
        row = json.loads(self.stdout.splitlines()[0])
        self.assertEqual((status, row["reason"], row["status"]), (1, "query-error", 422))
        self.assertNotIn("private body", self.stdout + err)

    def test_empty_panes_fail(self):
        self.rows[0].update(titleLink="https://grafana.example.com/explore?orgId=9&panes=%7B%7D", text="")
        self.assertEqual(self.evaluate(lambda *args: True), 1)

    def test_error_in_secondary_query_cannot_hide_behind_data(self):
        pane = copy.deepcopy(FIXTURE["tracePane"])
        pane["a"]["queries"].append({"datasource": {"uid": "broken"}, "query": "{}"})
        self.rows[0].update(titleLink="https://grafana.example.com/explore?" + urllib.parse.urlencode({"orgId": "9", "panes": json.dumps(pane)}), text="")
        def query(org, uid, *args):
            if uid == "broken":
                raise ValueError("error")
            return True
        self.assertEqual(self.evaluate(query), 1)

    def test_history_and_missing_rule_sample(self):
        history = [{"metric": {"__name__": "ALERTS", "alertstate": "firing", "alertname": "LatencyHigh", "severity": "warning", "namespace": "example"}, "values": [[100, "1"], [160, "1"]]}]
        samples = CHECK.collect([], history, FIXTURE["ruleGroups"], 200)
        self.assertEqual(len(samples), 1)
        self.assertFalse(samples[0]["synthetic"])
        self.assertEqual(samples[0]["data"]["alerts"][0]["annotations"], {"trace_query": "{ }"})
        self.assertNotIn("__name__", samples[0]["data"]["commonLabels"])
        synthetic = CHECK.collect([], [], FIXTURE["ruleGroups"], 200)
        self.assertEqual(len(synthetic), 1)
        self.assertTrue(synthetic[0]["synthetic"])

    def test_relative_time_and_backend_shapes(self):
        self.assertEqual(CHECK.timestamp("now-1h", 7200), 3600)
        self.assertTrue(CHECK.nonempty({"data": {"result": [{"values": [[1, "0"]]}]}}, "prometheus"))
        self.assertFalse(CHECK.nonempty({"data": {"result": []}}, "loki"))

    def test_org_tenant_lookup_ignores_namespace_and_conflicting_orgs(self):
        lookup = ('{{ $nsOrg := "" }}{{ if eq .Labels.namespace "example" }}{{ $nsOrg = "7" }}{{ end }}'
                  '{{ if eq .Labels.tenant "example" }}{{ $org = "9" }}{{ end }}'
                  '{{ if eq .Labels.tenant "one" }}{{ $org = "8" }}{{ end }}{{ if eq .Labels.tenant "two" }}{{ $org = "8" }}{{ end }}')
        self.assertEqual(CHECK.org_tenants([lookup]), {"9": "example"})

    def test_resolve_platform_and_tenant_backends(self):
        datasources, services = FIXTURE["datasources"], {("monitoring", "tempo"), ("monitoring", "prometheus"), ("monitoring", "prom-label-proxy-example")}
        def resolve(org, uid):
            return CHECK.resolve(org, uid, datasources, {"9": "example"}, services)
        self.assertEqual(resolve("1", "tempo"), ("tempo", ("monitoring", "tempo", 3200), "", {"X-Scope-OrgID": "platform"}))
        self.assertEqual(resolve("9", "tempo")[3], {"X-Scope-OrgID": "example"})
        self.assertEqual(resolve("9", "prometheus")[1], ("monitoring", "prom-label-proxy-example", 8080))
        for org, uid, reason in (("5", "tempo", "unknown-org-tenant"), ("9", "other", "unknown-datasource")):
            with self.assertRaisesRegex(CHECK.LinkError, reason):
                resolve(org, uid)

    def test_unknown_org_fails_with_reason_even_for_synthetic(self):
        self.sample["synthetic"] = True
        def query(org, uid, *args):
            return CHECK.resolve(org, uid, FIXTURE["datasources"], {}, set())
        self.assertEqual(self.evaluate(query), 1)
        self.assertEqual(json.loads(self.output[0])["reason"], "unknown-org-tenant")

    def run_main(self, rows, options=(), search=None, datasources=None, rulers=(), ruler_failure=None,
                 ruler_read=None, forward_open=None):
        calls, requests, self.params = [], [], []
        ruler_ports, self.processes = {}, []
        ports = itertools.count(4000)
        ruler_indexes = {"pod/thanos-ruler-" + ruler["metadata"]["name"] + "-0": index
                         for index, ruler in enumerate(rulers, 1)}
        def service(name, port):
            return {"metadata": {"namespace": "monitoring", "name": name}, "spec": {"ports": [{"port": port}]}}
        kube = {
            "thanosrulers.monitoring.coreos.com": list(rulers),
            "services": [service("alertmanager", 9093), service("prometheus", 9090), service("tempo", 3200), service("loki", 3100)],
            "configmaps": [{"metadata": {"namespace": "monitoring", "labels": {"grafana_datasource": "1"}}, "data": {"tempo.yaml": "datasources: []"}}, *self.configmaps],
        }
        def command(args, payload=None, cwd=None):
            calls.append(args)
            if args[0] == "kubectl":
                return json.dumps({"items": kube[args[args.index("get") + 1]]})
            self.payload = json.loads(payload)
            return json.dumps({"rendered": rows, "datasources": datasources or FIXTURE["datasources"], "templateErrors": [],
                               "templates": ['{{ if eq .Labels.tenant "example" }}{{ $org = "9" }}{{ end }}']})
        def popen(args, **kwargs):
            calls.append(args)
            process = mock.Mock(**{"poll.return_value": None})
            if forward_open:
                forward_open(args)
            self.processes.append(process)
            if "10902" in args[args.index("port-forward") + 2]:
                target = args[args.index("port-forward") + 1]
                local = args[args.index("port-forward") + 2].split(":")[0]
                ruler_ports[local] = ruler_indexes[target]
                if ruler_failure == "forward":
                    self.processes.remove(process)
                    raise OSError("unavailable")
            return process
        def request(base, path, params=None, headers=None, timeout=60):
            requests.append((path, headers))
            self.params.append((path, params))
            if path == "/api/v1/rules":
                self.assertEqual(params, {"type": "alert"})
                index = ruler_ports.get(str(urllib.parse.urlparse(base).port))
                if index is not None:
                    if ruler_read:
                        ruler_read(index)
                    if ruler_failure == "request":
                        raise OSError("unavailable")
                    groups = copy.deepcopy(FIXTURE["ruleGroups"])
                    groups[0]["rules"][0]["name"] = "RulerAlert" + str(index)
                    return {"data": {"groups": groups}}
            if path == "/api/search" and search:
                return search(params)
            return {"/api/v2/alerts": [], "/api/v2/status": {"config": {"original": ""}},
                    "/api/v1/query_range": {"data": {"result": []}}, "/api/v1/rules": {"data": {"groups": copy.deepcopy(FIXTURE["ruleGroups"])}},
                    "/api/search": {"traces": [{"traceID": "1"}]}}[path]
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(CHECK, "command", command), mock.patch.object(CHECK, "request", request), \
                mock.patch.object(CHECK.subprocess, "Popen", popen), mock.patch.object(CHECK.socket, "create_connection"), \
                mock.patch.object(CHECK.socket, "socket") as sock, \
                mock.patch.object(CHECK.sys, "argv", ["check", "example", *options]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            sock.return_value.__enter__.return_value.getsockname.side_effect = lambda: ("127.0.0.1", next(ports))
            status = CHECK.main()
        self.stdout = out.getvalue()
        for process in self.processes:
            process.terminate.assert_called_once()
        return status, calls, requests, err.getvalue()

    def test_quiet_window_lookback_and_failures(self):
        cases = [
            ("loki", False, False, True, None, 0, "UNPROVEN", "quiet-window", [900, 21600]),
            ("loki", False, False, False, None, 1, "FAIL", "empty-result", [900, 21600, 86400]),
            ("tempo", False, False, True, None, 1, "FAIL", "empty-result", [900]),
            ("prometheus", False, False, True, None, 1, "FAIL", "empty-result", [900]),
            ("loki", True, False, True, None, 0, "UNPROVEN", "empty-result", [900]),
            ("loki", False, True, True, None, 0, "PASS", None, [900]),
            ("loki", False, False, False, TimeoutError(), 1, "FAIL", "empty-result", [900, 21600]),
            ("loki", False, False, False, CHECK.urllib.error.URLError(TimeoutError()), 1, "FAIL", "empty-result", [900, 21600]),
            ("loki", False, False, False, CHECK.urllib.error.HTTPError("http://localhost", 500, "private", {}, None), 1, "FAIL", "empty-result", [900, 21600]),
            ("loki", False, False, False, CHECK.urllib.error.URLError(ConnectionRefusedError()), 2, None, None, [900, 21600]),
        ]
        for kind, synthetic, initial, recent, error, expected, verdict, reason, windows in cases:
            with self.subTest(kind=kind, synthetic=synthetic, initial=initial, recent=recent, error=error):
                pane = copy.deepcopy(FIXTURE["tracePane"])
                pane["a"]["datasource"] = kind
                pane["a"]["queries"] = [{"datasource": {"uid": kind}, "expr": '{service="api"}'}]
                pane["a"]["queries"].append({"hide": True, "datasource": {"uid": "broken"}, "expr": "hidden"})
                url = "https://grafana.example.com/explore?" + urllib.parse.urlencode({"orgId": "1", "panes": json.dumps(pane)})
                rows = [{"sample": 0, "titleLink": url, "text": "<" + url + "|Logs>"}] * 2
                sample = copy.deepcopy(self.sample)
                sample["synthetic"] = synthetic
                sample["data"]["alerts"] = [{"startsAt": CHECK.iso(1700000000), "endsAt": CHECK.iso(1700000900)}]
                datasources = [*FIXTURE["datasources"], {"org": "1", "uid": "loki", "type": "loki",
                               "url": "http://loki.monitoring:3100", "tenant": "platform", "namespace": "monitoring"}]
                seen = []
                def search(base, backend, prefix, headers, expression, start, end):
                    seen.append(round(end - start))
                    self.assertEqual((backend, expression), (kind, '{service="api"}'))
                    if len(seen) > 1 and error is not None:
                        raise error
                    return initial if len(seen) == 1 else recent
                with mock.patch.object(CHECK, "collect", return_value=[sample]), \
                        mock.patch.object(CHECK, "search", side_effect=search) as searched:
                    status, calls, _, err = self.run_main(rows, datasources=datasources)
                self.assertEqual(status, expected)
                self.assertEqual(seen, windows)
                self.assertEqual(searched.call_count, len(windows))
                if expected == 2:
                    self.assertIn("UNREADABLE: stage=links error=SourceError", err)
                else:
                    for row in map(json.loads, self.stdout.splitlines()):
                        self.assertEqual((row["verdict"], row.get("reason")), (verdict, reason))
                        if verdict == "UNPROVEN":
                            self.assertNotIn("query", row)
                self.assertEqual(sum("service/loki" in call for call in calls), int(kind == "loki"))

    def test_forward_waits_with_a_wall_clock_deadline(self):
        for local, (listening, exited) in enumerate(((30, None), (None, None), (None, 2)), 4000):
            with self.subTest(listening=listening, exited=exited):
                clock = [0.0]
                process = mock.Mock()
                process.poll.side_effect = lambda: 1 if exited is not None and clock[0] >= exited else None
                def sleep(seconds):
                    self.assertEqual(seconds, 0.1)
                    clock[0] += seconds
                def connect(address, timeout):
                    self.assertEqual(timeout, 0.1)
                    if listening is not None and clock[0] >= listening:
                        return mock.MagicMock()
                    clock[0] += timeout
                    raise OSError()
                with mock.patch.object(CHECK.time, "monotonic", side_effect=lambda: clock[0]), \
                        mock.patch.object(CHECK.time, "sleep", side_effect=sleep), \
                        mock.patch.object(CHECK.subprocess, "Popen", return_value=process), \
                        mock.patch.object(CHECK.socket, "socket") as sock, \
                        mock.patch.object(CHECK.socket, "create_connection", side_effect=connect):
                    sock.return_value.__enter__.return_value.getsockname.return_value = ("127.0.0.1", local)
                    cluster = CHECK.Cluster("example")
                    with cluster.stack:
                        if listening is not None:
                            self.assertEqual(cluster.forward("monitoring", "tempo", 3200), f"http://127.0.0.1:{local}")
                        else:
                            with self.assertRaisesRegex(CHECK.SourceError, "^port-forward unavailable$"):
                                cluster.forward("monitoring", "tempo", 3200)
                self.assertAlmostEqual(clock[0], listening if listening is not None else exited if exited is not None else 60, delta=0.21)
                process.terminate.assert_called_once()

    def test_concurrent_forwards_retry_duplicate_local_ports(self):
        overlap = threading.Barrier(2, timeout=2)
        processes = []
        def popen(args, **kwargs):
            process = mock.Mock(**{"poll.return_value": None})
            processes.append(process)
            overlap.wait()
            return process
        with mock.patch.object(CHECK.subprocess, "Popen", side_effect=popen) as opened, \
                mock.patch.object(CHECK.socket, "socket") as sock, \
                mock.patch.object(CHECK.socket, "create_connection"), \
                CHECK.concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            sock.return_value.__enter__.return_value.getsockname.side_effect = [
                ("127.0.0.1", 4000), ("127.0.0.1", 4000), ("127.0.0.1", 4001)]
            clusters = [CHECK.Cluster("example"), CHECK.Cluster("example")]
            with contextlib.ExitStack() as stack:
                for cluster in clusters:
                    stack.enter_context(cluster.stack)
                futures = [pool.submit(cluster.forward, "monitoring", "tempo", 3200) for cluster in clusters]
                self.assertCountEqual([future.result(timeout=3) for future in futures],
                                      ["http://127.0.0.1:4000", "http://127.0.0.1:4001"])
            self.assertCountEqual([call.args[0][7] for call in opened.call_args_list], ["4000:3200", "4001:3200"])
            self.assertEqual(sock.return_value.__enter__.return_value.getsockname.call_count, 3)
        for process in processes:
            process.terminate.assert_called_once()

    def test_forward_rejects_process_exited_after_connection(self):
        process = mock.Mock()
        process.poll.side_effect = [None, 1]
        with mock.patch.object(CHECK.subprocess, "Popen", return_value=process), \
                mock.patch.object(CHECK.socket, "socket") as sock, \
                mock.patch.object(CHECK.socket, "create_connection") as connect:
            sock.return_value.__enter__.return_value.getsockname.return_value = ("127.0.0.1", 4000)
            cluster = CHECK.Cluster("example")
            with cluster.stack, self.assertRaisesRegex(CHECK.SourceError, "^port-forward unavailable$"):
                cluster.forward("monitoring", "tempo", 3200)
            connect.assert_called_once_with(("127.0.0.1", 4000), timeout=0.1)
        process.terminate.assert_called_once()

    def test_no_kubectl_call_asks_for_a_secret(self):
        status, calls, requests, _ = self.run_main(self.rows)
        self.assertEqual(status, 0)
        kubectl = [args for args in calls if args[0] == "kubectl"]
        self.assertTrue(any("port-forward" in args and "service/tempo" in args for args in kubectl))
        self.assertFalse([args for args in kubectl if any("secret" in str(arg).lower() for arg in args)])
        self.assertIn(("/api/search", {"X-Scope-OrgID": "example"}), requests)
        self.assertFalse([h for _, h in requests if h and "Authorization" in h])

    def test_exit_two_names_stage_and_exception_class_only(self):
        status, _, _, err = self.run_main([])
        self.assertEqual((status, err.splitlines()[-1]), (2, "UNREADABLE: stage=links error=NoLinksChecked"))
        with mock.patch.object(CHECK, "command", side_effect=ValueError("private body")), \
                mock.patch.object(CHECK.sys, "argv", ["check", "example"]), \
                contextlib.redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(CHECK.main(), 2)
        self.assertEqual(stderr.getvalue().splitlines()[-1], "UNREADABLE: stage=services error=ValueError")
        self.assertNotIn("private body", stderr.getvalue())

    def test_exact_kubectl_argv(self):
        rulers = [{"metadata": {"namespace": "rules", "name": "one"}}, {"metadata": {"namespace": "other", "name": "two"}}]
        _, calls, _, _ = self.run_main(self.rows, rulers=rulers)
        kubectl = ["kubectl", "--context", "example"]
        actual = [list(args) for args in calls if args[0] == "kubectl"]
        ports = {args[6]: args[7].split(":")[0] for args in actual if "port-forward" in args}
        self.assertEqual(len(set(ports.values())), 5)
        self.assertTrue(all(port.isdecimal() for port in ports.values()))
        def forward(name, port):
            target = "service/" + name
            return kubectl + ["-n", "monitoring", "port-forward", target, f"{ports[target]}:{port}", "--address", "127.0.0.1"]
        self.assertEqual(actual[:5], [
            kubectl + ["get", "services", "-A", "-o", "json"], forward("alertmanager", 9093), forward("prometheus", 9090),
            kubectl + ["get", "configmaps", "-A", "-o", "json"],
            kubectl + ["get", "thanosrulers.monitoring.coreos.com", "-A", "-o", "json"]])
        self.assertCountEqual(actual[5:7], [
            kubectl + ["-n", "rules", "port-forward", "pod/thanos-ruler-one-0", ports["pod/thanos-ruler-one-0"] + ":10902", "--address", "127.0.0.1"],
            kubectl + ["-n", "other", "port-forward", "pod/thanos-ruler-two-0", ports["pod/thanos-ruler-two-0"] + ":10902", "--address", "127.0.0.1"]])
        self.assertEqual(actual[7:], [forward("tempo", 3200)])
        with mock.patch.object(CHECK, "command", return_value="{}") as command:
            CHECK.Cluster("example").get("configmaps", "monitoring")
        command.assert_called_once_with(kubectl + ["get", "configmaps", "-n", "monitoring", "-o", "json"])

    def test_ruler_rules_receive_synthetic_samples_with_prometheus_rules(self):
        rulers = [{"metadata": {"namespace": "rules", "name": name}} for name in ("one", "two")]
        status, _, _, err = self.run_main(self.rows, rulers=rulers)
        self.assertEqual(status, 0)
        samples = self.payload["samples"]
        self.assertEqual({sample["data"]["commonLabels"]["alertname"] for sample in samples},
                         {FIXTURE["ruleGroups"][0]["rules"][0]["name"], "RulerAlert1", "RulerAlert2"})
        self.assertTrue(all(sample["synthetic"] for sample in samples))
        self.assertIn("rulers read=2", err)

    def test_unreadable_ruler_is_exit_two(self):
        rulers = [{"metadata": {"namespace": "rules", "name": "one"}}]
        for failure in ("forward", "request"):
            with self.subTest(failure=failure):
                status, _, _, err = self.run_main(self.rows, rulers=rulers, ruler_failure=failure)
                self.assertEqual((status, self.stdout), (2, ""))
                self.assertEqual(err.splitlines()[-1], "UNREADABLE: stage=ruler-rules error=OSError")

    def test_no_rulers_preserves_prometheus_samples(self):
        status, calls, _, err = self.run_main(self.rows)
        self.assertEqual(status, 0)
        self.assertEqual(len(self.payload["samples"]), 1)
        self.assertTrue(self.payload["samples"][0]["synthetic"])
        self.assertFalse(any("pod/thanos-ruler-" in str(call) for call in calls))
        self.assertIn("rulers read=0", err)

    def test_rulers_overlap_and_keep_list_order(self):
        rulers = [{"metadata": {"namespace": "rules", "name": name}} for name in ("one", "two")]
        overlap = threading.Barrier(2, timeout=2)
        later_done = threading.Event()
        completed = []
        original_forward = CHECK.Cluster.forward
        def forward(cluster, namespace, name, port, **kwargs):
            base = original_forward(cluster, namespace, name, port, **kwargs)
            if name == "thanos-ruler-two-0":
                cluster.stack.callback(later_done.set)
            return base
        def read(index):
            overlap.wait()
            if index == 1:
                self.assertTrue(later_done.wait(2))
            completed.append(index)
        with mock.patch.object(CHECK.Cluster, "forward", forward):
            status, _, _, _ = self.run_main(self.rows, rulers=rulers, ruler_read=read)
        self.assertEqual(status, 0)
        self.assertEqual(completed, [2, 1])
        self.assertEqual([sample["data"]["commonLabels"]["alertname"] for sample in self.payload["samples"]],
                         [FIXTURE["ruleGroups"][0]["rules"][0]["name"], "RulerAlert1", "RulerAlert2"])

    def test_one_unreadable_ruler_cleans_up_every_forward(self):
        rulers = [{"metadata": {"namespace": "rules", "name": name}} for name in ("one", "two", "three")]
        overlap = threading.Barrier(3, timeout=2)
        def read(index):
            overlap.wait()
            if index == 2:
                raise OSError("unavailable")
        status, _, _, err = self.run_main(self.rows, rulers=rulers, ruler_read=read)
        self.assertEqual((status, self.stdout), (2, ""))
        self.assertEqual(err.splitlines()[-1], "UNREADABLE: stage=ruler-rules error=OSError")
        self.assertEqual(len(self.processes), 5)

    def test_query_forwards_overlap_and_deduplicate_targets(self):
        pane = copy.deepcopy(FIXTURE["tracePane"])
        pane["a"]["queries"].append({"datasource": {"uid": "loki"}, "expr": "{}"})
        url = "https://grafana.example.com/explore?" + urllib.parse.urlencode({"orgId": "1", "panes": json.dumps(pane)})
        rows = [{"sample": 0, "titleLink": url, "text": "<" + url + "|Logs>"}] * 2
        datasources = [*FIXTURE["datasources"], {"org": "1", "uid": "loki", "type": "loki",
                       "url": "http://loki.monitoring:3100", "tenant": "platform", "namespace": "monitoring"}]
        for failing in (False, True):
            with self.subTest(failing=failing):
                overlap = threading.Barrier(2, timeout=2)
                def forward(args):
                    target = args[args.index("port-forward") + 1]
                    if target in ("service/tempo", "service/loki"):
                        overlap.wait()
                        if failing and target == "service/loki":
                            raise OSError("unavailable")
                with mock.patch.object(CHECK, "probe", return_value=True):
                    status, calls, _, err = self.run_main(rows, datasources=datasources, forward_open=forward)
                self.assertEqual(status, 2 if failing else 0)
                for target in ("service/tempo", "service/loki"):
                    self.assertEqual(sum(target in call for call in calls), 1)
                if failing:
                    self.assertEqual(self.stdout, "")
                    self.assertEqual(err.splitlines()[-1], "UNREADABLE: stage=query-forwards error=OSError")

    def test_no_telemetry_empty_real_sample_is_unproven_but_errors_fail(self):
        for alertname in ("TenantNoTelemetry", "OtherAlert"):
            for result in (False, True, ValueError("rejected")):
                with self.subTest(alertname=alertname, result=result):
                    sample = copy.deepcopy(self.sample)
                    sample["synthetic"] = False
                    sample["data"]["commonLabels"]["alertname"] = alertname
                    def probe(*args):
                        if isinstance(result, Exception):
                            raise result
                        return result
                    with mock.patch.object(CHECK, "collect", return_value=[sample]), \
                            mock.patch.object(CHECK, "probe", side_effect=probe):
                        status, _, _, _ = self.run_main(self.rows)
                    expected = ((1, "FAIL", "query-error") if isinstance(result, Exception) else
                                (0, "PASS", None) if result else
                                (0, "UNPROVEN", "no-telemetry-alert") if alertname == "TenantNoTelemetry" else
                                (1, "FAIL", "empty-result"))
                    for row in map(json.loads, self.stdout.splitlines()):
                        self.assertEqual((status, row["verdict"], row.get("reason")), expected)
        self.sample["data"]["commonLabels"]["alertname"] = "TenantNoTelemetry"
        self.rows[0].update(titleLink="https://grafana.example.com/explore?orgId=9&panes=%7B%7D", text="")
        self.assertEqual(self.evaluate(lambda *args: False), 1)
        self.assertEqual(json.loads(self.output[-1])["reason"], "invalid-link")
        self.sample["templateError"] = True
        self.assertEqual(self.evaluate(lambda *args: False), 1)
        self.assertEqual(json.loads(self.output[-1])["reason"], "annotation-template")

    def test_history_window_flag(self):
        for options, days in (((), 1), (("--days", "3"), 3)):
            _, _, _, err = self.run_main(self.rows, options)
            params = dict(self.params)["/api/v1/query_range"]
            self.assertAlmostEqual(params["end"] - params["start"], days * 86400, places=2)
            self.assertIn("samples found=0 kept=0 synthetic=1", err)
            self.assertIn("stage=queries elapsed=", err)
        with mock.patch.object(CHECK.sys, "argv", ["check", "example", "--days", "8"]), \
                contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as exit_:
            CHECK.main()
        self.assertEqual(exit_.exception.code, 2)

    def test_identical_queries_run_once(self):
        status, _, requests, _ = self.run_main(self.rows * 3)
        self.assertEqual(status, 0)
        self.assertEqual([path for path, _ in requests].count("/api/search"), 1)

    def test_query_timeout_retry_results(self):
        cases = [(True, 0, None), (TimeoutError(), 1, "query-timeout"),
                 (CHECK.urllib.error.URLError(ConnectionRefusedError()), 2, None)]
        for retry, expected, reason in cases:
            with self.subTest(retry=retry):
                threads = []
                def search(params):
                    threads.append(threading.current_thread())
                    if len(threads) == 1:
                        raise TimeoutError()
                    if isinstance(retry, Exception):
                        raise retry
                    return {"traces": [{"traceID": "1"}]}
                status, _, _, err = self.run_main(self.rows * 3, search=search)
                self.assertEqual(status, expected)
                self.assertEqual(len(threads), 2)
                self.assertIsNot(threads[0], threading.main_thread())
                self.assertIs(threads[1], threading.main_thread())
                self.assertIn("queries retries=1", err)
                if expected == 2:
                    self.assertEqual(self.stdout, "")
                    self.assertIn("UNREADABLE: stage=queries error=SourceError", err)
                else:
                    rows = list(map(json.loads, self.stdout.splitlines()))
                    self.assertGreater(len(rows), 1)
                    for row in rows:
                        self.assertEqual(row["verdict"], "PASS" if expected == 0 else "FAIL")
                        self.assertEqual(row.get("reason"), reason)

    def test_query_timeout_retries_stop_after_three_timeouts(self):
        rows, calls, retries = [], [], []
        for index in range(5):
            pane = copy.deepcopy(FIXTURE["tracePane"])
            pane["a"]["queries"][0]["query"] = "query" + str(index)
            url = "https://grafana.example.com/explore?" + urllib.parse.urlencode({"orgId": "9", "panes": json.dumps(pane)})
            rows.append({"sample": 0, "titleLink": "https://grafana.example.com/alerting/list",
                         "text": "<" + url + "|Query" + str(index) + ">"})
        def search(params):
            calls.append(params["q"])
            if threading.current_thread() is threading.main_thread():
                self.assertEqual(len(calls) - len(retries), 6)
                retries.append(params["q"])
            raise TimeoutError()
        status, _, _, err = self.run_main(rows, search=search)
        self.assertEqual(status, 1)
        self.assertEqual(len(calls), 8)
        self.assertEqual(retries, ["query0", "query1", "query2"])
        self.assertIn("queries retries=3", err)
        output = list(map(json.loads, self.stdout.splitlines()))
        self.assertEqual(len(output), 5)
        self.assertTrue(all((row["verdict"], row["reason"]) == ("FAIL", "query-timeout") for row in output))

    def test_other_query_errors_are_not_retried(self):
        calls = []
        def search(params):
            calls.append(params)
            raise ValueError("query rejected")
        status, _, _, err = self.run_main(self.rows, search=search)
        self.assertEqual(status, 1)
        self.assertEqual(len(calls), 1)
        self.assertNotIn("queries retries=", err)
        self.assertTrue(all(json.loads(row)["verdict"] == "FAIL" for row in self.stdout.splitlines()))

    def test_newest_real_sample_per_alert_shape(self):
        def sample(end, synthetic=False, **labels):
            alert = {"startsAt": CHECK.iso(1), "endsAt": CHECK.iso(end)}
            return {"synthetic": synthetic, "data": {"alerts": [alert], "commonLabels": dict({"alertname": "a"}, **labels)}}
        old, new = sample(10, pod="one"), sample(20, pod="two")
        other_names, service, synthetic = sample(5), sample(5, pod="x", service="s"), sample(1, True)
        self.assertEqual(CHECK.newest([old, new, other_names, service, synthetic, old]), [new, other_names, service, synthetic])

    def test_long_window_tries_newest_six_hours_first(self):
        for recent, windows in ((True, [21600]), (False, [21600, 86400])):
            seen = []
            def request(base, path, params=None, headers=None, timeout=60):
                self.assertEqual(timeout, 20)
                seen.append(params["end"] - params["start"])
                return {"traces": [1] if recent else []}
            with mock.patch.object(CHECK, "request", request):
                self.assertEqual(CHECK.probe("", "tempo", "", {}, "{}", 0, 86400), recent)
            self.assertEqual(seen, windows)

    def test_timeout_is_its_own_failure_and_fail_names_the_query(self):
        for error in (TimeoutError(), CHECK.urllib.request.URLError(TimeoutError())):
            def search(params):
                raise error
            status, _, _, _ = self.run_main(self.rows, search=search)
            row = json.loads(self.stdout.splitlines()[0])
            self.assertEqual((status, row["verdict"], row["reason"]), (1, "FAIL", "query-timeout"))
            self.assertEqual(row["query"], FIXTURE["tracePane"]["a"]["queries"][0]["query"])

    def test_lost_port_forward_is_unreadable_not_a_link_failure(self):
        def search(params):
            raise CHECK.urllib.request.URLError(ConnectionRefusedError())
        status, _, _, err = self.run_main(self.rows, search=search)
        self.assertEqual((status, self.stdout), (2, ""))
        self.assertEqual(err.splitlines()[-1], "UNREADABLE: stage=queries error=SourceError")

    def test_only_firing_alerts_become_history_samples(self):
        self.run_main(self.rows)
        self.assertEqual(dict(self.params)["/api/v1/query_range"]["query"], 'max_over_time(ALERTS{alertstate="firing"}[1m])')
        pending = [{"metric": {"alertname": "LatencyHigh", "alertstate": "pending"}, "values": [[100, "1"]]}]
        self.assertEqual([s["synthetic"] for s in CHECK.collect([], pending, FIXTURE["ruleGroups"], 200)], [True])

    def test_history_window_starts_at_the_latest_firing(self):
        series = [{"metric": {"alertname": "LatencyHigh"}, "values": [[100, "1"], [160, "1"], [400, "1"], [490, "1"]]}]
        sample = CHECK.collect([], series, [], 1000)[0]
        self.assertEqual(sample["data"]["alerts"][0]["startsAt"], CHECK.iso(400))
        self.assertEqual(sample["data"]["alerts"][0]["endsAt"], CHECK.iso(490))

    def test_firing_gap_follows_the_rule_group_interval(self):
        groups = [dict(FIXTURE["ruleGroups"][0], interval=120)]
        def start(times, rule_groups=groups):
            series = [{"metric": {"alertname": "LatencyHigh", "severity": "warning"}, "values": [[t, "1"] for t in times]}]
            return CHECK.collect([], series, rule_groups, 2000)[0]["data"]["alerts"][0]["startsAt"]
        self.assertEqual(start([100, 220, 340]), CHECK.iso(100))
        self.assertEqual(start([100, 220, 520, 640]), CHECK.iso(520))
        self.assertEqual(start([100, 220, 340], FIXTURE["ruleGroups"]), CHECK.iso(340))

    def test_templates_outside_the_alertmanager_namespace_are_ignored(self):
        def configmap(namespace, content):
            return {"metadata": {"namespace": namespace}, "data": {"slack.tmpl": content}}
        self.configmaps = [configmap("monitoring", "kept"), configmap("other", "conflicting"), configmap("broken", "{{ define")]
        status, _, _, _ = self.run_main(self.rows)
        self.assertEqual((status, self.payload["sources"]), (0, {"slack.tmpl": ["kept"]}))

    def test_only_rule_annotations_are_marked_for_expansion(self):
        active = [{"labels": {"alertname": "Other"}, "startsAt": CHECK.iso(100), "endsAt": CHECK.iso(300)}]
        samples = CHECK.collect(active, [], FIXTURE["ruleGroups"], 200)
        self.assertEqual([(s["synthetic"], s["expand"]) for s in samples], [(False, False), (True, True)])

    def test_failed_annotation_template_fails_every_link(self):
        self.sample.update(synthetic=True, templateError=True)
        self.rows[0]["titleLink"] = "https://grafana.example.com/d/example/view"
        self.assertEqual(self.evaluate(lambda *args: self.fail("queried"), {"example"}), 1)
        self.assertEqual({json.loads(row)["reason"] for row in self.output}, {"annotation-template"})

    @unittest.skipUnless(shutil.which("go"), "needs Go")
    def test_harness_expands_rule_annotations_like_prometheus(self):
        trace = ('{resource.service.name={{ printf "%q" $labels.service }}{{ if $labels.namespace }} && '
                 '(resource.k8s.namespace.name={{ printf "%q" $labels.namespace }} || '
                 'resource.service.namespace={{ printf "%q" $labels.namespace }}){{ end }} && kind=server && duration>3s}')
        def sample(annotations, expand=True, **labels):
            alert = {"status": "firing", "labels": labels, "annotations": annotations}
            return {"expand": expand, "data": {"alerts": [alert], "commonLabels": labels, "commonAnnotations": dict(annotations)}}
        samples = [sample({"trace_query": trace}, service="api", namespace="example"),
                   sample({"trace_query": trace}, service="api"),
                   sample({"trace_query": trace}),
                   sample({"log_filter": "{{ $labels.absent }}|{{ $value | humanizeDuration }}"}),
                   sample({"trace_query": "{{ unknownFunction }}"}),
                   sample({"trace_query": "{{ $labels.service }}"}, expand=False, service="api"),
                   sample({"trace_query": '{{ $labels.service | toLower }}{{ if match "^A" $labels.service }}-{{ toUpper "b" }}{{ title "c d" }}{{ end }}'}, service="API"),
                   sample({"log_filter": '{{ reReplaceAll "^keda-hpa-(.*)" "$1" $labels.horizontalpodautoscaler }}'}, horizontalpodautoscaler="keda-hpa-api"),
                   sample({"log_filter": '{{ reReplaceAll "(" "" "x" }}'})]
        config = {"route": {"receiver": "a"}, "receivers": [{"name": "a", "slack_configs": [
            {"text": "{{ .CommonAnnotations.trace_query }}{{ .CommonAnnotations.log_filter }}"}]}]}
        payload = json.dumps({"config": json.dumps(config), "samples": samples})
        result = subprocess.run(["go", "run", ".", "--live-links"], input=payload, text=True, capture_output=True, cwd=HERE / "amtmpl")
        self.assertEqual(result.returncode, 0, result.stderr)
        output = json.loads(result.stdout)
        self.assertEqual([row["text"] for row in output["rendered"]], [
            '{resource.service.name="api" && (resource.k8s.namespace.name="example" || resource.service.namespace="example") && kind=server && duration>3s}',
            '{resource.service.name="api" && kind=server && duration>3s}',
            '{resource.service.name="" && kind=server && duration>3s}',
            "|", "{{ unknownFunction }}", "{{ $labels.service }}",
            "api-BC D", "api", '{{ reReplaceAll "(" "" "x" }}'])
        self.assertEqual(output["templateErrors"], [4, 8])


if __name__ == "__main__":
    unittest.main()
