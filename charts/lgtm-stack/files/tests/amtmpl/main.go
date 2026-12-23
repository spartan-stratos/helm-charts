// Renders the Slack matrix fixtures with Alertmanager's own template package and compares
// the result byte-for-byte with the harness output dumped by SLACK_DUMP_FIXTURES.
package main

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/prometheus/alertmanager/template"
)

type templates struct {
	Title     string `json:"title"`
	TitleLink string `json:"titleLink"`
	Text      string `json:"text"`
}

type fixture struct {
	Name      string        `json:"name"`
	Templates int           `json:"templates"`
	Data      template.Data `json:"data"`
	Want      templates     `json:"want"`
}

type dump struct {
	Templates []templates `json:"templates"`
	Fixtures  []fixture   `json:"fixtures"`
}

func window(s string, i int) string {
	lo, hi := max(i-40, 0), min(i+40, len(s))
	if lo > len(s) {
		lo = len(s)
	}
	return fmt.Sprintf("%q", s[lo:hi])
}

func firstDiff(a, b string) int {
	i := 0
	for i < len(a) && i < len(b) && a[i] == b[i] {
		i++
	}
	return i
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--live-links" {
		liveLinks()
		return
	}
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: amtmpl <fixtures.json>")
		os.Exit(2)
	}
	raw, err := os.ReadFile(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, "read dump:", err)
		os.Exit(2)
	}
	var d dump
	if err := json.Unmarshal(raw, &d); err != nil || len(d.Fixtures) == 0 {
		fmt.Fprintf(os.Stderr, "dump has no usable fixtures: %v\n", err)
		os.Exit(2)
	}
	tmpl, err := template.FromGlobs(nil)
	if err != nil {
		fmt.Fprintln(os.Stderr, "alertmanager template init:", err)
		os.Exit(2)
	}
	failures, compared := 0, 0
	for _, f := range d.Fixtures {
		src := d.Templates[f.Templates]
		for _, c := range []struct{ field, source, want string }{
			{"title", src.Title, f.Want.Title},
			{"titleLink", src.TitleLink, f.Want.TitleLink},
			{"text", src.Text, f.Want.Text},
		} {
			compared++
			got, err := tmpl.ExecuteTextString(c.source, f.Data)
			if err != nil {
				failures++
				fmt.Printf("FAIL %s [%s]: alertmanager engine error: %v\n", f.Name, c.field, err)
				continue
			}
			if got != c.want {
				failures++
				i := firstDiff(got, c.want)
				fmt.Printf("FAIL %s [%s]: first difference at offset %d\n  alertmanager: %s\n  harness:      %s\n", f.Name, c.field, i, window(got, i), window(c.want, i))
			}
		}
	}
	if failures > 0 {
		fmt.Printf("Slack engine FAIL: %d of %d renders differ from Alertmanager's engine\n", failures, compared)
		os.Exit(1)
	}
	fmt.Printf("Slack engine PASS: %d fixtures, %d renders identical to Alertmanager's engine\n", len(d.Fixtures), compared)
}
