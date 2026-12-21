package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"sort"
	"strconv"
	"strings"
)

type rule struct {
	Alert       string
	Labels      map[string]string
	Annotations map[string]string
}
type group struct{ Rules []rule }
type ruleFile struct{ Groups []group }

func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "FAIL explore-fixtures: "+format+"\n", args...)
	os.Exit(1)
}
func yqJSON(path string, v any) {
	out, err := exec.Command("yq", "-o=json", ".", path).Output()
	if err != nil {
		fail("yq %s: %v", path, err)
	}
	if err := json.Unmarshal(out, v); err != nil {
		fail("decode %s: %v", path, err)
	}
}

// Workload copies of a rule share its expression, so one fixture per catalogue id and severity covers them.
func ruleKey(labels map[string]string) string {
	return labels["catalogue_id"] + "/" + labels["severity"]
}

// Workload copies of a rule can share its name but not its pod selector, so the expression is looked up per workload.
func exprKey(name string, labels map[string]string) string {
	return name + "/" + labels["workload"]
}
func selector(name string, labels map[string]string) string {
	sel := "alertname=" + strconv.Quote(name)
	if v := labels["namespace"]; v != "" {
		sel += ",namespace=" + strconv.Quote(v)
	}
	if v := labels["service"]; v != "" {
		sel += ",service=" + strconv.Quote(v)
	}
	return "ALERTS{" + sel + "}"
}
func anySample(expr, evalTime string) map[string]any {
	return map[string]any{"expr": "clamp_max(count(" + expr + "), 1)", "eval_time": evalTime, "exp_samples": []any{map[string]any{"labels": "{}", "value": 1}}}
}

// Usage: explore-fixtures <rules.yaml> <tests.yaml> [<rules.yaml> <tests.yaml>...]; rewrites each tests file in place.
func main() {
	args := os.Args[1:]
	if len(args) == 0 || len(args)%2 != 0 {
		fail("expected rules and tests file pairs")
	}
	rendered := map[string]bool{}
	fired := map[string]bool{}
	checks := 0
	for i := 0; i < len(args); i += 2 {
		var rf ruleFile
		yqJSON(args[i], &rf)
		exprs := map[string]string{}
		for _, g := range rf.Groups {
			for _, r := range g.Rules {
				if r.Alert == "" {
					continue
				}
				rendered[ruleKey(r.Labels)] = true
				if r.Annotations["explore_log_filter"] != "" {
					fail("metric rule %s carries a log filter", r.Alert)
				}
				exprs[exprKey(r.Alert, r.Labels)] = r.Annotations["explore_expr"]
			}
		}
		var tf map[string]any
		yqJSON(args[i+1], &tf)
		tests, _ := tf["tests"].([]any)
		for _, t := range tests {
			test := t.(map[string]any)
			var added []any
			for _, a := range asList(test["alert_rule_test"]) {
				art := a.(map[string]any)
				name, _ := art["alertname"].(string)
				for _, e := range asList(art["exp_alerts"]) {
					labels := map[string]string{}
					if m, ok := e.(map[string]any)["exp_labels"].(map[string]any); ok {
						for k, v := range m {
							labels[k], _ = v.(string)
						}
					}
					expr, known := exprs[exprKey(name, labels)]
					if !known {
						fail("fixture fires %q (workload %q), which is not a rendered rule in %s", name, labels["workload"], args[i])
					}
					if expr == "" {
						fail("%s carries no explore_expr annotation", name)
					}
					at, _ := art["eval_time"].(string)
					added = append(added, anySample(expr, at), anySample(selector(name, labels), at))
					fired[ruleKey(labels)] = true
					checks += 2
				}
			}
			if added != nil {
				test["promql_expr_test"] = append(asList(test["promql_expr_test"]), added...)
			}
		}
		var buf bytes.Buffer
		enc := json.NewEncoder(&buf)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(tf); err != nil {
			fail("encode: %v", err)
		}
		if err := os.WriteFile(args[i+1], buf.Bytes(), 0o600); err != nil {
			fail("write: %v", err)
		}
	}
	var missing []string
	for name := range rendered {
		if !fired[name] {
			missing = append(missing, name)
		}
	}
	sort.Strings(missing)
	if len(rendered) == 0 || len(missing) > 0 {
		fail("catalogue rules without a firing fixture (rendered %d): %s", len(rendered), strings.Join(missing, ", "))
	}
	fmt.Printf("PASS explore-fixtures: %d catalogue rules (id and severity) each fire a fixture; %d promql_expr_test checks added\n", len(rendered), checks)
}
func asList(v any) []any {
	l, _ := v.([]any)
	return l
}
