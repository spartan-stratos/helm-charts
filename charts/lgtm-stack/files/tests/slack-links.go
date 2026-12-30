package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"text/template"
	"time"
)

var chart string

type alert struct {
	Status string
	GeneratorURL string
	Labels, Annotations map[string]string
	StartsAt, EndsAt time.Time
}

type alerts []alert

func (a alerts) Firing() alerts {
	var result alerts
	for _, item := range a {
		if item.Status == "firing" { result = append(result, item) }
	}
	return result
}

type data struct {
	Status string
	Alerts alerts
	CommonLabels map[string]string
}

type slackConfig struct { Title, TitleLink, Text string }
type receiver struct { Name string; SlackConfigs []slackConfig }
type pane struct {
	Datasource string
	Queries []struct {
		RefID string
		Datasource struct { Type, UID string }
		Expr, Query, QueryType string
	}
	Range struct { From, To string }
}

func require(ok bool, format string, args ...any) {
	if !ok { panic(fmt.Sprintf(format, args...)) }
}

func command(input string, name string, args ...string) string {
	cmd := exec.Command(name, args...)
	cmd.Stdin = strings.NewReader(input)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	output, err := cmd.Output()
	require(err == nil, "%s failed: %v %s", name, err, stderr.String())
	return string(output)
}

func render(values string, args ...string) string {
	base := []string{"template", "slack-links", chart, "-f", chart + "/ci/test-values.yaml", "-f", "-"}
	return command(values, "helm", append(base, args...)...)
}

func extract(manifest, expression string, out any) {
	encoded := command(manifest, "yq", "-o=json", "-I=0", expression)
	require(json.Unmarshal([]byte(encoded), out) == nil, "invalid extraction: %s", encoded)
}

func execute(source string, value any) string {
	t, err := template.New("slack").Option("missingkey=zero").Funcs(template.FuncMap{
		"urlquery": template.URLQueryEscaper, "toUpper": strings.ToUpper,
		"match": regexp.MatchString,
		"urlUnescape": url.QueryUnescape,
		"reReplaceAll": func(pattern, repl, text string) string { return regexp.MustCompile(pattern).ReplaceAllString(text, repl) },
	}).Parse(source)
	require(err == nil, "parse template: %v", err)
	var result bytes.Buffer
	err = t.Execute(&result, value)
	require(err == nil, "execute template: %v", err)
	return result.String()
}

func checkLink(raw, datasource, query, from, to string) {
	if strings.HasPrefix(query, "{namespace=") {
		checkPlatformLink(raw, query, from, to)
		return
	}
	u, err := url.Parse(raw)
	require(err == nil, "invalid URL: %s", raw)
	params := u.Query()
	require(u.Host == "grafana.example.com" && u.Path == "/explore", "wrong destination: %s", raw)
	require(params.Get("orgId") == "7" && params.Get("schemaVersion") == "1", "wrong org/schema: %s", raw)
	var panes map[string]pane
	err = json.Unmarshal([]byte(params.Get("panes")), &panes)
	require(err == nil && len(panes) == 1, "invalid panes JSON: %v", err)
	p := panes["a"]
	require(p.Datasource == datasource && len(p.Queries) == 1, "wrong pane: %+v", p)
	q := p.Queries[0]
	require(q.RefID == "A" && q.Datasource.Type == datasource && q.Datasource.UID == datasource, "wrong query datasource: %+v", q)
	if datasource == "loki" {
		require(q.Expr == query && q.QueryType == "range", "wrong Loki query: %+v, want %s", q, query)
	} else {
		require(q.Query == query && q.QueryType == "traceql", "wrong Tempo query: %+v, want %s", q, query)
	}
	require(p.Range.From == from && p.Range.To == to, "wrong range: %+v, want %s to %s", p.Range, from, to)
}

func checkPlatformLink(raw, query, from, to string) {
	u, err := url.Parse(raw)
	require(err == nil && u.Host == "grafana.example.com" && u.Path == "/explore", "invalid platform URL: %s", raw)
	params := u.Query()
	require(params.Get("orgId") == "1" && params.Get("schemaVersion") == "1", "wrong platform org/schema: %s", raw)
	var panes map[string]pane
	err = json.Unmarshal([]byte(params.Get("panes")), &panes)
	require(err == nil && len(panes) == 1, "invalid platform panes: %v", err)
	p := panes["a"]
	require(p.Datasource == "loki" && len(p.Queries) == 2, "wrong platform pane: %+v", p)
	m := regexp.MustCompile(`^\{namespace="([^"]+)"\}(?: \| pod="([^"]+)")?$`).FindStringSubmatch(query)
	require(m != nil, "unexpected platform query: %s", query)
	otlp := fmt.Sprintf(`{service_name=~".+"} | k8s_namespace_name=%q`, m[1])
	if m[2] != "" { otlp += fmt.Sprintf(` | k8s_pod_name=%q`, m[2]) }
	for i, expr := range []string{query, otlp} {
		q := p.Queries[i]
		require(q.RefID == []string{"A", "B"}[i] && q.Datasource.Type == "loki" && q.Datasource.UID == "loki" && q.QueryType == "range" && q.Expr == expr, "wrong platform query: %+v, want %s", q, expr)
	}
	require(p.Range.From == from && p.Range.To == to, "wrong platform range: %+v", p.Range)
}

const alertList = "https://grafana.example.com/alerting/list?orgId=1&search=Example"

func checkAlertmanagerOrg(config slackConfig) {
	for _, labels := range []map[string]string{{}, {"tenant":"acme"}} {
		d := data{Status:"firing", Alerts:alerts{{Status:"firing", Labels:labels, Annotations:map[string]string{}}}, CommonLabels:map[string]string{"alertname":"Example"}}
		title, err := url.Parse(execute(config.TitleLink, d))
		require(err == nil && title.Path == "/alerting/list" && title.Query().Get("orgId") == "1", "wrong alert-list organization for %v: %s", labels, title)
		links := regexp.MustCompile(`<([^<>]+)\|Silence>`).FindAllStringSubmatch(execute(config.Text, d), -1)
		require(len(links) == 1, "missing Silence link for %v", labels)
		silence, err := url.Parse(links[0][1])
		require(err == nil && silence.Path == "/alerting/silence/new" && silence.Query().Get("orgId") == "1", "wrong Silence organization for %v: %s", labels, silence)
		require(silence.Query().Get("alertmanager") == "Alertmanager", "wrong Silence Alertmanager for %v: %s", labels, silence)
	}
}

func withoutDashboard(a alert) alert {
	kept := map[string]string{}
	for k, v := range a.Annotations {
		if k != "dashboard_url" { kept[k] = v }
	}
	a.Annotations = kept
	return a
}

func checkNsDash(raw, ns, from, to string) {
	u, err := url.Parse(raw)
	require(err == nil && u.Host == "grafana.example.com", "invalid namespace dashboard URL: %s", raw)
	q := u.Query()
	require(u.Path == "/d/85a562078cdf77779eaa1add43ccec1e/kubernetes-compute-resources-namespace-pods" && q.Get("orgId") == "1" && q.Get("var-namespace") == ns && q.Get("from") == from && q.Get("to") == to && len(q) == 4, "wrong namespace dashboard: %s", raw)
}

func checkTitlePriority(config slackConfig, start time.Time, from string) {
	checkMetrics(config, start, from)
	title := func(labels, annotations map[string]string) (string, string) {
		a := alert{Status:"firing", Labels:labels, Annotations:annotations, StartsAt:start}
		d := data{Status:"firing", Alerts:alerts{a}, CommonLabels:map[string]string{"alertname":"Example"}}
		return execute(config.TitleLink, d), execute(config.Text, d)
	}
	ns := map[string]string{"namespace":"platform"}
	got, text := title(ns, map[string]string{})
	checkNsDash(got, "platform", from, "now")
	require(strings.Contains(text, "|Logs>") && !strings.Contains(text, "kubernetes-compute-resources-namespace-pods"), "namespace-only alert must keep the text Logs link and not add a text dashboard link: %s", text)
	got, _ = title(map[string]string{"exported_namespace":"a b"}, map[string]string{})
	checkNsDash(got, "a b", from, "now")
	got, _ = title(ns, map[string]string{"dashboard_url":"/d/example"})
	require(got == "https://grafana.example.com/d/example", "dashboard title expected: %s", got)
	got, _ = title(ns, map[string]string{"log_filter":"|= \"boom\""})
	require(strings.Contains(got, "/explore?orgId=1"), "log_filter alert must open Logs: %s", got)
	got, _ = title(map[string]string{"namespace":"platform", "pod":"example-0"}, map[string]string{})
	require(strings.Contains(got, "/explore?orgId=1"), "non-ksm pod alert must open Logs: %s", got)
	got, _ = title(map[string]string{"namespace":"platform", "node":"node-1"}, map[string]string{})
	require(strings.Contains(got, "/d/200ac8fdbfbb74b39aff88118e4d1c2c/"), "node alert must keep the node link: %s", got)
	got, _ = title(map[string]string{}, map[string]string{})
	require(got == alertList, "cluster-scoped alert must fall back to the alert list: %s", got)
	got, text = title(map[string]string{"tenant":"acme", "namespace":"acme"}, map[string]string{})
	checkLink(got, "loki", `{service_name=~".+"} | k8s_namespace_name="acme"`, from, "now")
	require(strings.Contains(text, "<"+got+"|Logs>"), "namespace-only tenant alert must share its title and Logs link: %s", text)
	got, text = title(map[string]string{"tenant":"acme", "namespace":"acme", "horizontalpodautoscaler":"svc-worker"}, map[string]string{})
	require(strings.Contains(got, "kube_horizontalpodautoscaler_status_current_replicas") && strings.Contains(text, "<"+got+"|HPA metrics>"), "tenant HPA alert must keep the HPA metrics title link: %s", got)
	got, _ = title(map[string]string{"tenant":"acme", "namespace":"acme", "job":"node-exporter", "instance":"node-1:9100"}, map[string]string{})
	require(strings.Contains(got, "/d/7d57716318ee0dddbac5a7f451fb7753/node-exporter-nodes?") && strings.Contains(got, "var-instance=node-1%3A9100"), "tenant node-exporter alert must keep the node title link: %s", got)
	got, _ = title(map[string]string{"tenant":"acme", "namespace":"acme"}, map[string]string{"log_filter":"|= \"boom\""})
	checkLink(got, "loki", `{service_name=~".+"} | k8s_namespace_name="acme" |= "boom"`, from, "now")
	noTelemetry := map[string]string{"tenant":"acme", "namespace":"monitoring", "tenant_namespace":"acme"}
	got, text = title(noTelemetry, map[string]string{})
	checkLink(got, "loki", `{service_name=~".+"} | k8s_namespace_name="acme"`, from, "now")
	require(strings.Contains(text, "<"+got+"|Logs>") && !strings.Contains(got, "monitoring"), "no-telemetry alert must search the tenant namespace: %s", text)
	got, _ = title(map[string]string{"tenant":"unknown", "namespace":"monitoring", "tenant_namespace":"tenant-rules"}, map[string]string{})
	checkNsDash(got, "tenant-rules", from, "now")
	got, text = title(map[string]string{"tenant":"unknown", "namespace":"tenant-rules"}, map[string]string{})
	checkNsDash(got, "tenant-rules", from, "now")
	require(!strings.Contains(text, "|Logs>"), "tenant without an org must not gain Logs: %s", text)
}

func checkMetrics(config slackConfig, start time.Time, from string) {
	cases := []struct{ expr, want string }{
		{"x > 10", "x"}, {"x >= bool 1.5", "x"}, {"absent(x)", "x"}, {"absent(x == 1)", "x"},
		{"absent(a) or absent(b)", "absent(a) or absent(b)"}, {"a > b", "a > b"},
		{"x < -1", "x"}, {"x <= 1e-3", "x"}, {"x == 1", "x"}, {"x != 1", "x"},
		{"a > ( 25 / 100 )", "a"}, {"a >= bool (1 + 2 * 3 - 4 / 5)", "a"},
		{"(a > 5)", "(a > 5)"}, {"(a > (25 / 100))", "(a > (25 / 100))"},
		{"a > (b / 100)", "a > (b / 100)"}, {"a > ((25 / 100))", "a > ((25 / 100))"},
		{`x{label!=""} > 0`, `x{label!=""}`},
		{"x{label=\"é\"}\n", "x{label=\"é\"}\n"}, {"x{label=\"\\\\a\\\\v\\\\x01\"}", "x{label=\"\\\\a\\\\v\\\\x01\"}"},
		{"x\a\v\x01", "x\a\v\x01"}, {strings.Repeat("é", 1000), strings.Repeat("é", 1000)},
		{"sum(rate(x{label=\"a\\\\b\\\"é\"}[5m]))\n > 0", "sum(rate(x{label=\"a\\\\b\\\"é\"}[5m]))"},
	}
	for _, c := range cases {
		for _, labels := range []map[string]string{{}, {"tenant":"acme", "namespace":"monitoring"}, {"namespace":"acme"}, {"tenant":"acme"}} {
			for _, status := range []string{"firing", "resolved"} {
				a := alert{Status:status, GeneratorURL:"https://prometheus.example.com/graph?g0.expr="+url.QueryEscape(c.expr)+"&g0.tab=1", Labels:labels, Annotations:map[string]string{}, StartsAt:start, EndsAt:start.Add(time.Hour)}
				d := data{Status:status, Alerts:alerts{a}, CommonLabels:map[string]string{"alertname":"Example"}}
				title := execute(config.TitleLink, d)
				require(titleKind(title) == "metrics", "metric query %q must open metrics: %s", c.expr, title)
				wantOrg := "1"
				if labels["namespace"] == "acme" || (labels["tenant"] == "acme" && labels["namespace"] == "") { wantOrg = "7" }
				require(orgOf(title) == wantOrg, "metric query opens org %s, want %s", orgOf(title), wantOrg)
				p := panesOf(title)["a"]
				require(p.Datasource == "prometheus" && len(p.Queries) == 1, "wrong metric pane: %+v", p)
				q := p.Queries[0]
				require(q.Expr == c.want && q.Datasource.Type == "prometheus" && q.Datasource.UID == "prometheus" && q.QueryType == "range", "metric query %+v, want %q", q, c.want)
				to := "now"
				if status == "resolved" { to = fmt.Sprint(a.EndsAt.UnixMilli()) }
				require(p.Range.From == from && p.Range.To == to, "wrong metric range: %+v", p.Range)
				require(strings.Contains(execute(config.Text, d), "<"+title+"|Metrics>"), "missing Metrics body link")
				renderCheck("metric "+c.expr+" "+status, config, "https://grafana.example.com", d, "metrics")
			}
		}
	}
	for _, c := range []struct{ labels, annotations map[string]string }{
		{map[string]string{"namespace":"acme", "pod":"example-0"}, map[string]string{}},
		{map[string]string{"namespace":"monitoring", "node":"node-1"}, map[string]string{}},
		{map[string]string{"namespace":"acme", "horizontalpodautoscaler":"worker"}, map[string]string{}},
		{map[string]string{"tenant":"acme", "namespace":"acme"}, map[string]string{"trace_query":"{ true }"}},
		{map[string]string{"namespace":"acme"}, map[string]string{"dashboard_url":"/d/example"}},
		{map[string]string{"tenant":"acme", "namespace":"acme"}, map[string]string{"log_filter":"|= \"boom\""}},
	} {
		d := data{Status:"firing", Alerts:alerts{{Status:"firing", Labels:c.labels, Annotations:c.annotations, StartsAt:start}}, CommonLabels:map[string]string{"alertname":"Example"}}
		before := execute(config.TitleLink, d)
		d.Alerts[0].GeneratorURL = "https://prometheus.example.com/graph?g0.expr=up%3D%3D0&g0.tab=1"
		require(execute(config.TitleLink, d) == before, "metric source displaced a specific title for %v %v", c.labels, c.annotations)
		if c.labels["horizontalpodautoscaler"] != "" || c.annotations["dashboard_url"] != "" { require(!strings.Contains(execute(config.Text, d), "|Metrics>"), "HPA/dashboard alert gained generic Metrics link") }
	}
	for _, n := range []int{1, 3, 4, 10} {
		d := groupData(map[string]string{"namespace":"acme"}, map[string]string{}, "firing", n, start)
		for i := range d.Alerts { d.Alerts[i].GeneratorURL = "https://prometheus.example.com/graph?g0.expr=up" }
		require(strings.Count(execute(config.Text, d), "|Metrics>") == min(n, 3), "Metrics links must cover only the first three alerts")
	}
	mustFail("urlUnescape malformed escape", func() { execute(`{{ urlUnescape "%xz" }}`, data{}) })
	for _, source := range []string{"", "https://loki.example.com/explore?left=up", "https://prometheus.example.com/graph?g0.expr=%xz", "https://prometheus.example.com/graph?g0.expr=%", "https://prometheus.example.com/graph?g0.expr=", "https://prometheus.example.com/graph?g0.expr="+strings.Repeat("x", 1001)} {
		d := data{Status:"firing", Alerts:alerts{{Status:"firing", GeneratorURL:source, Labels:map[string]string{}, Annotations:map[string]string{}, StartsAt:start}}, CommonLabels:map[string]string{"alertname":"Example"}}
		renderCheck("metric fallback "+source, config, "https://grafana.example.com", d, "alert list")
		require(!strings.Contains(execute(config.Text, d), "|Metrics>"), "unexpected fallback Metrics link")
	}
}

func groupOf(count int, labels map[string]string, start time.Time) data {
	var items alerts
	for i := 0; i < count; i++ {
		l := map[string]string{}
		for k, v := range labels { l[k] = v }
		l["pod"] = fmt.Sprintf("example-%d", i)
		items = append(items, alert{Status:"firing", Labels:l, Annotations:map[string]string{"summary":"Example", "runbook_url":"https://example.com/runbook", "dashboard_url":"/d/example"}, StartsAt:start.Add(time.Duration(count-i) * time.Minute), EndsAt:start.Add(time.Duration(30+(i*7)%11) * time.Minute)})
	}
	common := map[string]string{"alertname":"Example"}
	if labels["namespace"] != "" { common["namespace"] = labels["namespace"] }
	return data{Status:"firing", Alerts:items, CommonLabels:common}
}

func checkGroupLinks(config slackConfig, start time.Time, from string) {
	groupLink := regexp.MustCompile(`<([^<>]+)\|Logs \(all (\d+) alerts\)>`)
	earliest := fmt.Sprint(start.Add(time.Minute - 15*time.Minute).UnixMilli())
	tenant := execute(config.Text, groupOf(4, map[string]string{"tenant":"acme", "namespace":"acme"}, start))
	found := groupLink.FindAllStringSubmatch(tenant, -1)
	require(len(found) == 1 && found[0][2] == "4", "tenant group link count: %s", tenant)
	checkLink(found[0][1], "loki", `{service_name=~".+"} | k8s_namespace_name="acme"`, earliest, "now")
	require(!strings.Contains(found[0][1], "k8s_pod_name") && !strings.Contains(tenant[strings.Index(tenant, "Logs (all"):], "example-"), "group link kept pod filter: %s", tenant)
	require(len(groupLink.FindAllStringSubmatch(execute(config.Text, groupOf(3, map[string]string{"tenant":"acme", "namespace":"acme"}, start)), -1)) == 0, "3-alert group got a group link")
	platform := execute(config.Text, groupOf(4, map[string]string{"namespace":"platform"}, start))
	found = groupLink.FindAllStringSubmatch(platform, -1)
	require(len(found) == 1, "platform group link count: %s", platform)
	checkPlatformLink(found[0][1], `{namespace="platform"}`, earliest, "now")
	require(len(groupLink.FindAllStringSubmatch(execute(config.Text, groupOf(4, map[string]string{}, start)), -1)) == 0, "group without namespace got a link")
	mixed := groupOf(4, map[string]string{"tenant":"acme"}, start)
	for i := range mixed.Alerts { mixed.Alerts[i].Labels["namespace"] = fmt.Sprintf("ns-%d", i) }
	require(len(groupLink.FindAllStringSubmatch(execute(config.Text, mixed), -1)) == 0, "mixed-namespace group got a link")
	silent := groupOf(4, map[string]string{"tenant":"acme", "namespace":"monitoring", "tenant_namespace":"acme"}, start)
	silent.CommonLabels["tenant_namespace"] = "acme"
	found = groupLink.FindAllStringSubmatch(execute(config.Text, silent), -1)
	require(len(found) == 1, "no-telemetry group link count: %d", len(found))
	checkLink(found[0][1], "loki", `{service_name=~".+"} | k8s_namespace_name="acme"`, earliest, "now")
	delete(silent.CommonLabels, "tenant_namespace")
	silent.Alerts[1].Labels["tenant_namespace"] = "acme-other"
	require(len(groupLink.FindAllStringSubmatch(execute(config.Text, silent), -1)) == 0, "mixed-tenant-namespace group got a link")
	resolved := groupOf(4, map[string]string{"tenant":"acme", "namespace":"acme"}, start)
	resolved.Status = "resolved"
	var latest time.Time
	for i := range resolved.Alerts {
		resolved.Alerts[i].Status = "resolved"
		if resolved.Alerts[i].EndsAt.After(latest) { latest = resolved.Alerts[i].EndsAt }
	}
	require(!resolved.Alerts[0].EndsAt.Equal(latest), "fixture needs a non-maximal first EndsAt")
	found = groupLink.FindAllStringSubmatch(execute(config.Text, resolved), -1)
	require(len(found) == 1, "resolved group link count")
	checkLink(found[0][1], "loki", `{service_name=~".+"} | k8s_namespace_name="acme"`, earliest, fmt.Sprint(latest.UnixMilli()))
	six := execute(config.Text, groupOf(6, map[string]string{"tenant":"acme", "namespace":"acme"}, start))
	require(len(six) < 3500, "6-alert message too long: %d", len(six))
	require(len(groupLink.FindAllStringSubmatch(six, -1)) == 1, "6-alert group link count")
}

func checkHpaLinks(config slackConfig) {
	start := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	baseline := loadLive(chart + "/files/tests/slack-pre-hpa-baseline.json")
	baseline.Text = strings.ReplaceAll(baseline.Text, "/alerting/silence/new?", "/alerting/silence/new?orgId=1&")
	baseline.Text = strings.ReplaceAll(baseline.Text, "&alertmanager=alertmanager&", "&alertmanager=Alertmanager&")
	for _, labels := range []map[string]string{
		{"namespace": "platform", "pod": "example-0"},
		{"alertname": "KubeNodeNotReady", "node": "node /example", "namespace": "monitoring", "pod": "metrics-0"},
	} {
		d := data{Status: "firing", CommonLabels: map[string]string{"alertname": "Example"}, Alerts: alerts{{Status: "firing", Labels: labels, Annotations: map[string]string{}, StartsAt: start}}}
		require(execute(config.TitleLink, d) == execute(baseline.TitleLink, d), "non-HPA title changed: %v", labels)
		require(execute(config.Text, d) == execute(baseline.Text, d), "non-HPA text changed: %v", labels)
	}
	for _, fixture := range []struct{ namespace, org, hpa string }{
		{namespace: "acme", org: "7", hpa: "svc-worker"},
		{namespace: "tenant-rules", org: "1", hpa: "svc-worker"},
		{namespace: "acme", org: "7", hpa: "keda-hpa-svc-worker"},
	} {
		d := data{Status: "firing", CommonLabels: map[string]string{"alertname": "KubeHpaMaxedOut"}, Alerts: alerts{{
			Status: "firing", StartsAt: start, Annotations: map[string]string{},
			Labels: map[string]string{"alertname": "KubeHpaMaxedOut", "namespace": fixture.namespace, "horizontalpodautoscaler": fixture.hpa, "pod": "kube-state-metrics-abc-xyz", "job": "kube-state-metrics"},
		}}}
		text := execute(config.Text, d)
		links := map[string]string{}
		for _, link := range linkRe.FindAllStringSubmatch(text, -1) { links[link[2]] = link[1] }
		require(links["HPA metrics"] == execute(config.TitleLink, d), "HPA title and metrics must agree: %s", text)
		for _, kind := range []string{"HPA metrics", "Logs", "Logs (main)"} {
			if kind == "Logs (main)" && fixture.org == "1" { require(links[kind] == "", "unexpected main logs"); continue }
			u, err := url.Parse(links[kind])
			require(err == nil && u.Host == "grafana.example.com" && u.Path == "/explore", "missing HPA %s Explore link: %s", kind, text)
			org := fixture.org
			if kind == "Logs (main)" { org = "1" }
			require(u.Query().Get("orgId") == org && u.Query().Get("schemaVersion") == "1", "wrong HPA org/schema: %s", u)
			var panes map[string]pane
			require(json.Unmarshal([]byte(u.Query().Get("panes")), &panes) == nil && len(panes) == 1, "invalid HPA panes: %s", u)
			p := panes["a"]
			require(p.Range.From == fmt.Sprint(start.Add(-15*time.Minute).UnixMilli()) && p.Range.To == "now", "wrong HPA time range: %+v", p)
			if kind == "HPA metrics" {
				require(p.Datasource == "prometheus" && len(p.Queries) == 4, "wrong HPA metrics pane: %+v", p)
				for i, metric := range []string{"status_current_replicas", "status_desired_replicas", "spec_max_replicas", "spec_min_replicas"} {
					q := p.Queries[i]
					want := fmt.Sprintf(`kube_horizontalpodautoscaler_%s{horizontalpodautoscaler=%q,namespace=%q}`, metric, fixture.hpa, fixture.namespace)
					require(q.Expr == want && q.RefID == []string{"A", "B", "C", "D"}[i] && q.Datasource.Type == "prometheus" && q.Datasource.UID == "prometheus" && q.QueryType == "range", "wrong HPA metric: %+v, want %s", q, want)
				}
			} else {
				wantCount := 2
				if org != "1" { wantCount = 1 }
				require(p.Datasource == "loki" && len(p.Queries) == wantCount, "wrong HPA logs pane: %+v", p)
				for i, q := range p.Queries {
					selector := fmt.Sprintf(`{service_name=~".+"} | k8s_namespace_name=%q`, fixture.namespace)
					if org == "1" && i == 0 { selector = fmt.Sprintf(`{namespace=%q}`, fixture.namespace) }
					want := selector + ` | pod=~"^svc-worker-[a-z0-9]{8,10}-[a-z0-9]{5}$" or k8s_pod_name=~"^svc-worker-[a-z0-9]{8,10}-[a-z0-9]{5}$"`
					require(q.Expr == want && q.Datasource.Type == "loki" && q.Datasource.UID == "loki" && q.QueryType == "range", "unscoped HPA logs: %+v, want %s", q, want)
					matches := regexp.MustCompile(`(?:pod|k8s_pod_name)=~"([^"]+)"`).FindAllStringSubmatch(q.Expr, -1)
					require(len(matches) == 2, "missing HPA pod regexes: %s", q.Expr)
					for _, match := range matches {
						r := regexp.MustCompile(match[1])
						require(r.MatchString("svc-worker-5bc6d7c5c9-abcde") && !r.MatchString("svc-worker-general-5bc6d7c5c9-abcde") && !r.MatchString("other-svc-worker-5bc6d7c5c9-abcde") && !r.MatchString("svc-worker-5bc6d7c5c9-abcde-extra"), "HPA regex admits sibling or rejects workload: %s", match[1])
					}
				}
			}
			fmt.Printf("HPA %s/%s: %s?orgId=%s&schemaVersion=1&panes=%s\n", fixture.namespace, kind, u.Scheme+"://"+u.Host+u.Path, org, u.Query().Get("panes"))
		}
	}
	fmt.Println("HPA links PASS: 3 fixtures, 8 decoded links, sibling regex guards")
}

func main() {
	require(len(os.Args) == 2, "expected chart path argument")
	chart = os.Args[1]
	if path := os.Getenv("SLACK_LIVE_CONFIG"); path != "" {
		var expected map[string]string
		if file := os.Getenv("SLACK_EXPECTED_ORGS"); file != "" {
			b, err := os.ReadFile(file)
			require(err == nil && json.Unmarshal(b, &expected) == nil, "SLACK_EXPECTED_ORGS must be a JSON object of namespace to orgId")
		}
		runLive(path, expected, os.Getenv("SLACK_MATRIX") != "", "live config")
		return
	}
	values := `{
		"cluster":{"name":"acme"}, "grafana":{"domain":"grafana.example.com","sso":{"provider":"keycloak","keycloak":{"url":"https://sso.example.com","realm":"acme","clientId":"grafana","admin":["sre"],"member":[]}}},
		"tenants":[{"id":"acme","namespaces":["acme"],"port":4320,"htpasswdSecret":{"name":"acme-otlp","key":"htpasswd"},"grafana":{"orgId":7,"podDashboard":true,"viewers":["acme-viewers"]}},
		{"id":"unknown","namespaces":["tenant-receiver"],"ruleNamespaces":["tenant-rules"],"receivers":[{"name":"default","port":4321,"namespaces":["tenant-receiver"],"htpasswdSecret":{"name":"unknown-otlp","key":"htpasswd"}}]},
		{"id":"link-only","port":4322,"htpasswdSecret":{"name":"link-only-otlp","key":"htpasswd"},"grafana":{"linkOrgId":7}},
		{"id":"quiet","namespaces":["quiet"],"port":4323,"htpasswdSecret":{"name":"quiet-otlp","key":"htpasswd"},"grafana":{"linkOrgId":7,"tenantLogsLink":false}}],
		"alerting":{"slack":{"enabled":true,"tenantRoutes":[{"name":"acme","matchers":{"tenant":"acme"},"channel":"#alerts","secretName":"acme-slack","secretKey":"url"}]}}
	}`
	encoded := childValues(values)
	receivers := slackReceivers(encoded)
	shared := sharedConfig(receivers)
	checkAlertmanagerOrg(shared)
	checkHpaLinks(shared)
	brokenHpa := shared
	brokenHpa.Text = strings.ReplaceAll(shared.Text, "^%s-[a-z0-9]{8,10}-[a-z0-9]{5}$", "%s-[a-z0-9]{8,10}-[a-z0-9]{5}$")
	require(brokenHpa.Text != shared.Text, "HPA mutation did not change the rendered template")
	mustFail("HPA missing pod regex anchor", func() { checkHpaLinks(brokenHpa) })
	fmt.Println("HPA mutation PASS: missing pod regex anchor rejected; original template unchanged")
	checkHpaLinks(shared)
	matrixRules, _ := loadRules(chart)
	lookups := parseLookup(shared)
	matrixFixtures := runMatrix(shared, "https://grafana.example.com", lookups, matrixRules, os.Getenv("SLACK_MATRIX") != "")
	fmt.Printf("Slack matrix PASS (chart render): %s, 0 skipped, %d fixtures rendered\n", loadedSummary(matrixRules), matrixFixtures)

	rules := render(`{}`, "--set", "mode=addon", "--set", "addon=serviceRules", "--set", "alerting.rules.services.latencyP95.warning=1.25")
	var groups []struct { Rules []struct { Alert string; Labels map[string]string; Annotations map[string]string } }
	extract(rules, ".spec.groups", &groups)
	annotations := map[string]map[string]string{}
	for _, group := range groups {
		for _, rule := range group.Rules {
			if rule.Labels["severity"] == "warning" { annotations[rule.Alert] = rule.Annotations }
		}
	}
	start := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	end := start.Add(20 * time.Minute)
	from := fmt.Sprint(start.Add(-15 * time.Minute).UnixMilli())
	type fixture struct { name, status string; labels map[string]string; rule, logs, traces, mainLogs string }
	fixtures := []fixture{
		{"platform pod", "firing", map[string]string{"namespace":"platform", "pod":"example-0"}, "ServiceLatencyHigh", `{namespace="platform"} | pod="example-0"`, "", ""},
		{"platform namespace", "resolved", map[string]string{"namespace":"platform"}, "", `{namespace="platform"}`, "", ""},
		{"tenant namespace with link org", "firing", map[string]string{"namespace":"acme", "pod":"example-0"}, "", `{service_name=~".+"} | k8s_namespace_name="acme" | pod="example-0" or k8s_pod_name="example-0"`, "", `{namespace="acme"} | pod="example-0"`},
		{"tenant namespace with link org, no pod", "resolved", map[string]string{"namespace":"acme"}, "", `{service_name=~".+"} | k8s_namespace_name="acme"`, "", `{namespace="acme"}`},
		{"tenant rule namespace without link org", "firing", map[string]string{"namespace":"tenant-rules"}, "", `{namespace="tenant-rules"}`, "", ""},
		{"tenant receiver namespace without link org", "firing", map[string]string{"namespace":"tenant-receiver", "pod":"example-0"}, "", `{namespace="tenant-receiver"} | pod="example-0"`, "", ""},
		{"tenant logs link off", "firing", map[string]string{"namespace":"quiet", "pod":"example-0"}, "", `{namespace="quiet"} | pod="example-0"`, "", ""},
		{"tenant logs link off keeps tenant alerts", "firing", map[string]string{"tenant":"quiet", "service":"service-example"}, "", `{service_name="service-example"}`, "", ""},
		{"no namespace or tenant","firing", map[string]string{}, "", "", "", ""},
		{"exported namespace only", "firing", map[string]string{"exported_namespace":"platform", "name":"example"}, "", `{namespace="platform"}`, "", ""},
		{"stack alert pod", "firing", map[string]string{"namespace":"monitoring", "pod":"alloy-a"}, "", `{namespace="monitoring"} | pod="alloy-a"`, "", ""},
		{"kube-state-metrics pod omitted", "firing", map[string]string{"namespace":"example-ns", "pod":"kube-prometheus-stack-kube-state-metrics-6d8f7c9b5-x2k4q", "job":"kube-state-metrics"}, "", `{namespace="example-ns"}`, "", ""},
		{"link-only tenant","firing", map[string]string{"tenant":"link-only", "service":"service-example"}, "ServiceLatencyHigh", `{service_name="service-example"}`, `{resource.service.name="service-example" && kind=server && duration>1.25s}`, ""},
		{"namespaced latency", "firing", map[string]string{"tenant":"acme", "service":"service-example", "namespace":"acme"}, "ServiceLatencyHigh", `{service_name="service-example"} | k8s_namespace_name="acme"`, `{resource.service.name="service-example" && (resource.k8s.namespace.name="acme" || resource.service.namespace="acme") && kind=server && duration>1.25s}`, ""},
		{"namespaced error", "resolved", map[string]string{"tenant":"acme", "service":"service-example", "namespace":"other"}, "ServiceErrorRateHigh", `{service_name="service-example"} | k8s_namespace_name="other" | detected_level=~"error|fatal|critical"`, `{resource.service.name="service-example" && (resource.k8s.namespace.name="other" || resource.service.namespace="other") && status=error && kind=server}`, ""},
		{"latency firing", "firing", map[string]string{"tenant":"acme", "service":"service-example"}, "ServiceLatencyHigh", `{service_name="service-example"}`, `{resource.service.name="service-example" && kind=server && duration>1.25s}`, ""},
		{"error resolved", "resolved", map[string]string{"tenant":"acme", "service":"service-example"}, "ServiceErrorRateHigh", `{service_name="service-example"} | detected_level=~"error|fatal|critical"`, `{resource.service.name="service-example" && status=error && kind=server}`, ""},
		{"pod", "firing", map[string]string{"tenant":"acme", "namespace":"acme", "pod":"service-example-0", "service":"ignored"}, "", `{service_name=~".+"} | k8s_namespace_name="acme" | pod="service-example-0" or k8s_pod_name="service-example-0"`, "", ""},
		{"tenant without org", "firing", map[string]string{"tenant":"unknown", "service":"service-example"}, "ServiceLatencyHigh", "", "", ""},
		{"no tenant", "firing", map[string]string{"service":"service-example"}, "ServiceLatencyHigh", "", "", ""},
		{"unlisted tenant", "firing", map[string]string{"tenant":"unlisted", "service":"service-example"}, "ServiceLatencyHigh", "", "", ""},
		{"no selector", "firing", map[string]string{"tenant":"acme"}, "", "", "", ""},
		{"scrape service", "firing", map[string]string{"tenant":"acme", "namespace":"acme", "service":"service-example"}, "", `{service_name=~".+"} | k8s_namespace_name="acme"`, "", ""},
		{"escaped service", "firing", map[string]string{"tenant":"acme", "service":"service-\"example\\line\n"}, "", "{service_name=\"service-\\\"example\\\\line\\n\"}", "", ""},
	}
	linkPattern := regexp.MustCompile(`<([^<>]+)\|(Logs|Logs \(main\)|Traces)>`)
	count := 0
	for _, r := range receivers {
		for _, config := range r.SlackConfigs {
			count++
			for _, f := range fixtures {
				a := alert{Status:f.status, Labels:f.labels, StartsAt:start, EndsAt:end, Annotations:map[string]string{"summary":"Example", "runbook_url":"https://example.com/runbook", "dashboard_url":"/d/example"}}
				if f.rule != "" {
					rule := annotations[f.rule]
					require(rule != nil, "missing rule %s", f.rule)
					for _, key := range []string{"trace_query", "log_filter", "service_namespace"} {
						if source := rule[key]; source != "" { a.Annotations[key] = execute(`{{ $labels := . }}` + source, f.labels) }
					}
				}
				d := data{Status:f.status, Alerts:alerts{a}, CommonLabels:map[string]string{"alertname":"Example"}}
				text := execute(config.Text, d)
				title := execute(config.TitleLink, d)
				to := "now"
				if f.status == "resolved" { to = fmt.Sprint(end.UnixMilli()) }
				links := linkPattern.FindAllStringSubmatch(text, -1)
				want := 0
				if f.logs != "" { want++ }
				if f.mainLogs != "" { want++ }
					if f.traces != "" { want++ }
				require(len(links) == want, "%s/%s: wrong links: %s", r.Name, f.name, text)
				for _, link := range links {
					require(strings.Contains(text, "|Dashboard> · <"), "Explore links moved off context line: %s", text)
					if link[2] == "Logs" { checkLink(link[1], "loki", f.logs, from, to) } else if link[2] == "Logs (main)" { checkLink(link[1], "loki", f.mainLogs, from, to) } else { checkLink(link[1], "tempo", f.traces, from, to) }
				}
				noDash := withoutDashboard(a)
				specific := f.logs != "" && (f.labels["tenant"] != "" || (f.labels["pod"] != "" && !strings.Contains(f.labels["pod"], "kube-state-metrics-")) || a.Annotations["log_filter"] != "")
				checkTitle := func(got string, dashboard bool, until string) {
					switch {
					case f.traces != "": checkLink(got, "tempo", f.traces, from, until)
					case dashboard: require(got == "https://grafana.example.com/d/example", "%s: dashboard title expected: %s", f.name, got)
					case specific: checkLink(got, "loki", f.logs, from, until)
					case f.labels["namespace"] != "" || f.labels["exported_namespace"] != "":
							ns := f.labels["namespace"]
							if ns == "" { ns = f.labels["exported_namespace"] }
							checkNsDash(got, ns, from, until)
						default: require(got == alertList, "%s: fallback failed: %s", f.name, got)
					}
				}
				checkTitle(title, true, to)
				checkTitle(execute(config.TitleLink, data{Status:f.status, Alerts:alerts{noDash}, CommonLabels:d.CommonLabels}), false, to)
				require(strings.Contains(text, "`cluster=acme") && strings.Contains(text, "|Runbook>") && strings.Contains(text, "|Dashboard>") && strings.Contains(text, "|Silence>"), "existing links/context missing: %s", text)
				if f.logs != "" {
					d.Alerts = alerts{a, a, a, a}
					groupText := execute(config.Text, d)
					require(len(linkPattern.FindAllStringSubmatch(groupText, -1)) == 3*want, "group link limit failed: %s", groupText)
					require(strings.Count(groupText, "*Example*") == 4, "group dropped alert text: %s", groupText)
					require(execute(config.TitleLink, d) == title, "group changed title link")
					resolved := noDash
					resolved.Status = "resolved"
					firing := noDash
					firing.Status = "firing"
					d.Status = "firing"
					d.Alerts = alerts{resolved, firing}
					checkTitle(execute(config.TitleLink, d), false, "now")
				}
			}
		}
	}
	for _, r := range receivers {
		for _, config := range r.SlackConfigs {
			for _, labels := range []map[string]string{
				{"job":"node-exporter", "instance":"10.0.0.1:9100"},
				{"alertname":"KubeNodeNotReady", "node":"node /example", "namespace":"monitoring", "pod":"metrics-0"},
			} {
				for _, status := range []string{"firing", "resolved"} {
					a := alert{Status:status, Labels:labels, Annotations:map[string]string{"summary":"Node alert", "runbook_url":"https://example.com/runbook"}, StartsAt:start, EndsAt:end}
					d := data{Status:status, Alerts:alerts{a}, CommonLabels:map[string]string{"alertname":"Example"}}
					title := execute(config.TitleLink, d)
					u, err := url.Parse(title)
					require(err == nil && u.Host == "grafana.example.com", "invalid node URL: %s", title)
					path, variable, selector := "/d/7d57716318ee0dddbac5a7f451fb7753/node-exporter-nodes", "var-instance", labels["instance"]
					if labels["node"] != "" { path, variable, selector = "/d/200ac8fdbfbb74b39aff88118e4d1c2c/kubernetes-compute-resources-node-pods", "var-node", labels["node"] }
					to := "now"
					if status == "resolved" { to = fmt.Sprint(end.UnixMilli()) }
					q := u.Query()
					require(u.Path == path && q.Get("orgId") == "1" && q.Get(variable) == selector && q.Get("from") == from && q.Get("to") == to && len(q) == 4, "wrong node destination/window: %s", title)
					text := execute(config.Text, d)
					require(strings.Contains(text, "|Runbook> · <" + title + "|Node>") && !strings.Contains(text, "|Logs>"), "wrong node context: %s", text)
					d.Alerts = alerts{a, a, a, a}
					require(strings.Count(execute(config.Text, d), "|Node>") == 3, "node cap failed")
					resolved, firing := a, a
					resolved.Status, firing.Status = "resolved", "firing"
					d.Alerts = alerts{resolved, firing}
					require(strings.HasSuffix(execute(config.TitleLink, d), "&to=now"), "node title did not select firing alert")
					a.Annotations["dashboard_url"] = "/d/existing"
					d.Alerts = alerts{a}
					require(!strings.Contains(execute(config.Text, d), "|Node>") && strings.Contains(execute(config.Text, d), "|Dashboard>"), "dashboard annotation did not suppress node link")
				}
			}
			tenant := alert{Status:"firing", Labels:map[string]string{"tenant":"acme", "node":"example", "namespace":"acme", "pod":"example-0"}, Annotations:map[string]string{}, StartsAt:start}
			d := data{Alerts:alerts{tenant}, CommonLabels:map[string]string{"alertname":"Example"}}
			text := execute(config.Text, d)
			require(!strings.Contains(text, "|Node>") && strings.Contains(text, "|Logs>"), "tenant node changed logs: %s", text)
			checkLink(execute(config.TitleLink, d), "loki", `{service_name=~".+"} | k8s_namespace_name="acme" | pod="example-0" or k8s_pod_name="example-0"`, from, "now")
			checkTitlePriority(config, start, from)
			checkGroupLinks(config, start, from)
		}
	}
	require(count == 3, "expected shared, tenant and unrouted receivers, got %d", count)
	receivers = slackReceivers(encoded, "--set", "grafana.domain=")
	for _, r := range receivers {
		for _, config := range r.SlackConfigs {
			require(config.TitleLink == "" && !strings.Contains(config.Text, "/explore?"), "domain-less receiver retained Explore")
			execute(config.Text, data{Alerts:alerts{{Labels:map[string]string{"tenant":"acme", "service":"service-example"}, Annotations:map[string]string{}, StartsAt:start, Status:"firing"}}})
		}
	}
	checkLiveFixture(false)
	fmt.Println("Slack links PASS: parent/child values, 3 receivers, firing/resolved ranges, selectors, escaping, fallbacks and missing domain")
}
