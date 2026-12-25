#!/usr/bin/env bash
set -euo pipefail

if [[ ${0##*/} == curl ]]; then
  if [[ ${!#} == https://ghcr.io/token ]]; then
    if [[ $REGISTRY_CASE == token-error || " $* " != *' --config '* ]]; then
      echo 'curl: (22) authorization denied' >&2
      exit 22
    fi
    printf '{"token":"stub-token"}\n'
    exit 0
  fi
  case "$REGISTRY_CASE" in
    exists) printf '200' ;;
    missing) printf '404' ;;
    unauthorized) printf '401' ;;
    forbidden) printf '403' ;;
    server-error) printf '503' ;;
    network-error) echo 'curl: (6) Could not resolve host' >&2; exit 6 ;;
    *) exit 99 ;;
  esac
  exit 0
fi

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
ln -s "$root/.github/scripts/otel-java-route-extension/test-check-version.sh" "$scratch/curl"
export PATH="$scratch:$PATH"
unset GITHUB_OUTPUT REGISTRY_USER REGISTRY_TOKEN
cd "$root"
if REGISTRY_CASE=missing bash .github/scripts/otel-java-route-extension/check-version.sh Example/Repository; then
  echo 'FAIL: missing credentials were accepted' >&2
  exit 1
fi
echo 'PASS: missing credentials'
export REGISTRY_USER=stub-user REGISTRY_TOKEN=stub-password
for scenario in exists missing unauthorized forbidden server-error network-error token-error; do
  export REGISTRY_CASE=$scenario
  if bash .github/scripts/otel-java-route-extension/check-version.sh Example/Repository; then
    if [[ $scenario != missing ]]; then
      echo "FAIL: $scenario unexpectedly succeeded" >&2
      exit 1
    fi
  elif [[ $scenario == missing ]]; then
    echo 'FAIL: missing tag was rejected' >&2
    exit 1
  fi
  printf 'PASS: %s\n' "$scenario"
done
