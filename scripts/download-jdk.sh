#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
VERSIONS_FILE="${PROJECT_DIR}/versions.yml"

# Read a key from a top-level section of versions.yml (works with or without yq).
yaml_get() {
    local section="$1" key="$2"
    if command -v yq >/dev/null 2>&1; then
        yq eval ".${section}.${key}" "$VERSIONS_FILE"
    else
        awk -v sec="$section" -v key="$key" '
            /^[^ #]/ { in_sec = ($0 == sec ":") ; next }
            in_sec && $1 == key ":" {
                v = $0; sub(/^[^:]*:[ \t]*/, "", v); gsub(/^"|"$/, "", v); print v; exit
            }' "$VERSIONS_FILE"
    fi
}

JDK_VERSION=$(yaml_get jdk version)
JDK_BUILD=$(yaml_get jdk build)
JDK_SHA256=$(yaml_get jdk sha256)
JDK_URL_TEMPLATE=$(yaml_get jdk url_template)

if [ -z "$JDK_VERSION" ] || [ -z "$JDK_BUILD" ] || [ -z "$JDK_URL_TEMPLATE" ]; then
    echo "ERROR: Could not read jdk settings from versions.yml"
    exit 1
fi

JDK_URL="${JDK_URL_TEMPLATE//\{version\}/$JDK_VERSION}"
JDK_URL="${JDK_URL//\{build\}/$JDK_BUILD}"
JDK_TAR="${PROJECT_DIR}/tmp/openjdk-${JDK_VERSION}.tar.gz"

mkdir -p "${PROJECT_DIR}/tmp" "${PROJECT_DIR}/lib"

echo "Downloading OpenJDK ${JDK_VERSION}+${JDK_BUILD}..."
echo "URL: ${JDK_URL}"

if ! curl -L -f --retry 3 -o "$JDK_TAR" "$JDK_URL"; then
    echo "ERROR: Failed to download OpenJDK ${JDK_VERSION}"
    exit 1
fi

if [ -n "$JDK_SHA256" ] && [ "$JDK_SHA256" != "null" ]; then
    echo "Verifying SHA-256 checksum..."
    ACTUAL=$(sha256sum "$JDK_TAR" | cut -d' ' -f1)
    if [ "$ACTUAL" != "$JDK_SHA256" ]; then
        echo "ERROR: JDK checksum mismatch (expected $JDK_SHA256, got $ACTUAL)"
        exit 1
    fi
fi

echo "Extracting OpenJDK to lib/jdk..."
rm -rf "${PROJECT_DIR}/lib/jdk"
mkdir -p "${PROJECT_DIR}/lib/jdk"
tar -xzf "$JDK_TAR" -C "${PROJECT_DIR}/lib/jdk" --strip-components=1
rm -f "$JDK_TAR"

"${PROJECT_DIR}/lib/jdk/bin/java" -version
echo "OpenJDK ${JDK_VERSION} installed successfully"
