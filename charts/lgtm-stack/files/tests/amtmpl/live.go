package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	text "text/template"

	"github.com/prometheus/alertmanager/pkg/labels"
	"github.com/prometheus/alertmanager/template"
	"golang.org/x/text/cases"
	"golang.org/x/text/language"
	"gopkg.in/yaml.v2"
)

type liveRoute struct {
	Receiver string            `yaml:"receiver"`
	Match    map[string]string `yaml:"match"`
	MatchRE  map[string]string `yaml:"match_re"`
	Matchers []string          `yaml:"matchers"`
	Continue bool              `yaml:"continue"`
	Routes   []*liveRoute      `yaml:"routes"`
}

func (r *liveRoute) receivers(values template.KV, inherited string) ([]string, error) {
	for key, want := range r.Match {
		if values[key] != want {
			return nil, nil
		}
	}
	for key, pattern := range r.MatchRE {
		compiled, err := regexp.Compile("^(?:" + pattern + ")$")
		if err != nil {
			return nil, err
		}
		if !compiled.MatchString(values[key]) {
			return nil, nil
		}
	}
	for _, source := range r.Matchers {
		matchers, err := labels.ParseMatchers(source)
		if err != nil {
			return nil, err
		}
		for _, matcher := range matchers {
			if !matcher.Matches(values[matcher.Name]) {
				return nil, nil
			}
		}
	}
	if r.Receiver != "" {
		inherited = r.Receiver
	}
	result := []string{}
	for _, child := range r.Routes {
		matched, err := child.receivers(values, inherited)
		if err != nil {
			return nil, err
		}
		result = append(result, matched...)
		if len(matched) > 0 && !child.Continue {
			break
		}
	}
	if len(result) == 0 {
		result = append(result, inherited)
	}
	return result, nil
}

func liveLinks() {
	var input struct {
		Config      string
		Sources     map[string][]string
		Datasources []struct {
			Namespace string
			Content   string
		}
		Samples []struct {
			Data   template.Data
			Expand bool
		}
	}
	fail := func() { fmt.Fprintln(os.Stderr, "live template rendering failed"); os.Exit(2) }
	if json.NewDecoder(os.Stdin).Decode(&input) != nil {
		fail()
	}
	var cfg struct {
		Route     *liveRoute `yaml:"route"`
		Templates []string   `yaml:"templates"`
		Receivers []struct {
			Name  string `yaml:"name"`
			Slack []struct {
				Title     string `yaml:"title"`
				TitleLink string `yaml:"title_link"`
				Text      string `yaml:"text"`
			} `yaml:"slack_configs"`
		} `yaml:"receivers"`
	}
	if yaml.Unmarshal([]byte(input.Config), &cfg) != nil || cfg.Route == nil {
		fail()
	}
	t, err := template.FromGlobs(nil)
	if err != nil {
		fail()
	}
	for _, pattern := range cfg.Templates {
		found := false
		names := []string{}
		for name := range input.Sources {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			sources := input.Sources[name]
			matched, err := filepath.Match(filepath.Base(pattern), name)
			if err != nil {
				fail()
			}
			if !matched {
				continue
			}
			if len(sources) != 1 {
				fail()
			}
			found = true
			if t.Parse(strings.NewReader(sources[0])) != nil {
				fail()
			}
		}
		if !found && !strings.ContainsAny(pattern, "*?[") {
			fail()
		}
	}
	type rendered struct {
		Sample    int    `json:"sample"`
		Title     string `json:"title"`
		TitleLink string `json:"titleLink"`
		Text      string `json:"text"`
	}
	output := []rendered{}
	templates := []string{}
	for _, sources := range input.Sources {
		templates = append(templates, sources...)
	}
	for _, receiver := range cfg.Receivers {
		for _, slack := range receiver.Slack {
			templates = append(templates, slack.Title, slack.TitleLink, slack.Text)
		}
	}
	templateErrors := []int{}
	for i, sample := range input.Samples {
		if sample.Expand && !expandSample(&sample.Data) {
			templateErrors = append(templateErrors, i)
		}
		matchedRoutes, err := cfg.Route.receivers(sample.Data.CommonLabels, "")
		if err != nil {
			fail()
		}
		for _, matched := range matchedRoutes {
			sample.Data.Receiver = matched
			for _, receiver := range cfg.Receivers {
				if receiver.Name != matched {
					continue
				}
				for _, slack := range receiver.Slack {
					values := []string{}
					for _, source := range []string{slack.Title, slack.TitleLink, slack.Text} {
						value, err := t.ExecuteTextString(source, sample.Data)
						if err != nil {
							fail()
						}
						values = append(values, value)
					}
					output = append(output, rendered{i, values[0], values[1], values[2]})
				}
			}
		}
	}
	datasources := []liveDatasource{}
	for _, source := range input.Datasources {
		datasources = append(datasources, parseDatasources(source.Namespace, source.Content)...)
	}
	result := map[string]interface{}{"rendered": output, "templates": templates, "datasources": datasources, "templateErrors": templateErrors}
	if json.NewEncoder(os.Stdout).Encode(result) != nil {
		fail()
	}
}

var linkAnnotations = []string{"trace_query", "dashboard_url", "log_filter", "explore_expr", "explore_log_filter", "service_namespace"}

// /api/v1/rules returns unexpanded annotations; only the ones that shape links are expanded.
func expandSample(data *template.Data) bool {
	ok := true
	for i := range data.Alerts {
		alert := &data.Alerts[i]
		for _, name := range linkAnnotations {
			source, found := alert.Annotations[name]
			if !found {
				continue
			}
			value, err := expandAnnotation(source, alert.Labels)
			if err != nil {
				ok = false
				continue
			}
			alert.Annotations[name] = value
			data.CommonAnnotations[name] = value
		}
	}
	return ok
}

func expandAnnotation(source string, values template.KV) (string, error) {
	// The values themselves are unknown offline and none of them belongs in a link.
	stub := func(...interface{}) string { return "" }
	funcs := text.FuncMap{
		"toUpper": strings.ToUpper,
		"toLower": strings.ToLower,
		"title":   cases.Title(language.AmericanEnglish, cases.NoLower).String,
		"match":   regexp.MatchString,
		"reReplaceAll": func(pattern, replacement, source string) (string, error) {
			compiled, err := regexp.Compile(pattern)
			if err != nil {
				return "", err
			}
			return compiled.ReplaceAllString(source, replacement), nil
		},
	}
	for _, name := range []string{"humanize", "humanize1024", "humanizeDuration", "humanizePercentage", "humanizeTimestamp"} {
		funcs[name] = stub
	}
	const prefix = "{{$labels := .Labels}}{{$externalLabels := .ExternalLabels}}{{$externalURL := .ExternalURL}}{{$value := .Value}}"
	parsed, err := text.New("annotation").Funcs(funcs).Option("missingkey=zero").Parse(prefix + source)
	if err != nil {
		return "", err
	}
	var out strings.Builder
	err = parsed.Execute(&out, struct {
		Labels         map[string]string
		ExternalLabels map[string]string
		ExternalURL    string
		Value          float64
	}{Labels: values})
	return out.String(), err
}

type liveDatasource struct {
	Org       string `json:"org"`
	UID       string `json:"uid"`
	Type      string `json:"type"`
	URL       string `json:"url"`
	Tenant    string `json:"tenant"`
	Namespace string `json:"namespace"`
}

// Only the tenant header leaves this function; other secureJsonData fields are dropped.
func parseDatasources(namespace, content string) []liveDatasource {
	var doc struct {
		Datasources []struct {
			OrgID          int                    `yaml:"orgId"`
			UID            string                 `yaml:"uid"`
			Type           string                 `yaml:"type"`
			URL            string                 `yaml:"url"`
			JSONData       map[string]interface{} `yaml:"jsonData"`
			SecureJSONData map[string]interface{} `yaml:"secureJsonData"`
		} `yaml:"datasources"`
	}
	if yaml.Unmarshal([]byte(content), &doc) != nil {
		return nil
	}
	result := []liveDatasource{}
	for _, ds := range doc.Datasources {
		if ds.OrgID == 0 {
			ds.OrgID = 1
		}
		tenant := ""
		for key, name := range ds.JSONData {
			header, ok := name.(string)
			if !ok || !strings.HasPrefix(key, "httpHeaderName") || !strings.EqualFold(header, "X-Scope-OrgID") {
				continue
			}
			tenant, _ = ds.SecureJSONData["httpHeaderValue"+strings.TrimPrefix(key, "httpHeaderName")].(string)
		}
		result = append(result, liveDatasource{strconv.Itoa(ds.OrgID), ds.UID, ds.Type, ds.URL, tenant, namespace})
	}
	return result
}
