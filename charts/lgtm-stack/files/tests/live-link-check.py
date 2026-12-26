#!/usr/bin/env python3
"""Read-only checks of deployed Slack links; never sends notifications."""

import argparse
import concurrent.futures
import contextlib
import datetime
import json
import pathlib
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request


class SourceError(Exception):
    pass


class LinkError(Exception):
    """A link that cannot be checked; the message is the verdict reason."""


class NoLinksChecked(Exception):
    pass


TENANT_ORG = re.compile(r'eq\s+\.Labels\.tenant\s+"([^"]+)"\s*-?\}\}\s*\{\{-?\s*\$org\s*=\s*"([0-9]+)"')
PLATFORM_ORG = "1"
RECENT_SECONDS = 6 * 3600
QUIET_LOOKBACK_SECONDS = 24 * 3600
QUERY_TIMEOUT = 20
FORWARD_TIMEOUT_SECONDS = 60
# A silence longer than the history step and the evaluation interval means the alert fired again.
FIRING_GAP_SECONDS = 90
WORKERS = 8
FORWARD_PORTS_LOCK = threading.Lock()
FORWARD_PORTS = set()


def org_tenants(templates):
    found = {}
    for text in templates:
        for tenant, org in TENANT_ORG.findall(text):
            found.setdefault(org, set()).add(tenant)
    return {org: tenants.pop() for org, tenants in found.items() if len(tenants) == 1}


def resolve(org, uid, datasources, tenants, services, prometheus=None):
    """Return (type, (namespace, service, port), path prefix, headers) for one datasource."""
    def lookup(wanted):
        matches = [ds for ds in datasources if ds["org"] == wanted and ds["uid"] == uid]
        if any(ds != matches[0] for ds in matches):
            raise LinkError("ambiguous-datasource")
        return matches[0] if matches else None

    ds = lookup(org)
    tenant = None
    if ds is None and org != PLATFORM_ORG:
        tenant = tenants.get(org)
        if tenant is None:
            raise LinkError("unknown-org-tenant")
        # Tenant orgs are provisioned through the API, so only the platform org has a datasource ConfigMap.
        ds = lookup(PLATFORM_ORG) if uid in ("loki", "tempo", "prometheus") else None
    if ds is None and uid == "prometheus" and prometheus:
        # Its datasource may be provisioned outside ConfigMaps, so fall back to the discovered service.
        namespace, name = prometheus
        target = (namespace, "prom-label-proxy-" + tenant, 8080) if tenant else (namespace, name, 9090)
        if (org != PLATFORM_ORG and not tenant) or target[:2] not in services:
            raise LinkError("unknown-datasource-backend")
        return "prometheus", target, "", {}
    if ds is None:
        raise LinkError("unknown-datasource")
    kind = ds["type"]
    if kind not in ("loki", "tempo", "prometheus"):
        raise LinkError("unsupported-datasource")
    url = urllib.parse.urlparse(ds["url"])
    host = (url.hostname or "").split(".")
    if not host[0] or "$" in ds["url"] + ds["tenant"]:
        raise LinkError("unknown-datasource-backend")
    target = (host[1] if len(host) > 1 else ds["namespace"], host[0], url.port or 80)
    header = ds["tenant"]
    if tenant is not None and kind == "prometheus":
        target, header = (target[0], "prom-label-proxy-" + tenant, 8080), ""
        url = urllib.parse.urlparse("")
    elif tenant is not None:
        if not header:
            raise LinkError("unknown-tenant-header")
        header = tenant
    if target[:2] not in services:
        raise LinkError("unknown-datasource-backend")
    return kind, target, url.path.rstrip("/"), {"X-Scope-OrgID": header} if header else {}


def command(args, payload=None, cwd=None):
    result = subprocess.run(args, input=payload, text=True, capture_output=True, cwd=cwd)
    if result.returncode:
        raise SourceError("required local command failed")
    return result.stdout


def request(base, path, params=None, headers=None, timeout=60):
    url = base + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers=headers or {}, method="GET")
    with urllib.request.urlopen(req, timeout=timeout) as response:
        doc = json.load(response)
    if isinstance(doc, dict) and doc.get("status") == "error":
        raise ValueError("backend query error")
    if isinstance(doc, dict) and doc.get("warnings"):
        raise ValueError("backend returned incomplete query data")
    return doc


def timestamp(value, now):
    if value == "now":
        return now
    match = re.fullmatch(r"now-(\d+)([smhdw])", str(value))
    if match:
        return now - int(match[1]) * {"s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800}[match[2]]
    return float(value) / 1000


def nonempty(doc, kind):
    if kind == "tempo":
        return bool(doc.get("traces"))
    return any(item.get("values") or item.get("value") for item in doc.get("data", {}).get("result", []))


def check_link(url, sample, dashboards, query, now, recent_logs=None):
    parsed = urllib.parse.urlparse(url)
    if parsed.path != "/explore" and not parsed.path.startswith("/d/"):
        return None
    if sample.get("templateError"):
        return "FAIL", "annotation-template", {}
    if parsed.path.startswith("/d/"):
        uid = parsed.path.split("/")[2]
        # Grafana's database can hold dashboards no ConfigMap declares, so absence proves nothing.
        return ("PASS", "", {}) if uid in dashboards else ("UNPROVEN", "dashboard-not-in-config", {"dashboard": uid})
    current, expressions = "", []
    try:
        params = urllib.parse.parse_qs(parsed.query)
        org = params["orgId"][0]
        if not org.isdecimal():
            raise LinkError("invalid-link")
        panes = json.loads(params["panes"][0])
        results, queries = [], []
        for pane in panes.values():
            start = timestamp(pane["range"]["from"], now)
            end = timestamp(pane["range"]["to"], now)
            if start > end:
                raise LinkError("invalid-link")
            for item in pane["queries"]:
                if item.get("hide"):
                    continue
                ds = item.get("datasource", pane.get("datasource"))
                uid = ds.get("uid") if isinstance(ds, dict) else ds
                current = item.get("expr") or item.get("query") or ""
                expressions.append(current)
                queries.append((org, uid, item))
                results.append(query(org, uid, item, start, end))
        if not results:
            raise LinkError("invalid-link")
        if any(results):
            return "PASS", "", {}
        if not sample["synthetic"] and sample["data"]["commonLabels"].get("alertname") == "TenantNoTelemetry":
            return "UNPROVEN", "no-telemetry-alert", {}
        if not sample["synthetic"] and recent_logs is not None and any(recent_logs(*args) for args in queries):
            return "UNPROVEN", "quiet-window", {}
        return ("UNPROVEN" if sample["synthetic"] else "FAIL"), "empty-result", {"query": "\n".join(dict.fromkeys(expressions))}
    except SourceError:
        raise
    except LinkError as error:
        return "FAIL", str(error), {"query": current}
    except Exception as error:
        status = {"status": error.code} if isinstance(error, urllib.error.HTTPError) else {}
        return "FAIL", "query-error", {"query": current, **status}


def evaluate(samples, rendered, dashboards, query, now, emit=print, recent_logs=None):
    verdicts = {}
    rank = {"PASS": 0, "UNPROVEN": 1, "FAIL": 2}
    for row in rendered:
        sample = samples[row["sample"]]
        links = [(row["titleLink"], "title")]
        links.extend(re.findall(r"<([^<>]+)\|([^<>]+)>", row["text"]))
        for url, kind in links:
            checked = check_link(url.replace("&amp;", "&"), sample, dashboards, query, now, recent_logs)
            if checked is None:
                continue
            labels = sample["data"]["commonLabels"]
            key = (labels.get("alertname", ""), labels.get("namespace", labels.get("exported_namespace", "")), kind)
            if key not in verdicts or rank[checked[0]] > rank[verdicts[key][0]]:
                verdicts[key] = checked
    for key, (verdict, reason, extra) in sorted(verdicts.items()):
        row = {"alertname": key[0], "namespace": key[1], "kind": key[2], "verdict": verdict}
        if reason:
            row["reason"] = reason
        if verdict != "UNPROVEN" or "dashboard" in extra:
            row.update((name, value) for name, value in extra.items() if value)
        emit(json.dumps(row))
    if not verdicts:
        return 2
    return 1 if any(verdict == "FAIL" for verdict, _, _ in verdicts.values()) else 0


def iso(seconds):
    return datetime.datetime.fromtimestamp(seconds, datetime.timezone.utc).isoformat()


def collect(active, historical, groups, now):
    rules = [rule for group in groups for rule in group["rules"] if rule.get("type") == "alerting"]
    samples = []
    seen = set()

    def add(labels, annotations, start, end, synthetic, expand=True):
        labels = {k: v for k, v in labels.items() if k not in ("__name__", "alertstate")}
        alert = {"status": "firing" if end >= now else "resolved", "labels": labels,
                 "annotations": annotations, "startsAt": iso(start), "endsAt": iso(end)}
        samples.append({"synthetic": synthetic, "expand": expand, "data": {"status": alert["status"], "alerts": [alert],
                        "commonLabels": labels, "commonAnnotations": annotations, "groupLabels": labels}})
        if not synthetic:
            seen.add(tuple(sorted(labels.items())))

    def matches(rule, labels):
        return rule["name"] == labels.get("alertname") and all("{{" in v or labels.get(k) == v for k, v in rule.get("labels", {}).items())

    for alert in active:
        start = datetime.datetime.fromisoformat(alert["startsAt"].replace("Z", "+00:00")).timestamp()
        end = datetime.datetime.fromisoformat(alert["endsAt"].replace("Z", "+00:00")).timestamp()
        add(alert["labels"], alert.get("annotations", {}), start, max(end, now), False, expand=False)
    for series in historical:
        values = [(float(t), float(v)) for t, v in series["values"] if float(v) > 0]
        if not values or series["metric"].get("alertstate") == "pending":
            continue
        labels = series["metric"]
        annotations = {}
        for rule in rules:
            if matches(rule, labels):
                annotations = rule.get("annotations", {})
                break
        intervals = [group.get("interval", 0) for group in groups
                     if any(rule.get("type") == "alerting" and matches(rule, labels) for rule in group["rules"])]
        gap = max([FIRING_GAP_SECONDS] + [1.5 * interval for interval in intervals])
        start = values[0][0]
        for (previous, _), (current, _) in zip(values, values[1:]):
            if current - previous > gap:
                start = current
        add(labels, annotations, start, values[-1][0], False)
    for rule in rules:
        if any(matches(rule, dict(labels)) for labels in seen):
            continue
        add(dict(rule.get("labels", {}), alertname=rule["name"]), rule.get("annotations", {}), now - 900, now, True)
    return samples


def newest(samples):
    """Keep every synthetic sample and the newest real one per alert shape."""
    kept, synthetic = {}, []
    for sample in samples:
        if sample["synthetic"]:
            synthetic.append(sample)
            continue
        labels = sample["data"]["commonLabels"]
        key = (labels.get("alertname", ""), labels.get("namespace", labels.get("exported_namespace", "")),
               tuple(sorted(labels)), labels.get("service", ""))
        alert = sample["data"]["alerts"][0]
        order = (alert["endsAt"], alert["startsAt"])
        if key not in kept or order > kept[key][0]:
            kept[key] = (order, sample)
    return [sample for _, sample in kept.values()] + synthetic


def search(base, kind, prefix, headers, expression, start, end):
    if kind == "tempo":
        path, params = "/api/search", {"q": expression, "start": int(start), "end": int(end), "limit": 1}
    elif kind == "loki":
        path, params = "/loki/api/v1/query_range", {"query": expression, "start": int(start * 1e9), "end": int(end * 1e9), "limit": 1}
    else:
        path, params = "/api/v1/query_range", {"query": expression, "start": start, "end": end, "step": max(1, int((end - start) / 1000))}
    return nonempty(request(base, prefix + path, params, headers, timeout=QUERY_TIMEOUT), kind)


def probe(base, kind, prefix, headers, expression, start, end):
    try:
        # Recent data already proves the link, and short windows are far cheaper to scan.
        if end - start > RECENT_SECONDS and search(base, kind, prefix, headers, expression, end - RECENT_SECONDS, end):
            return True
        return search(base, kind, prefix, headers, expression, start, end)
    except OSError as error:
        if isinstance(getattr(error, "reason", error), (TimeoutError, socket.timeout)):
            raise LinkError("query-timeout") from error
        # A refused connection means the port-forward died, which says nothing about the link.
        if isinstance(getattr(error, "reason", error), ConnectionRefusedError):
            raise SourceError("port-forward lost") from error
        raise


class Cluster:
    def __init__(self, context):
        self.context = context
        self.stack = contextlib.ExitStack()
        self.stage = "services"
        self.started = time.monotonic()

    def progress(self, message):
        print(f"{message} elapsed={time.monotonic() - self.started:.1f}s", file=sys.stderr, flush=True)

    def begin(self, stage):
        self.stage = stage
        self.progress(f"stage={stage}")

    def get(self, resource, namespace=None):
        scope = ["-n", namespace] if namespace else ["-A"]
        return json.loads(command(["kubectl", "--context", self.context, "get", resource, *scope, "-o", "json"]))

    def forward(self, namespace, name, port, *, kind="service"):
        while True:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                local = sock.getsockname()[1]
                with FORWARD_PORTS_LOCK:
                    if local not in FORWARD_PORTS:
                        FORWARD_PORTS.add(local)
                        break
        process = subprocess.Popen(["kubectl", "--context", self.context, "-n", namespace,
                                    "port-forward", kind + "/" + name,
                                    f"{local}:{port}", "--address", "127.0.0.1"],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        def close():
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        self.stack.callback(close)
        deadline = time.monotonic() + FORWARD_TIMEOUT_SECONDS
        while time.monotonic() < deadline:
            if process.poll() is not None:
                break
            try:
                with socket.create_connection(("127.0.0.1", local), timeout=0.1):
                    if process.poll() is None:
                        return f"http://127.0.0.1:{local}"
                    break
            except OSError:
                time.sleep(0.1)
        raise SourceError("port-forward unavailable")


def run(cluster, days):
    with cluster.stack:
        cluster.begin("services")
        services = cluster.get("services")["items"]
        names = {(s["metadata"]["namespace"], s["metadata"]["name"]) for s in services}
        def source(component, port):
            candidates = [s for s in services if any(p["port"] == port for p in s["spec"].get("ports", []))
                          and component in (s["metadata"].get("labels", {}).get("app.kubernetes.io/name", "") + " " + s["metadata"]["name"])]
            candidates = [s for s in candidates if s["spec"].get("clusterIP") != "None"]
            if len(candidates) != 1:
                raise SourceError("service discovery is ambiguous or empty: " + component)
            found = candidates[0]["metadata"]["namespace"], candidates[0]["metadata"]["name"]
            return found, cluster.forward(*found, port)
        cluster.begin("alertmanager-forward")
        (alertmanager_namespace, _), am = source("alertmanager", 9093)
        cluster.begin("prometheus-forward")
        prometheus, prom = source("prometheus", 9090)
        cluster.begin("configmaps")
        configmaps = cluster.get("configmaps")["items"]
        dashboards, sources, provisioned = set(), {}, []
        for cm in configmaps:
            metadata = cm.get("metadata", {})
            for name, content in cm.get("data", {}).items():
                if "grafana_datasource" in metadata.get("labels", {}):
                    provisioned.append({"namespace": metadata["namespace"], "content": content})
                # Alertmanager mounts templates from its own namespace; others could only break rendering.
                if metadata.get("namespace") == alertmanager_namespace and name.endswith((".tmpl", ".tpl")):
                    sources.setdefault(name, [])
                    if content not in sources[name]:
                        sources[name].append(content)
                try:
                    dashboard = json.loads(content)
                    if isinstance(dashboard, dict) and dashboard.get("uid") and ("panels" in dashboard or "rows" in dashboard):
                        dashboards.add(dashboard["uid"])
                except ValueError:
                    pass
        now = time.time()
        cluster.begin("active-alerts")
        active = request(am, "/api/v2/alerts")
        cluster.begin("alert-history")
        history = request(prom, "/api/v1/query_range", {"query": 'max_over_time(ALERTS{alertstate="firing"}[1m])', "start": now - days * 86400, "end": now, "step": 60})["data"]["result"]
        cluster.begin("alert-rules")
        groups = request(prom, "/api/v1/rules", {"type": "alert"})["data"]["groups"]
        cluster.begin("ruler-rules")
        rulers = cluster.get("thanosrulers.monitoring.coreos.com")["items"]
        def read_ruler(ruler):
            metadata = ruler["metadata"]
            ruler_cluster = Cluster(cluster.context)
            with ruler_cluster.stack:
                base = ruler_cluster.forward(metadata["namespace"], "thanos-ruler-" + metadata["name"] + "-0", 10902, kind="pod")
                return request(base, "/api/v1/rules", {"type": "alert"})["data"]["groups"]
        with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as pool:
            futures = [pool.submit(read_ruler, ruler) for ruler in rulers]
            for future in futures:
                groups.extend(future.result())
        cluster.progress(f"rulers read={len(rulers)}")
        collected = collect(active, history, groups, now)
        samples = newest(collected)
        found, kept = (sum(not s["synthetic"] for s in group) for group in (collected, samples))
        cluster.progress(f"samples found={found} kept={kept} synthetic={len(samples) - kept}")
        cluster.begin("alertmanager-config")
        live = request(am, "/api/v2/status")["config"]["original"]
        cluster.begin("render")
        payload = json.dumps({"config": live, "sources": sources, "datasources": provisioned, "samples": samples})
        output = json.loads(command(["go", "run", ".", "--live-links"], payload, pathlib.Path(__file__).parent / "amtmpl"))
        for index in output["templateErrors"]:
            samples[index]["templateError"] = True
        tenants = org_tenants(output["templates"])
        pending = {}
        def key_of(org, uid, item, start, end):
            return org, uid, item.get("expr") or item.get("query") or "", start, end
        def record(*args):
            pending[key_of(*args)] = None
            return True
        evaluate(samples, output["rendered"], dashboards, record, now, lambda row: None)

        cluster.begin("query-forwards")
        forwards, jobs, results = {(*prometheus, 9090): prom}, {}, {}
        resolved, missing = {}, {}
        for key in pending:
            org, uid, expression, start, end = key
            try:
                if not expression:
                    raise LinkError("invalid-link")
                kind, target, prefix, headers = resolve(org, uid, output["datasources"], tenants, names, prometheus)
            except Exception as error:
                results[key] = error
                continue
            resolved[key] = (kind, target, prefix, headers, expression, start, end)
            if target not in forwards and target not in missing:
                target_cluster = Cluster(cluster.context)
                cluster.stack.enter_context(target_cluster.stack)
                missing[target] = target_cluster
        with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as pool:
            futures = {pool.submit(target_cluster.forward, *target): target for target, target_cluster in missing.items()}
            for future in concurrent.futures.as_completed(futures):
                forwards[futures[future]] = future.result()
        for key, (kind, target, prefix, headers, expression, start, end) in resolved.items():
            jobs[key] = (forwards[target], kind, prefix, headers, expression, start, end)

        cluster.begin("queries")
        cluster.progress(f"queries unique={len(pending)}")
        with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as pool:
            futures = {pool.submit(probe, *job): key for key, job in jobs.items()}
            for done, future in enumerate(concurrent.futures.as_completed(futures), 1):
                results[futures[future]] = future.exception() or future.result()
                if done % 25 == 0:
                    cluster.progress(f"queries done={done}/{len(jobs)}")
        retries, timeouts = 0, 0
        for key, job in jobs.items():
            result = results[key]
            if not isinstance(result, LinkError) or str(result) != "query-timeout":
                continue
            retries += 1
            try:
                results[key] = probe(*job)
            except Exception as error:
                results[key] = error
                if isinstance(error, LinkError) and str(error) == "query-timeout":
                    timeouts += 1
            if timeouts == 3:
                break
        if retries:
            cluster.progress(f"queries retries={retries}")
        for result in results.values():
            if isinstance(result, SourceError):
                raise result

        def query(*args):
            result = results[key_of(*args)]
            if isinstance(result, BaseException):
                raise result
            return result
        recent_results = {}
        def recent_logs(org, uid, item):
            expression = item.get("expr") or item.get("query") or ""
            key = org, uid, expression
            if key not in recent_results:
                try:
                    kind, target, prefix, headers = resolve(org, uid, output["datasources"], tenants, names, prometheus)
                    recent_results[key] = kind == "loki" and probe(
                        forwards[target], kind, prefix, headers, expression, now - QUIET_LOOKBACK_SECONDS, now)
                except (LinkError, urllib.error.HTTPError):
                    recent_results[key] = False
            return recent_results[key]
        cluster.begin("links")
        status = evaluate(samples, output["rendered"], dashboards, query, now, recent_logs=recent_logs)
        if status == 2:
            raise NoLinksChecked()
        cluster.progress("done")
        return status


def main():
    parser = argparse.ArgumentParser(prog="live-link-check.py")
    parser.add_argument("context")
    parser.add_argument("--days", type=int, choices=range(1, 8), default=1, help="alert history window")
    args = parser.parse_args(sys.argv[1:])
    cluster = Cluster(args.context)
    try:
        return run(cluster, args.days)
    except Exception as error:
        print(f"UNREADABLE: stage={cluster.stage} error={type(error).__name__}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
