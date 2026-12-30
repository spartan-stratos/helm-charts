package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode/utf8"
)

// out is swapped for io.Discard while a negative control runs.
var out io.Writer = os.Stdout

var (
	alertLine = regexp.MustCompile(`^(\s*)-\s+alert:\s*(\S+)\s*$`)
	anyAlert  = regexp.MustCompile(`-\s+alert:\s*(\S*)`)
	keyLine   = regexp.MustCompile(`^(\s*)([A-Za-z_][A-Za-z0-9_]*):(?:\s+(.*))?$`)
	helmExpr  = regexp.MustCompile(`\{\{[^{}]*\}\}`)
	byClause  = regexp.MustCompile(`\b(?:by|on|without|ignoring)\s*\(([^)]*)\)`)
	matcher   = regexp.MustCompile(`([A-Za-z_][A-Za-z0-9_]*)\s*(=~|!~|!=|=)\s*"([^"]*)"`)
	linkRe    = regexp.MustCompile(`<([^<>|]*)\|([^<>]*)>`)
	numeric   = regexp.MustCompile(`^[1-9][0-9]*$`)
	nsOrgRe   = regexp.MustCompile(`if eq \.Labels\.namespace "([^"]+)" \}\}\{\{ \$nsOrg = "(\d+)"`)
	tenOrgRe  = regexp.MustCompile(`if eq \.Labels\.tenant "([^"]+)" \}\}\{\{ \$org = "(\d+)"`)
)

const nsDashUID = "85a562078cdf77779eaa1add43ccec1e"

var dashUIDs = map[string]bool{
	"lgtm-self-monitoring": true, "lgtm-service-red": true, "6581e46e4e5c7ba40a07646395ef7b23": true,
	nsDashUID: true, "200ac8fdbfbb74b39aff88118e4d1c2c": true, "7d57716318ee0dddbac5a7f451fb7753": true,
}

var synthetic = map[string]string{
	"namespace": "ns-example", "exported_namespace": "ns-example", "pod": "pod-example-0", "node": "node-example",
	"instance": "10.0.0.1:9100", "service": "service-example", "job": "job-example",
	"persistentvolumeclaim": "pvc-example", "container": "container-example",
}

var annotationKeys = []string{"runbook_url", "dashboard_url", "trace_query", "log_filter", "service_namespace"}

type rule struct {
	Name, Severity, File, Expr string
	Ordinal                    int
	Extra                      bool
	Labels, Annotations        map[string]string
	ExprLabels                 map[string]string
}

type lookup struct{ tenantOrg, nsOrg map[string]string }

func parseLookup(cfg slackConfig) lookup {
	lk := lookup{map[string]string{}, map[string]string{}}
	for _, m := range nsOrgRe.FindAllStringSubmatch(cfg.TitleLink+cfg.Text, -1) { lk.nsOrg[m[1]] = m[2] }
	for _, m := range tenOrgRe.FindAllStringSubmatch(cfg.TitleLink+cfg.Text, -1) { lk.tenantOrg[m[1]] = m[2] }
	return lk
}

func (lk lookup) firstTenant() string {
	var names []string
	for t := range lk.tenantOrg { names = append(names, t) }
	sort.Strings(names)
	if len(names) == 0 { return "" }
	return names[0]
}

func unquote(v string) string {
	if len(v) >= 2 && (v[0] == '\'' || v[0] == '"') && v[len(v)-1] == v[0] { return v[1 : len(v)-1] }
	return v
}

// resolveHelm turns the chart's own template expressions into sample values and keeps
// Prometheus template braces ($o and $c) as literal braces.
func resolveHelm(s, key, sev string) (string, bool) {
	s = strings.ReplaceAll(s, "{{ $o }}", "\x01")
	s = strings.ReplaceAll(s, "{{ $c }}", "\x02")
	ok := true
	s = helmExpr.ReplaceAllStringFunc(s, func(m string) string {
		e := strings.TrimSpace(strings.Trim(m, "{}-"))
		e = strings.TrimSpace(strings.TrimSuffix(e, "| quote"))
		switch e {
		case ".Values.namespace", "$.Values.namespace": return "monitoring"
		case ".id", "$tenant.id", "$e.id": return "tenant-example"
		case "$namespace": return "ns-example"
		case "$metricsUrl": return "/explore?orgId=1&schemaVersion=1&panes=" + url.QueryEscape(`{"a":{"datasource":"prometheus","queries":[{"refId":"A","expr":"count(up)","queryType":"range"}],"range":{"from":"now-24h","to":"now"}}}`)
		case "$sev": return sev
		case ".":
			if key == "namespace" || key == "tenant_namespace" { return "ns-example" }
			return "1.25"
		}
		ok = false
		return m
	})
	return strings.ReplaceAll(strings.ReplaceAll(s, "\x01", "{{"), "\x02", "}}"), ok
}

type rawRule struct {
	name      string
	ordinal   int
	exprParts []string
	expr      string
	labels    map[string]string
	ann       map[string]string
}

// parseRules is a tolerant line-based reader: the sources are Helm templates, not plain YAML.
func parseRules(file, text string) (rules []rule, blocks int, bad []string) {
	anchors := map[string]map[string]string{}
	var cur *rawRule
	curIndent, sectionIndent, block := 0, 0, -1
	section := ""
	capture := false
	flush := func() {
		if cur == nil { return }
		defer func() { cur = nil }()
		expr := cur.expr
		if expr == "" { expr = strings.Join(cur.exprParts, " ") }
		if expr == "" { bad = append(bad, file+":"+cur.name+" (no expr)"); return }
		sevRaw := cur.labels["severity"]
		sevs := []string{sevRaw}
		if strings.Contains(sevRaw, "$sev") { sevs = []string{"warning", "critical"} }
		for _, sev := range sevs {
			r := rule{Name: cur.name, Ordinal: cur.ordinal, File: filepath.Base(file), Expr: expr, Labels: map[string]string{}, Annotations: map[string]string{}, ExprLabels: map[string]string{}}
			good := true
			for k, v := range cur.labels {
				got, ok := resolveHelm(v, k, sev)
				good = good && ok
				r.Labels[k] = got
			}
			for _, k := range annotationKeys {
				if v, has := cur.ann[k]; has {
					got, ok := resolveHelm(v, k, sev)
					good = good && ok
					r.Annotations[k] = got
				}
			}
			if !good { bad = append(bad, file+":"+cur.name+" (unresolved template expression)"); return }
			r.Severity = r.Labels["severity"]
			for _, m := range byClause.FindAllStringSubmatch(expr, -1) {
				for _, n := range strings.Split(m[1], ",") {
					if _, ok := synthetic[strings.TrimSpace(n)]; ok || strings.TrimSpace(n) == "tenant" { if _, seen := r.ExprLabels[strings.TrimSpace(n)]; !seen { r.ExprLabels[strings.TrimSpace(n)] = "" } }
				}
			}
			for _, m := range matcher.FindAllStringSubmatch(expr, -1) {
				_, tracked := synthetic[m[1]]
				if !tracked && m[1] != "tenant" { continue }
				if m[2] == "=" && m[3] != "" && !strings.ContainsAny(m[3], "{$") { r.ExprLabels[m[1]] = m[3] } else if _, seen := r.ExprLabels[m[1]]; !seen { r.ExprLabels[m[1]] = "" }
			}
			rules = append(rules, r)
		}
	}
	for _, line := range strings.Split(text, "\n") {
		trimmed := strings.TrimSpace(line)
		indent := len(line) - len(strings.TrimLeft(line, " "))
		if block >= 0 {
			if trimmed == "" || indent > block {
				if capture && trimmed != "" { cur.exprParts = append(cur.exprParts, trimmed) }
				continue
			}
			block, capture = -1, false
		}
		if trimmed == "" || strings.HasPrefix(trimmed, "#") || strings.HasPrefix(trimmed, "{{") { continue }
		if m := alertLine.FindStringSubmatch(line); m != nil {
			flush()
			blocks++
			cur = &rawRule{name: m[2], ordinal: blocks, labels: map[string]string{}}
			curIndent, section = len(m[1]), ""
			continue
		}
		if cur != nil && indent <= curIndent { flush() }
		if cur == nil { continue }
		m := keyLine.FindStringSubmatch(line)
		if m == nil { continue }
		key, val := m[2], strings.TrimSpace(m[3])
		if indent == curIndent+2 {
			section = ""
			switch key {
			case "expr":
				if strings.HasPrefix(val, "|") || strings.HasPrefix(val, ">") { block, capture = indent, true } else { cur.expr = unquote(val) }
			case "labels":
				section, sectionIndent = "labels", indent
			case "annotations":
				section, sectionIndent = "annotations", indent
				cur.ann = map[string]string{}
				if strings.HasPrefix(val, "*") { for k, v := range anchors[val[1:]] { cur.ann[k] = v } }
				if strings.HasPrefix(val, "&") { anchors[val[1:]] = cur.ann }
			}
			continue
		}
		if section == "" || indent <= sectionIndent { continue }
		if strings.HasPrefix(val, ">") || strings.HasPrefix(val, "|") { block, val = indent, "" }
		if section == "labels" { cur.labels[key] = unquote(val) } else { cur.ann[key] = unquote(val) }
	}
	flush()
	return
}

// loadRules also reads SLACK_EXTRA_RULES_DIR (rules owned outside the chart) and marks those rules Extra.
func loadRules(chartDir string) (rules []rule, skipped int) {
	extraDir := os.Getenv("SLACK_EXTRA_RULES_DIR")
	extra := map[string]bool{}
	var files []string
	for _, pattern := range []string{"files/manifests/*.yaml", "templates/*.yaml", "templates/*.tpl"} {
		found, err := filepath.Glob(filepath.Join(chartDir, pattern))
		require(err == nil, "glob %s: %v", pattern, err)
		files = append(files, found...)
	}
	if extraDir != "" {
		info, err := os.Stat(extraDir)
		require(err == nil && info.IsDir(), "SLACK_EXTRA_RULES_DIR %q is not a directory", extraDir)
		require(filepath.WalkDir(extraDir, func(path string, e os.DirEntry, err error) error {
			if err == nil && !e.IsDir() && (strings.HasSuffix(path, ".yaml") || strings.HasSuffix(path, ".yml") || strings.HasSuffix(path, ".tpl")) {
				extra[path] = true
				files = append(files, path)
			}
			return err
		}) == nil, "walk SLACK_EXTRA_RULES_DIR %q", extraDir)
	}
	total := 0
	var unparsed []string
	for _, f := range files {
		b, err := os.ReadFile(f)
		require(err == nil, "read rules source: %v", err)
		text := string(b)
		got, blocks, bad := parseRules(f, text)
		for i := range got { got[i].Extra = extra[f] }
		rules = append(rules, got...)
		unparsed = append(unparsed, bad...)
		all := anyAlert.FindAllStringSubmatch(text, -1)
		total += len(all)
		if len(all) != blocks {
			var names []string
			for _, m := range all { names = append(names, m[1]) }
			unparsed = append(unparsed, fmt.Sprintf("%s: %d occurrences of '- alert:' but %d parsed blocks %v", filepath.Base(f), len(all), blocks, names))
		}
	}
	require(len(unparsed) == 0, "rule loader could not parse %d alert(s): %s", len(unparsed), strings.Join(unparsed, "; "))
	if extraDir != "" {
		n := 0
		for _, r := range rules { if r.Extra { n++ } }
		require(n > 0, "SLACK_EXTRA_RULES_DIR %q yielded no alert rules (rules may live in a sibling directory)", extraDir)
	}
	require(total > 0 && len(rules) >= total, "rule loader found %d alerts for %d occurrences", len(rules), total)
	return rules, len(unparsed)
}

func first(values ...string) string {
	for _, v := range values { if v != "" { return v } }
	return ""
}

func (r rule) shape() string {
	l := r.labels(lookup{map[string]string{}, map[string]string{}})
	switch {
	case strings.Contains(r.Expr, "count_over_time(") || strings.Contains(r.Expr, "absent_over_time("): return "L"
	case l["service"] != "": return "W"
	case l["pod"] != "": return "P"
	case l["node"] != "" || l["instance"] != "": return "D"
	case l["namespace"] != "" || l["exported_namespace"] != "": return "N"
	}
	return "C"
}

func (r rule) labels(lk lookup) map[string]string {
	l := map[string]string{}
	for name, literal := range r.ExprLabels {
		switch {
		case literal != "": l[name] = literal
		case name == "tenant":
			if t := lk.firstTenant(); t != "" { l[name] = t }
		default: l[name] = synthetic[name]
		}
	}
	for k, v := range r.Labels { l[k] = v }
	l["alertname"] = r.Name
	return l
}

func (r rule) annotations(labels map[string]string) map[string]string {
	a := map[string]string{"summary": "Example summary", "description": "Example description"}
	for _, k := range annotationKeys {
		v, ok := r.Annotations[k]
		if !ok { continue }
		if strings.Contains(v, "{{") { v = execute(`{{ $labels := . }}`+v, labels) }
		a[k] = v
	}
	return a
}

func expectedKind(l, a map[string]string, lk lookup, metric bool) string {
	ns := first(l["namespace"], l["exported_namespace"])
	tenantOrg := l["tenant"] != "" && lk.tenantOrg[l["tenant"]] != ""
	if tenantOrg && a["trace_query"] != "" { return "trace" }
	if a["dashboard_url"] != "" { return "dashboard" }
	ksm := strings.Contains(l["pod"], "kube-state-metrics-")
	tenantQuery := tenantOrg && ((l["namespace"] != "" && l["pod"] != "") || (l["service"] != "" && (a["trace_query"] != "" || a["log_filter"] != "" || l["namespace"] == "")) || (l["namespace"] != "" && l["horizontalpodautoscaler"] == "" && l["job"] != "node-exporter"))
	nsQuery := l["tenant"] == "" && l["node"] == "" && ns != "" && (a["log_filter"] != "" || (l["pod"] != "" && !ksm))
	specificTenant := tenantQuery && ((l["namespace"] != "" && l["pod"] != "") || (l["service"] != "" && (a["trace_query"] != "" || a["log_filter"] != "" || l["namespace"] == "")) || a["log_filter"] != "" || a["trace_query"] != "")
	if specificTenant || nsQuery { return "logs" }
	if (l["job"] == "node-exporter" && l["instance"] != "") || (l["node"] != "" && l["tenant"] == "") { return "node" }
	if l["horizontalpodautoscaler"] != "" && first(l["tenant_namespace"], ns) != "" { return "HPA metrics" }
	if metric { return "metrics" }
	if tenantQuery { return "logs" }
	if ns != "" { return "namespace dashboard" }
	return "alert list"
}

func panesOf(raw string) map[string]pane {
	u, err := url.Parse(raw)
	require(err == nil, "invalid URL")
	var panes map[string]pane
	require(json.Unmarshal([]byte(u.Query().Get("panes")), &panes) == nil, "invalid panes JSON in %s", raw)
	return panes
}

func titleKind(raw string) string {
	u, err := url.Parse(raw)
	require(err == nil, "invalid title URL: %s", raw)
	switch {
	case u.Path == "/explore":
		for _, p := range panesOf(raw) {
			if p.Datasource == "tempo" { return "trace" }
			if p.Datasource == "prometheus" {
				if len(p.Queries) == 4 { return "HPA metrics" }
				return "metrics"
			}
		}
		return "logs"
	case strings.HasPrefix(u.Path, "/d/"):
		switch strings.Split(u.Path, "/")[2] {
		case nsDashUID: return "namespace dashboard"
		case "200ac8fdbfbb74b39aff88118e4d1c2c", "7d57716318ee0dddbac5a7f451fb7753": return "node"
		}
		return "dashboard"
	case u.Path == "/alerting/list": return "alert list"
	}
	return "unknown " + u.Path
}

func validateLink(name, raw, grafana string) {
	for _, bad := range []string{"%!", "<no value>", "__"} {
		require(!strings.Contains(raw, bad), "%s: link contains %q: %s", name, bad, raw)
	}
	u, err := url.Parse(raw)
	require(err == nil && u.Scheme != "" && u.Host != "", "%s: invalid link URL: %s", name, raw)
	if !strings.HasPrefix(raw, grafana) { return }
	q := u.Query()
	_, hasOrg := q["orgId"]
	require(!hasOrg || numeric.MatchString(q.Get("orgId")), "%s: non-numeric or empty orgId: %s", name, raw)
	switch {
	case u.Path == "/explore":
		require(hasOrg, "%s: Explore link without orgId: %s", name, raw)
		panes := panesOf(raw)
		require(len(panes) > 0, "%s: no panes: %s", name, raw)
		for _, p := range panes {
			require(len(p.Queries) > 0, "%s: pane without queries: %s", name, raw)
			for _, query := range p.Queries {
				text := strings.TrimSpace(query.Expr + query.Query)
				require(text != "" && !strings.Contains(text, "<no value>"), "%s: empty or broken query %q in %s", name, text, raw)
				if p.Datasource == "loki" || p.Datasource == "tempo" {
					require(!strings.Contains(text, `=""`), "%s: empty label in query %q in %s", name, text, raw)
				}
			}
		}
	case strings.HasPrefix(u.Path, "/d/"):
		parts := strings.Split(u.Path, "/")
		require(len(parts) > 2 && dashUIDs[parts[2]], "%s: unknown dashboard uid in %s", name, raw)
	case u.Path == "/alerting/list":
		require(q.Get("search") != "", "%s: alert list without search: %s", name, raw)
	case u.Path == "/alerting/silence/new":
		require(len(q["matcher"]) > 0, "%s: silence link without matcher: %s", name, raw)
	default:
		require(false, "%s: unknown Grafana path in %s", name, raw)
	}
}

type rendered struct {
	kind  string
	links []string
	text  string
}

func renderCheck(name string, cfg slackConfig, grafana string, d data, want string) rendered {
	title := execute(cfg.TitleLink, d)
	text := execute(cfg.Text, d)
	heading := ""
	if cfg.Title != "" { heading = execute(cfg.Title, d) }
	recordFixture(name, cfg, d, dumpTemplates{Title: heading, TitleLink: title, Text: text})
	require(title != "", "%s: empty title link", name)
	require(strings.HasPrefix(title, grafana), "%s: title link does not start with %s: %s", name, grafana, title)
	if cfg.Title != "" {
		require(utf8.RuneCountInString(heading) < 1024, "%s: rendered title is not under 1024 runes", name)
	}
	validateLink(name, title, grafana)
	kind := titleKind(title)
	if len(d.Alerts) > 0 && d.Alerts[0].Annotations["dashboard_url"] != "" && strings.HasPrefix(title, grafana+d.Alerts[0].Annotations["dashboard_url"]) { kind = "dashboard" }
	require(want == "" || kind == want, "%s: title kind %q, want %q (%s)", name, kind, want, title)
	for _, bad := range []string{"<no value>", "%!", "()", "<>", "<|"} {
		require(!strings.Contains(text, bad) && !strings.Contains(title, bad), "%s: rendered message contains %q: %s", name, bad, text)
	}
	var labels []string
	for _, m := range linkRe.FindAllStringSubmatch(text, -1) {
		require(m[1] != "" && m[2] != "", "%s: empty link <%s|%s>", name, m[1], m[2])
		validateLink(name, m[1], grafana)
		if m[2] != "Runbook" && m[2] != "Silence" && m[2] != "Dashboard" { labels = append(labels, m[2]) }
	}
	runbooks, dashboards := 0, 0
	for _, a := range d.Alerts {
		if a.Annotations["runbook_url"] != "" { runbooks++ }
		if a.Annotations["dashboard_url"] != "" { dashboards++ }
	}
	require(strings.Count(text, "|Runbook>") == runbooks, "%s: Runbook link count differs from runbook_url annotations (%d): %s", name, runbooks, text)
	require(strings.Count(text, "|Dashboard>") == dashboards, "%s: Dashboard link count differs from dashboard_url annotations (%d): %s", name, dashboards, text)
	return rendered{kind: kind, links: labels, text: text}
}

func groupData(l map[string]string, a map[string]string, status string, n int, start time.Time) data {
	var items alerts
	for i := 0; i < n; i++ {
		labels := map[string]string{}
		for k, v := range l { labels[k] = v }
		if labels["pod"] != "" { labels["pod"] = fmt.Sprintf("%s-%d", labels["pod"], i) }
		ann := map[string]string{}
		for k, v := range a { ann[k] = v }
		items = append(items, alert{Status: status, Labels: labels, Annotations: ann, StartsAt: start.Add(time.Duration(n-i) * time.Minute), EndsAt: start.Add(time.Duration(30+i) * time.Minute)})
	}
	common := map[string]string{}
	for k, v := range items[0].Labels {
		same := true
		for _, it := range items { same = same && it.Labels[k] == v }
		if same { common[k] = v }
	}
	return data{Status: status, Alerts: items, CommonLabels: common}
}

// ruleKey includes the ordinal because kube-prometheus-stack repeats alertname and severity inside one file.
func ruleKey(r rule) string { return fmt.Sprintf("%s#%d/%s/%s", r.File, r.Ordinal, r.Name, r.Severity) }

func checkKeys(rules []rule) {
	seen := map[string]int{}
	for i, r := range rules {
		k := ruleKey(r)
		if j, dup := seen[k]; dup { require(false, "fixture key %q produced by rules #%d and #%d", k, j, i) }
		seen[k] = i
	}
}

func runMatrix(cfg slackConfig, grafana string, lk lookup, rules []rule, table bool) int {
	start := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	end := start.Add(20 * time.Minute)
	checkKeys(rules)
	built := map[string]bool{}
	var rows []string
	for _, r := range rules {
		key := ruleKey(r)
		l := r.labels(lk)
		a := r.annotations(l)
		metric := !strings.Contains(r.Expr, "|=")
		source := "https://prometheus.example.com/graph?g0.expr="+url.QueryEscape(r.Expr)+"&g0.tab=1"
		if !metric { source = "https://loki.example.com/explore?left="+url.QueryEscape(r.Expr) }
		want := expectedKind(l, a, lk, metric)
		var kinds [2]string
		var links []string
		for i, status := range []string{"firing", "resolved"} {
			al := alert{Status: status, GeneratorURL:source, Labels: l, Annotations: a, StartsAt: start, EndsAt: end}
			d := data{Status: status, Alerts: alerts{al}, CommonLabels: map[string]string{"alertname": r.Name, "severity": r.Severity}}
			got := renderCheck(r.Name+" ("+r.Severity+", "+status+")", cfg, grafana, d, want)
			kinds[i] = got.kind
			if i == 0 { links = got.links }
			built[key] = true
		}
		if first(l["namespace"], l["exported_namespace"]) != "" {
			for _, n := range []int{2, 3, 4, 10} {
				name := fmt.Sprintf("%s (%s, group of %d)", r.Name, r.Severity, n)
				d := groupData(l, a, "firing", n, start)
				for i := range d.Alerts { d.Alerts[i].GeneratorURL = source }
				d.CommonLabels["alertname"], d.CommonLabels["severity"] = r.Name, r.Severity
				got := renderCheck(name, cfg, grafana, d, want)
				groupLinks := strings.Count(got.text, "|Logs (all ")
				require(groupLinks == map[bool]int{true: 1, false: 0}[n > 3], "%s: expected group Logs link only above 3 alerts, found %d", name, groupLinks)
				require(strings.Count(got.text, "|Logs>") <= 3, "%s: more than 3 per-alert Logs links", name)
			}
		}
		rows = append(rows, fmt.Sprintf("| %s (%s) | %s | %s | %s | %s |", r.Name, r.Severity, r.shape(), kinds[0], kinds[1], strings.Join(links, ",")))
	}
	require(len(built) == len(rules), "%d rules but %d fixtures rendered", len(rules), len(built))
	if table {
		fmt.Fprintln(out, "| alertname | shape | firing title kind | resolved title kind | text links |")
		fmt.Fprintln(out, "|---|---|---|---|---|")
		for _, row := range rows { fmt.Fprintln(out, row) }
	}
	return len(built)
}

func mustFail(name string, fn func()) {
	saved, wasRecording := out, recording
	out, recording = io.Discard, false
	defer func() { out, recording = saved, wasRecording }()
	failed := false
	func() {
		defer func() { if recover() != nil { failed = true } }()
		fn()
	}()
	require(failed, "negative control did not fail: %s", name)
}

func orgOf(raw string) string {
	u, err := url.Parse(raw)
	require(err == nil, "invalid URL")
	return u.Query().Get("orgId")
}

func linksByLabel(text string) map[string]string {
	found := map[string]string{}
	for _, m := range linkRe.FindAllStringSubmatch(text, -1) {
		require(found[m[2]] == "", "duplicate %s link in one alert text", m[2])
		found[m[2]] = m[1]
	}
	return found
}

func runNamespaces(cfg slackConfig, grafana string, lk lookup, expected map[string]string) {
	start := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	end := start.Add(20 * time.Minute)
	var names []string
	for ns := range expected { names = append(names, ns) }
	for ns := range lk.nsOrg {
		if _, ok := expected[ns]; !ok { require(false, "namespace %s is mapped in the config but missing from the expected orgs", ns) }
	}
	sort.Strings(names)
	render := func(name, status string, labels map[string]string) (rendered, string) {
		al := alert{Status: status, Labels: labels, Annotations: map[string]string{"summary": "Example summary", "description": "Example description", "runbook_url": "https://example.com/runbook"}, StartsAt: start, EndsAt: end}
		d := data{Status: status, Alerts: alerts{al}, CommonLabels: map[string]string{"alertname": "Example", "severity": "warning"}}
		return renderCheck(name, cfg, grafana, d, ""), execute(cfg.TitleLink, d)
	}
	for _, ns := range names {
		org := expected[ns]
		plain, plainTitle := render(ns+" namespace alert", "firing", map[string]string{"namespace": ns})
		require(plain.kind == "namespace dashboard" && orgOf(plainTitle) == "1", "%s: no-pod alert title is %s (%s)", ns, plain.kind, plainTitle)
		_, _ = render(ns+" resolved namespace alert", "resolved", map[string]string{"namespace": ns})
		pod, podTitle := render(ns+" pod alert", "firing", map[string]string{"namespace": ns, "pod": "pod-example-0"})
		require(pod.kind == "logs" && orgOf(podTitle) == org, "%s: pod alert title %s opens org %q, want %s", ns, pod.kind, orgOf(podTitle), org)
		for _, labels := range []map[string]string{{"namespace": ns}, {"namespace": ns, "pod": "pod-example-0"}} {
			got, _ := render(ns+" logs links", "firing", labels)
			links := linksByLabel(got.text)
			require(links["Logs"] != "" && orgOf(links["Logs"]) == org, "%s: Logs opens org %q, want %s", ns, orgOf(links["Logs"]), org)
			require(links["Logs (main)"] != "" && orgOf(links["Logs (main)"]) == "1", "%s: Logs (main) must open org 1", ns)
		}
		fmt.Fprintf(out, "%s | %s | %s/%s | PASS\n", ns, org, plain.kind, pod.kind)
	}
	for _, ns := range []string{"monitoring", "kube-system"} {
		if _, ok := expected[ns]; ok { continue }
		got, title := render(ns+" platform pod alert", "firing", map[string]string{"namespace": ns, "pod": "pod-example-0"})
		links := linksByLabel(got.text)
		require(orgOf(links["Logs"]) == "1" && orgOf(title) == "1" && links["Logs (main)"] == "", "%s: platform namespace must open org 1 with no Logs (main)", ns)
		fmt.Fprintf(out, "%s | 1 | %s | PASS (platform)\n", ns, got.kind)
	}
}

func loadLive(path string) slackConfig {
	b, err := os.ReadFile(path)
	require(err == nil, "cannot read live config: %v", err)
	var doc struct{ Spec struct{ Receivers []receiver } }
	require(json.Unmarshal(b, &doc) == nil, "live config is not valid AlertmanagerConfig JSON")
	for _, r := range doc.Spec.Receivers {
		if r.Name == "slack" && len(r.SlackConfigs) > 0 { return r.SlackConfigs[0] }
	}
	require(false, "live config has no slack receiver with slackConfigs")
	return slackConfig{}
}

func probeGrafana(cfg slackConfig) string {
	d := data{Status: "firing", Alerts: alerts{{Status: "firing", Labels: map[string]string{}, Annotations: map[string]string{}, StartsAt: time.Now()}}, CommonLabels: map[string]string{"alertname": "Probe"}}
	title := execute(cfg.TitleLink, d)
	i := strings.Index(title, "/alerting/list")
	require(i > 0, "cannot derive the Grafana URL from the title template (domain not configured?)")
	return title[:i]
}

// runLive checks a deployed (or fixture) Slack receiver; expected maps namespace to org and
// comes from outside the config under test whenever it can.
func runLive(path string, expected map[string]string, table bool, label string) {
	cfg := loadLive(path)
	grafana := probeGrafana(cfg)
	lk := parseLookup(cfg)
	if expected == nil {
		fmt.Fprintln(out, "CIRCULAR: expected org taken from the config under test (set SLACK_EXPECTED_ORGS to a JSON {namespace: orgId})")
		expected = lk.nsOrg
	}
	rules, skipped := loadRules(chart)
	n := runMatrix(cfg, grafana, lk, rules, table)
	noMetrics := cfg
	noMetrics.TitleLink = strings.ReplaceAll(cfg.TitleLink, "{{ if $traces }}", `{{ $metrics = "" }}{{ if $traces }}`)
	require(noMetrics.TitleLink != cfg.TitleLink, "metrics negative control did not mutate template")
	mustFail("metric source ignored", func() { runMatrix(noMetrics, grafana, lk, rules, false) })
	runNamespaces(cfg, grafana, lk, expected)
	if len(expected) > 0 {
		wrong := map[string]string{}
		for ns, org := range expected { wrong[ns] = org + "9" }
		mustFail("wrong org mapping", func() { runNamespaces(cfg, grafana, lk, wrong) })
	}
	mustFail("duplicate fixture key", func() { checkKeys([]rule{rules[0], rules[0]}) })
	broken := cfg
	broken.TitleLink = `{{ "" }}`
	mustFail("empty title", func() {
		d := data{Status: "firing", Alerts: alerts{{Status: "firing", Labels: map[string]string{"namespace": "x"}, Annotations: map[string]string{}, StartsAt: time.Now()}}, CommonLabels: map[string]string{"alertname": "X"}}
		renderCheck("empty title control", broken, grafana, d, "")
	})
	fmt.Fprintf(out, "Slack matrix PASS (%s): %s, %d skipped, %d fixtures rendered, %d tenant namespaces\n", label, loadedSummary(rules), skipped, n, len(expected))
	writeDump()
}

func childValues(values string) string {
	parent := render(values)
	var child map[string]any
	extract(parent, `select(.kind == "Application" and .spec.source.helm.valuesObject.addon == "alertmanagerConfig") | .spec.source.helm.valuesObject`, &child)
	require(child["tenants"] != nil, "parent omitted tenants")
	encoded, err := json.Marshal(child)
	require(err == nil, "encode child: %v", err)
	return string(encoded)
}

func slackReceivers(child string, args ...string) []receiver {
	var receivers []receiver
	extract(render(child, args...), ".spec.receivers", &receivers)
	return receivers
}

func sharedConfig(receivers []receiver) slackConfig {
	for _, r := range receivers {
		if r.Name == "slack" && len(r.SlackConfigs) > 0 { return r.SlackConfigs[0] }
	}
	require(false, "no shared slack receiver rendered")
	return slackConfig{}
}

const fixtureValues = `{
	"cluster":{"name":"acme"}, "grafana":{"domain":"grafana.example.com","sso":{"provider":"keycloak","keycloak":{"url":"https://sso.example.com","realm":"acme","clientId":"grafana","admin":["sre"],"member":[]}}},
	"tenants":[{"id":"acme","namespaces":["acme","acme-extra"],"port":4320,"htpasswdSecret":{"name":"acme-otlp","key":"htpasswd"},"grafana":{"linkOrgId":7}},
	{"id":"beta","namespaces":["beta"],"port":4321,"htpasswdSecret":{"name":"beta-otlp","key":"htpasswd"},"grafana":{"linkOrgId":9}}],
	"alerting":{"slack":{"enabled":true}}
}`

// checkLiveFixture keeps the checked-in dump identical to what the chart renders now, then runs the live path on it.
func checkLiveFixture(table bool) {
	cfg := sharedConfig(slackReceivers(childValues(fixtureValues)))
	doc := map[string]any{"spec": map[string]any{"receivers": []any{map[string]any{"name": "slack", "slackConfigs": []any{map[string]any{"title": cfg.Title, "titleLink": cfg.TitleLink, "text": cfg.Text}}}}}}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	require(enc.Encode(doc) == nil, "encode fixture")
	path := filepath.Join(chart, "files/tests/slack-live-fixture.json")
	if os.Getenv("SLACK_UPDATE_FIXTURE") == "1" { require(os.WriteFile(path, buf.Bytes(), 0o644) == nil, "write fixture") }
	have, err := os.ReadFile(path)
	require(err == nil && bytes.Equal(have, buf.Bytes()), "slack-live-fixture.json is stale: run SLACK_UPDATE_FIXTURE=1 bash files/tests/test-slack-links.sh")
	runLive(path, map[string]string{"acme": "7", "acme-extra": "7", "beta": "9"}, table, "offline fixture")
}

func loadedSummary(rules []rule) string {
	extra := 0
	for _, r := range rules { if r.Extra { extra++ } }
	if os.Getenv("SLACK_EXTRA_RULES_DIR") == "" { return fmt.Sprintf("%d alerts loaded", len(rules)) }
	return fmt.Sprintf("%d alerts loaded (%d chart, %d from SLACK_EXTRA_RULES_DIR)", len(rules), len(rules)-extra, extra)
}

type dumpTemplates struct {
	Title     string `json:"title"`
	TitleLink string `json:"titleLink"`
	Text      string `json:"text"`
}

type dumpAlert struct {
	Status       string            `json:"status"`
	Labels       map[string]string `json:"labels"`
	Annotations  map[string]string `json:"annotations"`
	StartsAt     time.Time         `json:"startsAt"`
	EndsAt       time.Time         `json:"endsAt"`
	GeneratorURL string            `json:"generatorURL"`
}

type dumpData struct {
	Receiver          string            `json:"receiver"`
	Status            string            `json:"status"`
	Alerts            []dumpAlert       `json:"alerts"`
	GroupLabels       map[string]string `json:"groupLabels"`
	CommonLabels      map[string]string `json:"commonLabels"`
	CommonAnnotations map[string]string `json:"commonAnnotations"`
	ExternalURL       string            `json:"externalURL"`
}

type dumpFixture struct {
	Name      string        `json:"name"`
	Templates int           `json:"templates"`
	Data      dumpData      `json:"data"`
	Want      dumpTemplates `json:"want"`
}

type dumpFile struct {
	Templates []dumpTemplates `json:"templates"`
	Fixtures  []dumpFixture   `json:"fixtures"`
}

// recording is off while negative controls run so their broken templates never reach the dump.
var (
	recording = true
	dumped    dumpFile
	dumpSeen  = map[string]bool{}
)

func recordFixture(name string, cfg slackConfig, d data, want dumpTemplates) {
	if os.Getenv("SLACK_DUMP_FIXTURES") == "" || !recording { return }
	src := dumpTemplates{Title: cfg.Title, TitleLink: cfg.TitleLink, Text: cfg.Text}
	idx := -1
	for i, t := range dumped.Templates { if t == src { idx = i } }
	if idx < 0 {
		dumped.Templates = append(dumped.Templates, src)
		idx = len(dumped.Templates) - 1
	}
	dd := dumpData{Receiver: "slack", Status: d.Status, GroupLabels: map[string]string{"alertname": d.CommonLabels["alertname"]}, CommonLabels: d.CommonLabels, CommonAnnotations: map[string]string{}, ExternalURL: "https://alertmanager.example.com"}
	for i, a := range d.Alerts {
		dd.Alerts = append(dd.Alerts, dumpAlert{Status: a.Status, Labels: a.Labels, Annotations: a.Annotations, StartsAt: a.StartsAt, EndsAt: a.EndsAt, GeneratorURL: a.GeneratorURL})
		if i == 0 { for k, v := range a.Annotations { dd.CommonAnnotations[k] = v } }
		for k, v := range dd.CommonAnnotations { if a.Annotations[k] != v { delete(dd.CommonAnnotations, k) } }
	}
	b, err := json.Marshal(dumpFixture{Name: name, Templates: idx, Data: dd, Want: want})
	require(err == nil, "encode fixture %s: %v", name, err)
	key := string(b)
	if dumpSeen[key] { return }
	dumpSeen[key] = true
	var f dumpFixture
	require(json.Unmarshal(b, &f) == nil, "re-decode fixture %s", name)
	dumped.Fixtures = append(dumped.Fixtures, f)
}

func writeDump() {
	path := os.Getenv("SLACK_DUMP_FIXTURES")
	if path == "" { return }
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	require(enc.Encode(dumped) == nil, "encode dump")
	require(os.WriteFile(path, buf.Bytes(), 0o644) == nil, "write %s", path)
}
