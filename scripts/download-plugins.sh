#!/bin/bash
# Downloads the plugins listed in plugins.txt plus all of their required
# (non-optional) transitive dependencies, resolved against the Jenkins update
# center for the configured Jenkins core version. Every file is checked against
# the SHA-256 published in the update center. Any failure fails the build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
VERSIONS_FILE="${PROJECT_DIR}/versions.yml"
PLUGINS_DIR="${PROJECT_DIR}/plugins"
PLUGINS_CONFIG="${PROJECT_DIR}/plugins.txt"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required to resolve plugin dependencies"; exit 1; }

# Regenerate plugins.txt from versions.yml if it is missing or stale
if [ ! -f "${PLUGINS_CONFIG}" ] || [ "${VERSIONS_FILE}" -nt "${PLUGINS_CONFIG}" ]; then
    echo "Generating plugins.txt from versions.yml..."
    "${SCRIPT_DIR}/parse-versions.sh" plugins
fi

JENKINS_VERSION=$("${SCRIPT_DIR}/parse-versions.sh" jenkins | sed -n 's/^JENKINS_VERSION=//p')
[ -n "$JENKINS_VERSION" ] || { echo "ERROR: could not determine Jenkins version"; exit 1; }

UC_URL="https://updates.jenkins.io/dynamic-stable-${JENKINS_VERSION}/update-center.actual.json"
UC_FILE="${PROJECT_DIR}/tmp/update-center.json"
mkdir -p "${PROJECT_DIR}/tmp" "${PLUGINS_DIR}"
rm -f "${PLUGINS_DIR}"/*.hpi

echo "Fetching update center metadata for Jenkins ${JENKINS_VERSION}..."
curl -L -f --retry 3 -s -o "$UC_FILE" "$UC_URL" || { echo "ERROR: could not fetch $UC_URL"; exit 1; }
jq -e '.plugins' "$UC_FILE" >/dev/null || { echo "ERROR: unexpected update center format"; exit 1; }

# Top-level plugins: names from plugins.txt (the version column is informational)
mapfile -t REQUESTED < <(grep -v '^[[:space:]]*#' "$PLUGINS_CONFIG" | grep -v '^[[:space:]]*$' | cut -d: -f1)

# Resolve transitive required dependencies (breadth-first)
declare -A SEEN=()
QUEUE=("${REQUESTED[@]}")
while [ ${#QUEUE[@]} -gt 0 ]; do
    name="${QUEUE[0]}"; QUEUE=("${QUEUE[@]:1}")
    [ -n "${SEEN[$name]:-}" ] && continue
    if ! jq -e --arg n "$name" '.plugins[$n]' "$UC_FILE" >/dev/null; then
        echo "ERROR: plugin '$name' not found in the update center for Jenkins ${JENKINS_VERSION}"
        exit 1
    fi
    SEEN[$name]=1
    while IFS= read -r dep; do
        [ -n "$dep" ] && QUEUE+=("$dep")
    done < <(jq -r --arg n "$name" '.plugins[$n].dependencies[] | select(.optional == false) | .name' "$UC_FILE")
done

echo "Resolved ${#SEEN[@]} plugins (${#REQUESTED[@]} requested + dependencies)"

FAILED=0
for name in $(printf '%s\n' "${!SEEN[@]}" | sort); do
    version=$(jq -r --arg n "$name" '.plugins[$n].version' "$UC_FILE")
    url=$(jq -r --arg n "$name" '.plugins[$n].url' "$UC_FILE")
    want=$(jq -r --arg n "$name" '.plugins[$n].sha256' "$UC_FILE" | base64 -d | od -An -tx1 | tr -d ' \n')
    out="${PLUGINS_DIR}/${name}.hpi"

    if ! curl -L -f --retry 3 -s -o "$out" "$url"; then
        echo "  ERROR: failed to download ${name}:${version}"; FAILED=$((FAILED + 1)); continue
    fi
    got=$(sha256sum "$out" | cut -d' ' -f1)
    if [ "$got" != "$want" ]; then
        echo "  ERROR: checksum mismatch for ${name}:${version}"; rm -f "$out"; FAILED=$((FAILED + 1)); continue
    fi
    echo "  ${name}:${version}"
done

if [ "$FAILED" -gt 0 ]; then
    echo "ERROR: ${FAILED} plugin(s) failed to download or verify"
    exit 1
fi

echo "Total plugins in directory: $(ls -1 "${PLUGINS_DIR}"/*.hpi | wc -l)"
