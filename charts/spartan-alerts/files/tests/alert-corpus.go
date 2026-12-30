package main

import (
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

var matcherRe = regexp.MustCompile(`([A-Za-z_][A-Za-z0-9_]*)\s*(=~|!~|!=|=)\s*("(?:[^"\\]|\\.)*")`)

var leftoverMatcher = regexp.MustCompile(`\{[^{}]*[A-Za-z0-9][^{}]*\}`)

const (
	testsDir   = "charts/spartan-alerts/files/tests/"
	lgtmTests  = "charts/lgtm-stack/files/tests/*.test.yaml"
	shapesFile = testsDir + "alert-label-shapes.yaml"
)

type promtoolFile struct {
	Tests []struct {
		AlertRuleTest []struct {
			Alertname string
			ExpAlerts []struct {
				ExpLabels      map[string]any `json:"exp_labels"`
				ExpAnnotations map[string]any `json:"exp_annotations"`
			} `json:"exp_alerts"`
		} `json:"alert_rule_test"`
	}
}

func text(m map[string]any) map[string]string {
	out := map[string]string{}
	for k, v := range m {
		out[k] = fmt.Sprint(v)
	}
	return out
}

func readJSON(path string, v any) {
	must(json.Unmarshal(command(nil, "yq", "-o=json", ".", path), v))
}

func fixtureAlerts(files []string, annotations map[string]map[string]string) []Alert {
	var out []Alert
	for _, f := range files {
		var pf promtoolFile
		readJSON(f, &pf)
		for _, t := range pf.Tests {
			for _, art := range t.AlertRuleTest {
				for _, e := range art.ExpAlerts {
					labels := text(e.ExpLabels)
					labels["alertname"] = art.Alertname
					notes := text(e.ExpAnnotations)
					for k, v := range annotations[art.Alertname] {
						if k == "summary" || k == "description" {
							continue
						}
						notes[k] = v
					}
					out = append(out, Alert{Status: "firing", Labels: labels, Annotations: notes})
				}
			}
		}
	}
	return out
}

func renderedAnnotations() map[string]map[string]string {
	notes := map[string]map[string]string{}
	for _, values := range []string{"catalogue-values.yaml", "catalogue-workloads-values.yaml", "rds-derived-values.yaml", "slo-values.yaml"} {
		raw := command(nil, "helm", "template", "t", "charts/spartan-alerts", "-f", testsDir+values, "-s", "templates/catalogue-rules.yaml")
		var doc struct {
			Spec struct {
				Groups []struct {
					Rules []struct {
						Alert       string
						Annotations map[string]string
					}
				}
			}
		}
		must(json.Unmarshal(command(raw, "yq", "-o=json", "."), &doc))
		for _, g := range doc.Spec.Groups {
			for _, r := range g.Rules {
				notes[r.Alert] = r.Annotations
			}
		}
	}
	return notes
}

func corpus() (map[string][]Alert, int) {
	catalogue := fixtureAlerts([]string{testsDir + "catalogue-rules.test.yaml", testsDir + "rds-derived-rules.test.yaml", testsDir + "slo-rules.test.yaml"}, renderedAnnotations())
	lgtmFiles, err := filepath.Glob(lgtmTests)
	must(err)
	sort.Strings(lgtmFiles)
	var shapes struct {
		Shapes []struct {
			Name        string
			Labels      map[string]any
			Annotations map[string]any
		}
	}
	readJSON(shapesFile, &shapes)
	var shaped []Alert
	for _, s := range shapes.Shapes {
		shaped = append(shaped, Alert{Status: "firing", Labels: text(s.Labels), Annotations: text(s.Annotations)})
	}
	sources := map[string][]Alert{"catalogue": catalogue, "lgtm-stack": fixtureAlerts(lgtmFiles, nil), "shapes": shaped, "log-catalogue": logAlerts()}
	total := 0
	for name, alerts := range sources {
		check(len(alerts) > 0, "empty alert corpus: "+name)
		total += len(alerts)
	}
	return sources, total
}

func logAlerts() []Alert {
	var alerts []Alert
	for _, mode := range []string{"text", "level"} {
		for _, source := range []string{"log-catalogue", "log-volume"} {
			for _, selector := range []string{`{service_name=~".+"}`, `{service_name="worker-${ENV}"}`} {
				alerts = append(alerts, renderedLogAlerts(mode, source, selector)...)
			}
		}
	}
	return alerts
}

func renderedLogAlerts(mode, source, selector string) []Alert {
	args := []string{"template", "t", "charts/spartan-alerts", "--namespace", "acme", "-f", testsDir + "log-rules-values.yaml", "--set", "env=dev", "--set", "logCatalogue.errorMatch=" + mode, "--set", "logVolume.enabled=true", "-s", "templates/" + source + "-rules.yaml"}
	field := "logCatalogue"
	if source == "log-volume" {
		field = "logVolume"
	}
	values, err := json.Marshal(map[string]any{field: map[string]string{"selector": selector}})
	must(err)
	raw := command(values, "helm", append(args, "-f", "-")...)
	var rendered struct{ Data map[string]string }
	must(json.Unmarshal(command(raw, "yq", "-o=json", "."), &rendered))
	var rules struct {
		Groups []struct {
			Rules []struct {
				Alert, Expr         string
				Labels, Annotations map[string]string
			}
		}
	}
	must(json.Unmarshal(command([]byte(rendered.Data[source+".yaml"]), "yq", "-o=json", "."), &rules))
	want := map[string]string{"LogErrorBurst": `(?i)(\bERROR\b|"acme"|Exception)`, "LogOutOfMemory": `\b(OutOfMemoryError|StackOverflowError)`}
	if mode == "level" {
		delete(want, "LogErrorBurst")
	}
	var alerts []Alert
	filtered := 0
	for _, g := range rules.Groups {
		for _, r := range g.Rules {
			expanded := r.Annotations["explore_log_selector"]
			check(expanded != "" && !strings.Contains(expanded, "${") && strings.Contains(r.Expr, expanded), "log selector annotation differs from rule selector: "+r.Alert)
			expected := strings.ReplaceAll(selector, "${ENV}", "dev")
			if source == "log-catalogue" {
				expected += " | k8s_namespace_name=" + strconv.Quote("acme")
			}
			check(expanded == expected, "log selector annotation differs from configured selector")
			pattern := r.Annotations["explore_log_filter"]
			check(pattern == want[r.Alert], "log annotation differs from expanded raw pattern: "+r.Alert)
			if pattern != "" {
				filtered++
				check(strings.Contains(r.Expr, "|~ "+strconv.Quote(pattern)+" ["), "log annotation differs from rule pattern")
			}
			if mode == "level" && r.Alert == "LogErrorBurst" {
				level := r.Annotations["explore_log_level"]
				check(level != "" && strings.Contains(r.Expr, "| detected_level=~"+strconv.Quote(level)+" ["), "log level annotation differs from rule level")
			}
			r.Labels["alertname"] = r.Alert
			alerts = append(alerts, Alert{Status: "firing", Labels: r.Labels, Annotations: r.Annotations})
		}
	}
	wantFiltered, wantRules := len(want), 5
	if source == "log-volume" {
		wantFiltered, wantRules = 0, 2
	}
	check(filtered == wantFiltered && len(alerts) == wantRules, "unexpected log rule or pattern annotation count")
	return alerts
}

func queryMatchers(expr string) (keys, values, ops []string) {
	for _, m := range matcherRe.FindAllStringSubmatch(expr, -1) {
		v, err := strconv.Unquote(m[3])
		must(err)
		keys, ops, values = append(keys, m[1]), append(ops, m[2]), append(values, v)
	}
	return
}

// Every matcher the template generates must come from the alert; only the HPA branch may fall back to the release namespace.
func corpusMetrics(raw string, a Alert, who string) {
	u, err := url.Parse(raw)
	must(err)
	var panes map[string]struct{ Queries []struct{ Expr string } }
	must(json.Unmarshal([]byte(u.Query().Get("panes")), &panes))
	queries := panes["a"].Queries
	check(len(queries) > 0, who+": no metrics query")
	for _, q := range queries {
		check(!strings.Contains(q.Expr, "${"), fmt.Sprintf("%s: unexpanded token in %q", who, q.Expr))
	}
	keys, values, ops := func() (k, v, o []string) {
		for _, q := range queries {
			qk, qv, qo := queryMatchers(q.Expr)
			k, v, o = append(k, qk...), append(v, qv...), append(o, qo...)
		}
		return
	}()
	if e := a.Annotations["explore_expr"]; e != "" {
		check(len(queries) == 1 && queries[0].Expr == e, fmt.Sprintf("%s: explore_expr altered: got %q want %q", who, queries[0].Expr, e))
		return
	}
	for _, q := range queries {
		rest := matcherRe.ReplaceAllString(q.Expr, "")
		check(!strings.Contains(rest, "%!") && !strings.Contains(rest, "<no value>") && !leftoverMatcher.MatchString(rest), fmt.Sprintf("%s: unparseable matcher in %q", who, q.Expr))
	}
	hpa := a.Labels["horizontalpodautoscaler"] != ""
	for i, k := range keys {
		have, ok := a.Labels[k]
		if hpa && k == "namespace" && !ok {
			check(values[i] == "acme", who+": HPA namespace fallback must be the release namespace")
			continue
		}
		check(ok, fmt.Sprintf("%s: matcher %s=%q on a label the alert lacks", who, k, values[i]))
		check(ops[i] == "=" && have == values[i], fmt.Sprintf("%s: matcher %s%s%q differs from alert value %q", who, k, ops[i], values[i], have))
	}
}

func checkCatalogueSummaries() {
	var catalogue struct {
		Rules []struct{ Alert, Unit, Summary string }
	}
	readJSON("charts/spartan-alerts/files/catalogue.yaml", &catalogue)
	check(len(catalogue.Rules) > 0, "empty catalogue summary coverage")
	formats := map[string]string{
		"ratio":   `{{ $value | humanizePercentage }}`,
		"percent": `{{ $value | printf "%.0f" }}%`,
		"bytes":   `{{ $value | humanize1024 }}B`,
		"seconds": `{{ $value | humanizeDuration }}`,
	}
	for _, r := range catalogue.Rules {
		if r.Alert == "Http5xx" {
			check(r.Summary == `${SERVICE_SHORT} HTTP 5xx above ${THRESHOLD} of requests, {{ $value | printf "%.0f" }} errors in 5 minutes`, "Http5xx summary must format the plain error count exactly")
			continue
		}
		if format, measured := formats[r.Unit]; measured {
			check(strings.Contains(r.Summary, format), fmt.Sprintf("%s summary must format measured value for unit %s", r.Alert, r.Unit))
		}
	}
}

func corpusChecks(configs []Config) {
	checkCatalogueSummaries()
	sources, total := corpus()
	start := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	var names []string
	for name := range sources {
		names = append(names, name)
	}
	sort.Strings(names)
	var summary []string
	for _, name := range names {
		for i, a := range sources[name] {
			a.StartsAt, a.EndsAt = start, start.Add(time.Hour)
			who := fmt.Sprintf("%s#%d %s", name, i, a.Labels["alertname"])
			for _, c := range configs {
				links := regexp.MustCompile(`<([^<>]+)\|Metrics>`).FindAllStringSubmatch(execute(c.Text, Data{"firing", Alerts{a}, map[string]string{"alertname": "Example"}}), -1)
				check(len(links) == 1, who+": expected one Metrics link")
				corpusMetrics(links[0][1], a, who)
				logs := regexp.MustCompile(`<([^<>]+)\|Logs>`).FindAllStringSubmatch(execute(c.Text, Data{"firing", Alerts{a}, map[string]string{"alertname": "Example"}}), -1)
				check(len(logs) == 1, who+": expected one Logs link")
				link(logs[0][1], a, "loki")
				if name == "log-catalogue" && a.Labels["alertname"] == "LogErrorBurst" {
					fmt.Println("LogErrorBurst Logs link: " + logs[0][1])
				}
			}
		}
		summary = append(summary, fmt.Sprintf("%s=%d", name, len(sources[name])))
	}
	fmt.Fprintf(os.Stdout, "PASS Metrics link label matchers: %d alerts (%s)\n", total, strings.Join(summary, " "))
}
