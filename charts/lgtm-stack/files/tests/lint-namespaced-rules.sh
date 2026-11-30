#!/usr/bin/env bash
# Lint a tenant's Loki rule files before they ship as ConfigMaps on the namespaced log-rules path (logRules.namespaced).
# Offline: bash + python3 with PyYAML. Prints file:line messages and exits non-zero on any violation.
set -euo pipefail
usage() { printf 'usage: lint-namespaced-rules.sh <rules-dir> <allowed-namespace> [<allowed-namespace>...] [--lane <file-glob>=<namespace>]...\n' >&2; exit 2; }
(( $# >= 2 )) || usage
[[ -d $1 ]] || { printf 'not a directory: %s\n' "$1" >&2; exit 2; }
exec python3 - "$@" <<'PY'
import fnmatch, glob, os, re, sys

try:
    import yaml
except ImportError:
    print("lint-namespaced-rules: python3 needs PyYAML", file=sys.stderr)
    sys.exit(2)

SEVERITIES = {"info", "warning", "critical"}
MAX_GROUPS = 10
MAX_RULES = 10
directory = sys.argv[1]
allowed, lanes = set(), []
args = iter(sys.argv[2:])
for arg in args:
    if arg == "--lane":
        spec = next(args, "")
        pattern, _, lane_ns = spec.partition("=")
        if not pattern or not lane_ns:
            print("lint-namespaced-rules: --lane needs <file-glob>=<namespace>", file=sys.stderr)
            sys.exit(2)
        lanes.append((pattern, lane_ns))
    else:
        allowed.add(arg)
if not allowed:
    print("lint-namespaced-rules: at least one allowed namespace is required", file=sys.stderr)
    sys.exit(2)
for pattern, lane_ns in lanes:
    if lane_ns not in allowed:
        print("lint-namespaced-rules: lane namespace %r is not an allowed namespace" % lane_ns, file=sys.stderr)
        sys.exit(2)
errors = []


def err(path, node, msg):
    errors.append("%s:%d: %s" % (path, node.start_mark.line + 1, msg))


def mapping(node):
    return {k.value: v for k, v in node.value} if isinstance(node, yaml.MappingNode) else {}


def scalar(node):
    return node.value if isinstance(node, yaml.ScalarNode) else None


files = sorted(glob.glob(os.path.join(directory, "*.yaml")) + glob.glob(os.path.join(directory, "*.yml")))
if not files:
    print("%s: no rule files" % directory, file=sys.stderr)
    sys.exit(1)

for pattern, lane_ns in lanes:
    if not any(fnmatch.fnmatch(os.path.basename(p), pattern) for p in files):
        print("lint-namespaced-rules: lane %r matches no rule file in %s" % (pattern, directory), file=sys.stderr)
        sys.exit(2)

for path in files:
    with open(path) as handle:
        try:
            root = yaml.compose(handle.read())
        except yaml.YAMLError as exc:
            errors.append("%s:1: not valid YAML: %s" % (path, str(exc).splitlines()[0]))
            continue
    # a file named for a lane may carry only that lane's namespace
    lane = next((ns for pattern, ns in lanes if fnmatch.fnmatch(os.path.basename(path), pattern)), None)
    groups = mapping(root).get("groups")
    if not isinstance(groups, yaml.SequenceNode):
        errors.append("%s:1: top level must have a groups list" % path)
        continue
    if len(groups.value) > MAX_GROUPS:
        err(path, groups, "%d groups; at most %d" % (len(groups.value), MAX_GROUPS))
    for group in groups.value:
        rules = mapping(group).get("rules")
        if not isinstance(rules, yaml.SequenceNode):
            err(path, group, "group has no rules list")
            continue
        if len(rules.value) > MAX_RULES:
            err(path, rules, "%d rules in one group; at most %d" % (len(rules.value), MAX_RULES))
        for rule in rules.value:
            fields = mapping(rule)
            if "alert" not in fields:
                err(path, rule, "only alert rules are allowed, not recording rules")
                continue
            labels = mapping(fields.get("labels"))
            ns_node = labels.get("namespace")
            ns = scalar(ns_node)
            if ns is None:
                err(path, rule, "alert needs a static namespace label")
            elif ns not in allowed:
                err(path, ns_node, "namespace label %r is not one of: %s" % (ns, ", ".join(sorted(allowed))))
            if lane and ns is not None and ns != lane:
                err(path, ns_node, "this file is the %r lane but its namespace label is %r" % (lane, ns))
            sev = labels.get("severity")
            if scalar(sev) not in SEVERITIES:
                err(path, sev or rule, "severity must be one of: %s" % ", ".join(sorted(SEVERITIES)))
            expr_node = fields.get("expr")
            expr = scalar(expr_node) or ""
            if not expr:
                err(path, rule, "alert has no expr")
            if "`" in expr or "#" in expr or any(re.search(r"[{}]", lit) for lit in re.findall(r'"(?:\\.|[^"\\])*"', expr)):
                err(path, expr_node, "backtick strings, # comments and braces inside string literals are not allowed in expr")
            for selector in re.findall(r"\{[^{}]*\}", expr):
                if "k8s_namespace_name" in selector:
                    err(path, expr_node, "k8s_namespace_name must be a pipeline filter, not inside the stream selector")
            if lane:
                for other in re.findall(r'k8s_namespace_name\s*=~?\s*"([^"]*)"', expr):
                    if other != lane:
                        err(path, expr_node, "this file is the %r lane but its filter uses namespace %r" % (lane, other))
            if ns in allowed:
                # every stream selector must be followed directly by the filter, so a second unfiltered sub-query fails
                pattern = r"\}\s*\|\s*k8s_namespace_name\s*=\s*\"%s\"(?=\s*(?:\||\)|\[|!|$))" % re.escape(ns)
                selectors = len(re.findall(r"\{[^{}]*\}", expr))
                if selectors == 0 or len(re.findall(pattern, expr)) != selectors:
                    err(path, expr_node, 'every stream selector needs the pipeline filter | k8s_namespace_name="%s" right after it' % ns)
            for scope, block in (("annotation", fields.get("annotations")), ("label", fields.get("labels"))):
                for key, value in mapping(block).items():
                    if key == "<<" or scalar(value) is None:
                        err(path, value, "%s %s must be a plain string (no merge keys or nested values)" % (scope, key))
                        continue
                    text = scalar(value)
                    rest = re.sub(r"\{\{\s*\$value\s*\}\}", "", text)
                    if "{{" in rest or "}}" in rest:
                        err(path, value, "%s %s may template only a bare {{ $value }} (counts and thresholds)" % (scope, key))

for line in errors:
    print(line, file=sys.stderr)
if errors:
    print("%d violation(s)" % len(errors), file=sys.stderr)
    sys.exit(1)
print("ok: %d file(s) clean for namespaces: %s" % (len(files), ", ".join(sorted(allowed))))
PY
