#!/usr/bin/env bash
set -euo pipefail

repository=${1:?Repository owner/name is required}
repository=$(printf '%s' "$repository" | tr '[:upper:]' '[:lower:]')
version=$(tr -d '\r\n' < images/otel-java-route-extension/VERSION)
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'VERSION must be a numeric major.minor.patch version' >&2
  exit 1
fi
image="ghcr.io/$repository/otel-java-route-extension"
: "${REGISTRY_USER:?REGISTRY_USER is required}" "${REGISTRY_TOKEN:?REGISTRY_TOKEN is required}"
# An anonymous request is denied while the package does not exist, which would block the first publish.
token=$(curl --config <(printf 'user = "%s:%s"\n' "$REGISTRY_USER" "$REGISTRY_TOKEN") \
  --fail --silent --show-error --connect-timeout 10 --max-time 30 --get \
  --data-urlencode 'service=ghcr.io' \
  --data-urlencode "scope=repository:$repository/otel-java-route-extension:pull" \
  https://ghcr.io/token | jq -er '.token | select(type == "string" and length > 0)')
status=$(curl --silent --show-error --connect-timeout 10 --max-time 30 --output /dev/null --write-out '%{http_code}' \
  --header "Authorization: Bearer $token" \
  --header 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
  "https://ghcr.io/v2/$repository/otel-java-route-extension/manifests/$version")
case "$status" in
  404) ;;
  200)
    echo "Version tag already exists: $image:$version" >&2
    exit 1
    ;;
  *)
    echo "Registry could not be read (HTTP $status)" >&2
    exit 1
    ;;
esac
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  printf 'image=%s\nversion=%s\n' "$image" "$version" >> "$GITHUB_OUTPUT"
fi
printf 'Version tag is available: %s:%s\n' "$image" "$version"
