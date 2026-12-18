import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone

NS_DASH = "85a562078cdf77779eaa1add43ccec1e"
NODE_DASHES = {"200ac8fdbfbb74b39aff88118e4d1c2c", "7d57716318ee0dddbac5a7f451fb7753"}
NS_ORG_RE = re.compile(r'if eq \.Labels\.namespace "([^"]+)" \}\}\{\{ \$nsOrg = "(\d+)"')
TEN_ORG_RE = re.compile(r'if eq \.Labels\.tenant "([^"]+)" \}\}\{\{ \$org = "(\d+)"')


def load_slack(path):
    with open(path) as f:
        doc = json.load(f)
    for r in doc["spec"]["receivers"]:
        if r["name"] == "slack" and r.get("slackConfigs"):
            return r["slackConfigs"][0]
    sys.exit("config has no slack receiver with slackConfigs")


def lookup(cfg):
    src = cfg.get("titleLink", "") + cfg.get("text", "")
    return dict(NS_ORG_RE.findall(src)), dict(TEN_ORG_RE.findall(src))


def gen(cfg_path, out, mode, capture_port):
    cfg = load_slack(cfg_path)
    s = {"send_resolved": True, "title": cfg.get("title", ""), "title_link": cfg["titleLink"], "text": cfg["text"]}
    if mode == "capture":
        s["api_url"] = "http://host.docker.internal:%s/" % capture_port
    else:
        s["api_url_file"] = "/etc/alertmanager/webhook"
    conf = {
        "route": {"receiver": "slack-smoke", "group_by": ["alertname", "namespace", "service"],
                  "group_wait": "1s", "group_interval": "5s"},
        "receivers": [{"name": "slack-smoke", "slack_configs": [s]}],
    }
    with open(out, "w") as f:
        json.dump(conf, f)


def title_kind(raw):
    try:
        u = urllib.parse.urlparse(raw)
        if u.path == "/explore":
            panes = json.loads(urllib.parse.parse_qs(u.query).get("panes", ["{}"])[0])
            return "trace" if any(p.get("datasource") == "tempo" for p in panes.values()) else "logs"
        if u.path.startswith("/d/"):
            uid = u.path.split("/")[2]
            if uid == NS_DASH:
                return "namespace dashboard"
            return "node" if uid in NODE_DASHES else "dashboard"
        if u.path == "/alerting/list":
            return "alert list"
        return "unknown " + u.path
    except (ValueError, AttributeError, IndexError, TypeError):
        return "invalid link"


def org_of(raw):
    return urllib.parse.parse_qs(urllib.parse.urlparse(raw).query).get("orgId", [""])[0]


def scenarios(cfg, prefix, smoke):
    ns_org, ten_org = lookup(cfg)
    exp_file = os.environ.get("SLACK_EXPECTED_ORGS")
    expected = ns_org
    circular = not exp_file
    if exp_file:
        if exp_file.strip().startswith("{"):
            raw = json.loads(exp_file)
        else:
            with open(exp_file) as f:
                raw = json.load(f)
        expected = {k: str(v) for k, v in raw.items()}
    only = os.environ.get("SLACK_SMOKE_NAMESPACE")
    if exp_file:
        tenant_nss = [only] if only else sorted(expected)
    else:
        tenant_nss = [only or sorted(ns_org)[0]] if ns_org else []
    base = {"severity": "warning"}
    if smoke:
        base["smoke"] = "true"
    pod = {"namespace": "ns-example", "pod": "pod-example-0"}
    sc = [
        ("namespace-only", {"namespace": "ns-example"}, {}, 1, "namespace dashboard", None),
        ("pod-non-ksm", pod, {}, 1, "logs", None),
        ("dashboard-url", {"namespace": "ns-example"}, {"dashboard_url": "/d/lgtm-self-monitoring/x"}, 1, "dashboard", None),
        ("node", {"node": "node-example"}, {}, 1, "node", None),
        ("cluster-scoped", {}, {}, 1, "alert list", None),
        ("group-of-4", pod, {}, 4, "logs", None),
        ("resolved", pod, {}, 1, "logs", None),
    ]
    for i, tns in enumerate(tenant_nss):
        sc.insert(2 + i, ("tenant-namespace:" + tns, {"namespace": tns, "pod": "pod-example-0"}, {}, 1, "logs", expected.get(tns, "")))
    if ten_org:
        t = sorted(ten_org)[0]
        sc.insert(2 + len(tenant_nss), ("trace-query", {"tenant": t, "service": "svc-example"}, {"trace_query": "{ }"}, 1, "trace", None))
    out = []
    for name, labels, ann, n, kind, org in sc:
        alertname = prefix + "SmokeTest" + "".join(w.capitalize() for w in re.split("[^A-Za-z0-9]+", name))
        out.append({"name": name, "alertname": alertname, "labels": dict(base, **labels), "ann": ann, "n": n, "kind": kind, "org": org})
    return out, circular, tenant_nss


def post(am, alerts):
    req = urllib.request.Request(am + "/api/v2/alerts", json.dumps(alerts).encode(), {"Content-Type": "application/json"})
    urllib.request.urlopen(req, timeout=10).read()


def build(sc, ends_in):
    now = datetime.now(timezone.utc)
    items = []
    for i in range(sc["n"]):
        labels = dict(sc["labels"], alertname=sc["alertname"])
        if sc["n"] > 1 and "pod" in labels:
            labels["pod"] = "%s-%d" % (labels["pod"], i)
        ann = dict({"summary": "Smoke summary", "description": "Smoke description"}, **sc["ann"])
        items.append({"labels": labels, "annotations": ann, "startsAt": (now - timedelta(minutes=1)).isoformat(),
                      "endsAt": (now + timedelta(seconds=ends_in)).isoformat()})
    return items


def read_payloads(path):
    if not os.path.exists(path):
        return []
    with open(path) as f:
        return [json.loads(line)["attachments"][0] for line in f if line.strip()]


def find(payloads, alertname, resolved):
    tag = "[RESOLVED]" if resolved else "[FIRING"
    hits = [p for p in payloads if (alertname + " (") in p.get("title", "") and p.get("title", "").startswith(tag)]
    return hits[-1] if hits else None


def wait_for(path, alertname, resolved, timeout):
    end = time.time() + timeout
    while time.time() < end:
        p = find(read_payloads(path), alertname, resolved)
        if p:
            return p
        time.sleep(1)
    return None


def check(sc, p, grafana, resolved):
    errs = []
    title, link, text = p.get("title", ""), p.get("title_link", ""), p.get("text", "")
    if len(title) >= 1024:
        errs.append("title >= 1024 runes")
    if not link or not link.startswith(grafana):
        errs.append("title_link missing or not under " + grafana)
    for bad in ("<no value>", "%!", "__"):
        if bad in title + link + text:
            errs.append("contains " + bad)
    kind = title_kind(link) if link else "none"
    if kind == "invalid link":
        errs.append("title_link is malformed (panes not valid JSON?)")
    elif kind != sc["kind"]:
        errs.append("kind %s want %s" % (kind, sc["kind"]))
    try:
        org = org_of(link) if link else ""
    except ValueError:
        org = ""
    if sc["org"] is not None and org != sc["org"]:
        errs.append("org %r want %r" % (org, sc["org"]))
    if sc["n"] == 4 and text.count("|Logs (all ") != 1:
        errs.append("group Logs link count %d want 1" % text.count("|Logs (all "))
    return kind, org, errs


def run(cfg_path, am, captured, live):
    cfg = load_slack(cfg_path)
    m = re.search(r'https://[^/\s"]+', cfg["titleLink"])
    grafana = m.group(0) if m else ""
    sc, circular, tenant_nss = scenarios(cfg, "[SMOKE]" if live else "", live)
    if circular and not live:
        print("CIRCULAR: expected org taken from the config under test (set SLACK_EXPECTED_ORGS to a JSON {namespace: orgId})")
    if not any(s["name"] == "trace-query" for s in sc):
        print("trace-query | SKIP | config has no tenant org mapping")
    sent = 0
    for s in sc:
        post(am, build(s, 600))
        sent += s["n"]
    if live:
        time.sleep(8)
        r = next(s for s in sc if s["name"] == "resolved")
        post(am, build(r, -5))
        # The resolved message flushes at the next group_interval (5s); keep the container alive until then.
        time.sleep(12)
        print("posted %d alerts to the test webhook" % sent)
        return 0
    fails = 0
    got = {}
    for s in sc:
        got[s["name"]] = wait_for(captured, s["alertname"], False, 60)
    r = next(s for s in sc if s["name"] == "resolved")
    post(am, build(r, -5))
    res = wait_for(captured, r["alertname"], True, 60)
    for s in sc:
        p = got[s["name"]]
        if p is None:
            print("%s | none | - | FAIL (no payload)" % s["name"])
            fails += 1
            continue
        kind, org, errs = check(s, p, grafana, False)
        print("%s | %s | %s | %s" % (s["name"], kind, org or "-", "PASS" if not errs else "FAIL " + "; ".join(errs)))
        fails += bool(errs)
    if res is None:
        print("resolved-payload | none | - | FAIL (no resolved payload)")
        fails += 1
    else:
        kind, org, errs = check(r, res, grafana, True)
        print("resolved-payload | %s | %s | %s" % (kind, org or "-", "PASS" if not errs else "FAIL " + "; ".join(errs)))
        fails += bool(errs)
    return 1 if fails else 0


def self_test():
    g = "https://grafana.example.com"
    sc = {"kind": "logs", "org": None, "n": 1}
    good = {"title": "[FIRING:1] X (warning)", "text": "ok", "title_link": g + "/explore?orgId=1&panes=" + urllib.parse.quote('{"a":{"datasource":"loki"}}')}
    bad = dict(good, title_link=g + "/explore?orgId=1&panes=%7Bnot-json")
    rows = {}
    for name, p in (("good-link", good), ("bad-panes", bad), ("good-link-again", good)):
        kind, org, errs = check(sc, p, g, False)
        print("%s | %s | %s | %s" % (name, kind, org or "-", "PASS" if not errs else "FAIL " + "; ".join(errs)))
        rows[name] = (kind, errs)
    ok = rows["bad-panes"][0] == "invalid link" and rows["bad-panes"][1] and not rows["good-link"][1] and not rows["good-link-again"][1]
    print("self-test " + ("OK: bad link reported as FAIL, other rows still printed" if ok else "BROKEN"))
    return 0 if ok else 1


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "selftest":
        sys.exit(self_test())
    if cmd == "gen":
        gen(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
    else:
        sys.exit(run(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] == "live"))
