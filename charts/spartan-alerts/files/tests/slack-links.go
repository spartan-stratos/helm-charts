package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"text/template"
	"time"
)

type Alert struct {
	Status              string
	Labels, Annotations map[string]string
	StartsAt, EndsAt    time.Time
}
type Alerts []Alert

func (a Alerts) Firing() Alerts {
	var out Alerts
	for _, v := range a {
		if v.Status == "firing" {
			out = append(out, v)
		}
	}
	return out
}

type Data struct {
	Status       string
	Alerts       Alerts
	CommonLabels map[string]string
}
type Config struct{ TitleLink, Text string }

func must(err error) {
	if err != nil {
		panic(err)
	}
}
func check(ok bool, message string) {
	if !ok {
		panic(message)
	}
}
func command(input []byte, name string, args ...string) []byte {
	c := exec.Command(name, args...)
	c.Stdin = bytes.NewReader(input)
	c.Stderr = os.Stderr
	out, err := c.Output()
	must(err)
	return out
}
func configs(raw []byte) []Config {
	out := command(raw, "yq", "-o=json", ".spec.receivers[0].slackConfigs[0]")
	decoder := json.NewDecoder(bytes.NewReader(out))
	var result []Config
	for {
		var c *Config
		err := decoder.Decode(&c)
		if err == io.EOF {
			break
		}
		must(err)
		if c != nil {
			result = append(result, *c)
		}
	}
	check(len(result) == 1, "expected the namespace receiver")
	return result
}
func execute(source string, data Data) string {
	t, err := template.New("slack").Funcs(template.FuncMap{"toUpper": strings.ToUpper, "urlquery": template.URLQueryEscaper, "match": regexp.MatchString, "reReplaceAll": func(pattern, repl, text string) string {
		return regexp.MustCompile(pattern).ReplaceAllString(text, repl)
	}}).Parse(source)
	must(err)
	var out bytes.Buffer
	must(t.Execute(&out, data))
	return out.String()
}
func link(raw string, a Alert, kind string) {
	u, err := url.Parse(raw)
	must(err)
	q := u.Query()
	check(u.Scheme == "https" && u.Host == "grafana.example.test" && u.Path == "/explore", "Explore destination")
	check(q.Get("orgId") == "7" && q.Get("schemaVersion") == "1", "org or schema")
	var panes map[string]struct {
		Datasource string
		Queries    []struct {
			RefID                  string
			Datasource             struct{ Type, UID string }
			Expr, Query, QueryType string
		}
		Range struct{ From, To string }
	}
	must(json.Unmarshal([]byte(q.Get("panes")), &panes))
	p := panes["a"]
	check(p.Datasource == kind && len(p.Queries) == 1, "pane datasource")
	query := p.Queries[0]
	check(query.RefID == "A" && query.Datasource.Type == kind && query.Datasource.UID == kind, "query datasource")
	service := a.Labels["service"]
	if service == "" {
		service = "service-example"
	}
	if kind == "tempo" {
		expected := fmt.Sprintf("{resource.service.name=%q && (resource.k8s.namespace.name=%q || resource.service.namespace=%q) && kind=server && status=error}", service, "acme", "acme")
		if a.Annotations["trace_query"] != "" {
			expected = a.Annotations["trace_query"]
		} else if a.Labels["http_route"] != "" {
			expected = fmt.Sprintf("{resource.service.name=%q && (resource.k8s.namespace.name=%q || resource.service.namespace=%q) && kind=server && span.http.route=%q}", service, "acme", "acme", a.Labels["http_route"])
		}
		check(query.QueryType == "traceql" && query.Query == expected, "trace query")
	} else {
		expected := fmt.Sprintf("{service_name=%q} | k8s_namespace_name=%q", service, "acme")
		if selector := a.Annotations["explore_log_selector"]; selector != "" && a.Labels["pod"] == "" {
			expected = selector
			check(strings.HasPrefix(query.Expr, expected), "Logs link ignores explore_log_selector")
		}
		if isKSM(a) {
			expected = fmt.Sprintf("{service_name=~\".+\"} | k8s_namespace_name=%q", "acme")
		} else if a.Labels["pod"] != "" {
			expected = fmt.Sprintf("{service_name=~\".+\"} | k8s_namespace_name=%q | pod=%q or k8s_pod_name=%q", "acme", a.Labels["pod"], a.Labels["pod"])
		}
		if pattern := a.Annotations["explore_log_filter"]; pattern != "" {
			expected += fmt.Sprintf(" |~ %q", pattern)
		}
		if levels := a.Annotations["explore_log_level"]; levels != "" {
			expected += fmt.Sprintf(" | detected_level=~%q", levels)
		}
		check(query.QueryType == "range" && query.Expr == expected, "log query")
		if a.Annotations["explore_log_filter"] == "" {
			payload := fmt.Sprintf("{\"a\":{\"datasource\":\"loki\",\"queries\":[{\"refId\":\"A\",\"datasource\":{\"type\":\"loki\",\"uid\":\"loki\"},\"expr\":%q,\"queryType\":\"range\"}],\"range\":{\"from\":%q,\"to\":%q}}}", expected, p.Range.From, p.Range.To)
			check(raw == "https://grafana.example.test/explore?orgId=7&schemaVersion=1&panes="+url.QueryEscape(payload), "unfiltered Logs link bytes changed")
		}
	}
	to := "now"
	if a.Status == "resolved" {
		to = strconv.FormatInt(a.EndsAt.UnixMilli(), 10)
	}
	check(p.Range.From == strconv.FormatInt(a.StartsAt.Add(-15*time.Minute).UnixMilli(), 10) && p.Range.To == to, "time range")
}
func metricsLink(raw string, a Alert) {
	u, err := url.Parse(raw)
	must(err)
	q := u.Query()
	check(u.Host == "grafana.example.test" && u.Path == "/explore" && q.Get("orgId") == "7", "metrics destination")
	var panes map[string]struct {
		Datasource string
		Queries    []struct {
			RefID      string
			Datasource struct{ Type, UID string }
			Expr       string
			QueryType  string
		}
		Range struct{ From, To string }
	}
	must(json.Unmarshal([]byte(q.Get("panes")), &panes))
	p := panes["a"]
	ns := a.Labels["namespace"]
	if ns == "" {
		ns = "acme"
	}
	var want []string
	if e := a.Annotations["explore_expr"]; e != "" {
		want = []string{e}
	} else if h := a.Labels["horizontalpodautoscaler"]; h != "" {
		sel := fmt.Sprintf("{horizontalpodautoscaler=%q,namespace=%q}", h, ns)
		want = []string{"kube_horizontalpodautoscaler_status_current_replicas" + sel, "kube_horizontalpodautoscaler_status_desired_replicas" + sel, "kube_horizontalpodautoscaler_spec_max_replicas" + sel}
	} else {
		sel := fmt.Sprintf("alertname=%q", a.Labels["alertname"])
		if n := a.Labels["namespace"]; n != "" {
			sel += fmt.Sprintf(",namespace=%q", n)
		}
		if s := a.Labels["service"]; s != "" {
			sel += fmt.Sprintf(",service=%q", s)
		}
		want = []string{"ALERTS{" + sel + "}"}
	}
	check(p.Datasource == "prometheus" && len(p.Queries) == len(want), "metrics query count")
	for i, e := range want {
		query := p.Queries[i]
		check(query.RefID == string(rune('A'+i)) && query.Datasource.Type == "prometheus" && query.Datasource.UID == "prometheus" && query.QueryType == "range" && query.Expr == e, fmt.Sprintf("metrics query: got %q want %q", query.Expr, e))
	}
	to := "now"
	if a.Status == "resolved" {
		to = strconv.FormatInt(a.EndsAt.UnixMilli(), 10)
	}
	check(p.Range.From == strconv.FormatInt(a.StartsAt.Add(-15*time.Minute).UnixMilli(), 10) && p.Range.To == to, "metrics time range")
}
func isKSM(a Alert) bool { return strings.Contains(a.Labels["pod"], "kube-state-metrics-") }
func dashboardLink(raw string, a Alert) {
	suffix := "?orgId=7"
	if strings.Contains(a.Annotations["dashboard_url"], "orgId=") {
		suffix = ""
	} else if strings.Contains(a.Annotations["dashboard_url"], "?") {
		suffix = "&orgId=7"
	}
	check(raw == "https://grafana.example.test"+a.Annotations["dashboard_url"]+suffix, "dashboard destination")
}
func platformLink(raw string, a Alert) {
	u, err := url.Parse(raw)
	must(err)
	q := u.Query()
	check(u.Host == "grafana.example.test" && u.Path == "/explore" && q.Get("orgId") == "1" && q.Get("schemaVersion") == "1", "platform destination")
	var panes map[string]struct {
		Datasource string
		Queries    []struct{ Expr string }
		Range      struct{ From, To string }
	}
	must(json.Unmarshal([]byte(q.Get("panes")), &panes))
	p := panes["a"]
	expected := `{namespace="acme"}`
	if a.Labels["pod"] != "" && !isKSM(a) {
		expected += fmt.Sprintf(" | pod=%q", a.Labels["pod"])
	}
	check(p.Datasource == "loki" && len(p.Queries) == 1 && p.Queries[0].Expr == expected, "platform log query")
	to := "now"
	if a.Status == "resolved" {
		to = strconv.FormatInt(a.EndsAt.UnixMilli(), 10)
	}
	check(p.Range.From == strconv.FormatInt(a.StartsAt.Add(-15*time.Minute).UnixMilli(), 10) && p.Range.To == to, "platform time range")
}
func titleLink(raw string, a Alert, platform bool) {
	switch {
	case a.Annotations["trace_query"] != "":
		link(raw, a, "tempo")
	case a.Annotations["dashboard_url"] != "":
		dashboardLink(raw, a)
	case a.Annotations["explore_expr"] != "" || a.Labels["horizontalpodautoscaler"] != "":
		metricsLink(raw, a)
	case a.Labels["service"] != "" && a.Labels["pod"] == "":
		link(raw, a, "tempo")
	case platform:
		platformLink(raw, a)
	default:
		link(raw, a, "loki")
	}
}
func main() {
	args := []string{"template", "test", "charts/spartan-alerts", "--namespace", "acme", "--set", "service.name=service-example", "--set", "grafanaUrl=https://grafana.example.test", "-s", "templates/alertmanager.yaml"}
	for _, value := range []string{"", "null"} {
		out, err := exec.Command("helm", append(args, "--set", "grafanaOrgId="+value)...).CombinedOutput()
		check(err != nil && strings.Contains(string(out), "grafanaOrgId is required for Slack evidence links"), "missing org must fail: "+value)
	}
	enabled := command(nil, "helm", append(args, "--set", "grafanaOrgId=7")...)
	for _, value := range []string{"0", "-1", "1.5", "true", "abc"} {
		c := exec.Command("helm", append(args, "--set", "grafanaOrgId="+value)...)
		out, err := c.CombinedOutput()
		check(err != nil && strings.Contains(string(out), "grafanaOrgId must be a positive integer"), "invalid org must fail: "+value)
	}
	corpusChecks(configs(enabled))
	start := time.Date(2026, 12, 15, 10, 0, 0, 123000000, time.UTC)
	a := Alert{"firing", map[string]string{"service": "service-example"}, map[string]string{"summary": "example", "description": "example", "runbook_url": "https://example.test/runbook", "dashboard_url": "/d/example"}, start, start.Add(time.Hour)}
	resolved := a
	resolved.Status = "resolved"
	resolved.StartsAt = start.Add(-time.Hour)
	resolved.Labels = map[string]string{"service": "service-resolved"}
	pod := a
	pod.Labels = map[string]string{"pod": "example-123", "service": "service-example"}
	ksm := a
	ksm.Labels = map[string]string{"pod": "kube-prometheus-stack-kube-state-metrics-6d8f7c9b5-x2k4q", "service": "kube-prometheus-stack-kube-state-metrics", "job": "kube-state-metrics"}
	fallback := a
	fallback.Labels = map[string]string{}
	escaped := a
	escaped.Labels = map[string]string{"service": "service-\"example\\value"}
	annotated := a
	annotated.Labels = map[string]string{"alertname": "HighLatency"}
	annotated.Annotations = map[string]string{"summary": "example", "description": "example", "runbook_url": "https://example.test/runbook", "dashboard_url": "/d/example", "explore_expr": `sum(rate(x{a="b\"c"}[5m])) > 1`}
	hpa := a
	hpa.Labels = map[string]string{"alertname": "KubeHpaMaxedOut", "horizontalpodautoscaler": "web", "namespace": "other", "service": "kube-state-metrics"}
	hpaDefault := a
	hpaDefault.Labels = map[string]string{"alertname": "KubeHpaMaxedOut", "horizontalpodautoscaler": "web"}
	named := a
	named.Labels = map[string]string{"alertname": "KubePodNotReady", "namespace": "other", "pod": "p-1"}
	svc := a
	svc.Labels = map[string]string{"alertname": "ServiceErrorRateHigh", "service": "service-example"}
	filteredPod := pod
	filteredPod.Annotations = map[string]string{"summary": "example", "description": "example", "runbook_url": "https://example.test/runbook", "dashboard_url": "/d/example", "explore_log_filter": `(?i)\bERROR\b|"failure"`}
	filteredResolved := resolved
	filteredResolved.Annotations = filteredPod.Annotations
	selectorPod := pod
	selectorPod.Annotations = map[string]string{"runbook_url": "https://example.test/runbook", "explore_log_selector": `{service_name="other"}`, "explore_log_filter": "failure", "explore_log_level": "error|fatal"}
	route := a
	route.Labels = map[string]string{"service": "service-example", "http_route": `/items/"quoted\path`}
	trace := pod
	trace.Labels = map[string]string{"pod": "example-123", "http_route": "/ignored"}
	trace.Annotations = map[string]string{"trace_query": `{duration > 1s && span.http.route="/custom"}`, "dashboard_url": "/d/example?var-service=example", "runbook_url": "https://example.test/runbook"}
	dashboard := fallback
	dashboard.Annotations = map[string]string{"dashboard_url": "/d/example?var-service=example", "runbook_url": "https://example.test/runbook"}
	orgDashboard := fallback
	orgDashboard.Annotations = map[string]string{"dashboard_url": "/d/example?orgId=3&var-service=example", "runbook_url": "https://example.test/runbook"}
	plainDashboard := fallback
	plainDashboard.Annotations = map[string]string{"dashboard_url": "/d/example", "runbook_url": "https://example.test/runbook"}
	logs := fallback
	logs.Annotations = map[string]string{"runbook_url": "https://example.test/runbook"}
	metricPod := pod
	metricPod.Annotations = map[string]string{"runbook_url": "https://example.test/runbook", "explore_expr": `sum(rate(requests_total{status="500"}[5m])) > 1`}
	metricService := svc
	metricService.Annotations = metricPod.Annotations
	metricHPA := hpa
	metricHPA.Annotations = logs.Annotations
	metricTrace := trace
	metricTrace.Annotations = map[string]string{"runbook_url": "https://example.test/runbook", "trace_query": trace.Annotations["trace_query"], "explore_expr": metricPod.Annotations["explore_expr"]}
	serviceTrace := svc
	serviceTrace.Annotations = logs.Annotations
	titleCases := []Alert{metricPod, metricService, metricHPA, metricTrace, annotated, serviceTrace, logs}
	groups := []Alerts{{svc}, {a}, {resolved}, {pod}, {filteredPod}, {filteredResolved}, {selectorPod}, {ksm}, {fallback}, {escaped}, {a, a, a, a}, {resolved, a}, {annotated}, {hpa}, {hpaDefault}, {named}, {annotated, hpa, named, a}, {route}, {trace}, {dashboard}, {orgDashboard}, {plainDashboard}, {logs}}
	for _, alert := range titleCases {
		groups = append(groups, Alerts{alert})
	}
	re := regexp.MustCompile(`<([^<>]+)\|(Metrics|Logs|Traces)>`)
	reLogs := regexp.MustCompile(`<([^<>]+)\|(Logs|Traces)>`)
	for _, c := range configs(enabled) {
		for _, alerts := range groups {
			status := "resolved"
			if len(alerts.Firing()) > 0 {
				status = "firing"
			}
			d := Data{status, alerts, map[string]string{"alertname": "Example", "severity": "warning"}}
			first := alerts[0]
			if len(alerts.Firing()) > 0 {
				first = alerts.Firing()[0]
			}
			titleLink(execute(c.TitleLink, d), first, false)
			text := execute(c.Text, d)
			dashboards := regexp.MustCompile(`<([^<>]+)\|Dashboard>`).FindAllStringSubmatch(text, -1)
			dashboardIndex := 0
			for _, alert := range alerts {
				if alert.Annotations["dashboard_url"] != "" {
					check(dashboardIndex < len(dashboards), "missing dashboard link")
					dashboardLink(dashboards[dashboardIndex][1], alert)
					dashboardIndex++
				}
			}
			check(len(dashboards) == dashboardIndex, "dashboard link count")
			matches := re.FindAllStringSubmatch(text, -1)
			index := 0
			for i, alert := range alerts {
				if i == 3 {
					break
				}
				check(index < len(matches) && matches[index][2] == "Metrics", "metrics link first")
				metricsLink(matches[index][1], alert)
				index++
				check(index < len(matches), "missing logs link")
				link(matches[index][1], alert, "loki")
				check(matches[index][2] == "Logs", "logs label")
				index++
				if alert.Annotations["trace_query"] != "" || alert.Labels["pod"] == "" {
					check(index < len(matches), "missing traces link")
					link(matches[index][1], alert, "tempo")
					check(matches[index][2] == "Traces", "traces label")
					index++
				}
			}
			check(len(matches) == index, "first three alerts only")
			check(strings.Count(text, "|Runbook>") == len(alerts), "existing annotations retained")
		}
	}
	platform := command(nil, "helm", append(args, "--set", "grafanaOrgId=7", "--set", "grafanaPlatformLogsOrgId=1")...)
	for _, value := range []string{"0", "abc"} {
		c := exec.Command("helm", append(args, "--set", "grafanaOrgId=7", "--set", "grafanaPlatformLogsOrgId="+value)...)
		out, err := c.CombinedOutput()
		check(err != nil && strings.Contains(string(out), "grafanaPlatformLogsOrgId must be a positive integer"), "invalid platform org must fail: "+value)
	}
	orphan, err := exec.Command("helm", append(args, "--set", "grafanaPlatformLogsOrgId=1")...).CombinedOutput()
	check(err != nil && strings.Contains(string(orphan), "grafanaOrgId is required for Slack evidence links"), "platform org without tenant org must fail")
	for _, c := range configs(platform) {
		for _, v := range append([]Alert{a, resolved, pod, ksm, fallback}, titleCases...) {
			d := Data{v.Status, Alerts{v}, map[string]string{"alertname": "Example", "severity": "warning"}}
			text := execute(c.Text, d)
			check(strings.Count(text, "|Metrics>") == 1, "platform metrics link")
			matches := reLogs.FindAllStringSubmatch(text, -1)
			want := 1
			if v.Annotations["trace_query"] != "" || v.Labels["pod"] == "" {
				want = 2
			}
			check(len(matches) == want && matches[0][2] == "Logs", "platform logs links")
			platformLink(matches[0][1], v)
			titleLink(execute(c.TitleLink, d), v, true)
			if want == 2 {
				link(matches[1][1], v, "tempo")
			}
		}
	}
	for _, c := range configs(enabled) {
		d := Data{"firing", Alerts{a}, map[string]string{"alertname": "Example"}}
		named := a
		named.Labels = map[string]string{"namespace": "acme", "service_name": "service-example"}
		check(strings.Contains(execute(c.Text, Data{"firing", Alerts{named}, d.CommonLabels}), "`cluster= namespace=acme service_name=service-example`"), "service_name label must show")
		check(!strings.Contains(execute(c.Text, d), "service_name="), "absent service_name must not show")
	}
	fmt.Println("PASS Slack Explore links: namespace receiver, firing, resolved, pod, fallback, escaping, mixed and four-alert groups, required org, service_name")
}
