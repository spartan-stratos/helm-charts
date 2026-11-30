#!/usr/bin/env bash
# Load a rule directory into the pinned Loki the way the chart mounts it (ConfigMap layout, auth on) and prove it
# loads, evaluates healthy and stays visible only to its own tenant. A malformed file stops rule sync for every tenant.
set -euo pipefail
umask 077
usage() { printf 'usage: test-loki-rules-load.sh <rules-dir> <tenant>\n' >&2; exit 2; }
(( $# == 2 )) || usage
rules_src=$1
tenant=$2
fail() { printf 'Loki rules load failed: %s\n' "$*" >&2; exit 1; }
[[ -d $rules_src ]] || fail "not a directory: $rules_src"
[[ $tenant =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || fail "invalid tenant id: $tenant"
[[ $tenant != foreign && $tenant != nobody ]] || fail "tenant id $tenant is reserved for the isolation controls"
for tool in docker curl jq yq; do command -v "$tool" >/dev/null || fail "missing $tool"; done
shopt -s nullglob
files=("$rules_src"/*.yaml "$rules_src"/*.yml)
(( ${#files[@]} > 0 )) || fail "no rule files in $rules_src"

# appVersion of loki chart 18.13.7, the chart version the stack pins
loki_image=docker.io/grafana/loki:3.7.8
tmp=$(mktemp -d "${TMPDIR:-/tmp}/loki-rules-load.XXXXXXXX")
name=$(basename "$tmp")
started=false
cleanup() {
  run_exit=$?
  trap - EXIT
  if (( run_exit != 0 )) && $started; then docker logs --tail 15 "$name" >&2 || true; fi
  if $started; then docker rm -fv "$name" >/dev/null || run_exit=1; fi
  rm -rf -- "$tmp"
  exit "$run_exit"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# kubelet projects a ConfigMap as ..data -> ..<timestamp>/ with each key a symlink through ..data
stage_tenant() { # tenant source-files...
  local id=$1 dir ts=..2026_01_01_00_00_00.000000000 file base
  shift
  dir=$tmp/rules/$id
  mkdir -p "$dir/$ts"
  for file in "$@"; do
    base=$(basename "$file")
    cp "$file" "$dir/$ts/$base"
    ln -s "..data/$base" "$dir/$base"
  done
  ln -s "$ts" "$dir/..data"
}
stage_tenant "$tenant" "${files[@]}"
cat > "$tmp/foreign.yaml" <<'YAML'
groups:
  - name: foreign-only-group
    interval: 1m
    rules:
      - alert: ForeignOnlyAlert
        expr: 'sum(count_over_time({service_name="foreign-svc", deployment_environment="dev"} |= "x" [5m])) > 0'
        labels: { severity: warning, env: dev, service: foreign-svc }
YAML
stage_tenant foreign "$tmp/foreign.yaml"
cat > "$tmp/loki.yaml" <<'YAML'
auth_enabled: true
server: { http_listen_port: 3100, grpc_listen_port: 9096, log_level: info }
common:
  instance_addr: 127.0.0.1
  path_prefix: /loki
  replication_factor: 1
  ring: { kvstore: { store: inmemory } }
  storage: { filesystem: { chunks_directory: /loki/chunks, rules_directory: /rules } }
schema_config:
  configs:
    - { from: "2024-04-01", store: tsdb, object_store: filesystem, schema: v13, index: { prefix: loki_index_, period: 24h } }
limits_config: { allow_structured_metadata: true }
ruler:
  wal: { dir: /tmp/ruler-wal }
  storage: { type: local, local: { directory: /rules } }
  rule_path: /tmp/rules-tmp
  alertmanager_url: http://127.0.0.1:1
  enable_alertmanager_v2: true
  enable_api: true
  poll_interval: 2s
  ring: { kvstore: { store: inmemory } }
YAML
chmod -R a+rX "$tmp"
docker run -d --name "$name" -p 127.0.0.1::3100 -v "$tmp/loki.yaml:/etc/loki/loki.yaml:ro" -v "$tmp/rules:/rules:ro" \
  "$loki_image" -config.file=/etc/loki/loki.yaml >/dev/null
started=true
hostport=$(docker port "$name" 3100/tcp | head -n1)
base=http://${hostport}

api() { curl -sS -m 10 -H "X-Scope-OrgID: $1" "$base$2"; }
deadline=$(( SECONDS + 120 ))
until [[ $(curl -sS -m 5 -o /dev/null -w '%{http_code}' "$base/ready" 2>/dev/null || true) == 200 ]]; do
  (( SECONDS < deadline )) || fail 'Loki did not become ready in 120s'
  sleep 2
done

# one yq call per file: a multi-file call prints a --- document separator between the inputs
expected=$(for file in "${files[@]}"; do yq -r '.groups[].name' "$file"; done | sort)
[[ -n $expected ]] || fail 'the rule files define no groups'
listed() { api "$1" /loki/api/v1/rules 2>/dev/null | yq -r '.[][].name' 2>/dev/null | sort || true; }
# the ruler logs this once per poll while any tenant's file does not parse, and then no tenant loads
unparsable() { local logs; logs=$(docker logs "$name" 2>&1); [[ $logs == *'msg="unable to list rules"'* ]]; }
deadline=$(( SECONDS + 120 ))
until [[ $(listed "$tenant") == "$expected" ]]; do
  ! unparsable || fail 'the ruler could not list rules: a rule file is malformed'
  (( SECONDS < deadline )) || fail "tenant $tenant did not list exactly its groups within 120s (expected: $(tr '\n' ' ' <<<"$expected"); listed: $(listed "$tenant" | tr '\n' ' '))"
  sleep 2
done
printf 'ok: %s lists exactly its groups: %s\n' "$tenant" "$(tr '\n' ' ' <<<"$expected")"

# every rule evaluates without error; wait for the first evaluation of each group
deadline=$(( SECONDS + 120 ))
until [[ $(api "$tenant" /prometheus/api/v1/rules | jq '[.data.groups[].rules[] | select(.health == "unknown")] | length') == 0 ]]; do
  (( SECONDS < deadline )) || fail 'rules did not finish a first evaluation within 120s'
  sleep 2
done
expected_rules=$(for file in "${files[@]}"; do yq '[.groups[].rules[]] | length' "$file"; done | jq -s 'add')
loaded_rules=$(api "$tenant" /prometheus/api/v1/rules | jq '[.data.groups[].rules[]] | length')
[[ $loaded_rules -gt 0 && $loaded_rules == "$expected_rules" ]] || fail "expected $expected_rules rules loaded, got $loaded_rules"
bad=$(api "$tenant" /prometheus/api/v1/rules | jq '[.data.groups[].rules[] | select(.health != "ok")] | length')
[[ $bad == 0 ]] || fail "$bad rule(s) are not healthy"
printf 'ok: all %s rules evaluated healthy\n' "$loaded_rules"

# isolation: the foreign tenant has its own group, sees none of this tenant's, and an unknown tenant sees nothing
foreign_seen=$(listed foreign)
tenant_seen=$(listed "$tenant")
[[ $foreign_seen == foreign-only-group ]] || fail "tenant foreign should list only foreign-only-group, got: $(tr '\n' ' ' <<<"$foreign_seen")"
[[ -z $(listed nobody) ]] || fail 'an unknown tenant lists rule groups'
[[ $tenant_seen == "$expected" ]] || fail "tenant $tenant lists a group it does not own: $(tr '\n' ' ' <<<"$tenant_seen")"
[[ $(curl -sS -m 10 -o /dev/null -w '%{http_code}' "$base/loki/api/v1/rules") == 401 ]] || fail 'the ruler API answered without an X-Scope-OrgID header'
printf 'ok: rules are visible only to their own tenant\n'

# negative control: a malformed file dropped into the live tenant directory must be reported, or this check cannot fail
! unparsable || fail 'the ruler reported list errors although every rule file is valid'
control=$tmp/rules/$tenant/..2026_01_01_00_00_00.000000000
printf 'groups:\n  - name: control\n    rules:\n      - alert: Control\n        expr: "sum(count_over_time({a=\\"b\\"} |= [1h])) >"\n' > "$control/zz-control.yaml"
ln -s ..data/zz-control.yaml "$tmp/rules/$tenant/zz-control.yaml"
chmod -R a+rX "$tmp"
deadline=$(( SECONDS + 60 ))
until unparsable; do
  (( SECONDS < deadline )) || fail 'a malformed rule file was not reported by the ruler'
  sleep 2
done
printf 'ok: a malformed rule file is reported (negative control)\n'
