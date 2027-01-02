#!/usr/bin/env bash
# Prints the part of CHANGELOG.md about one version. Fails if there is none.
set -euo pipefail

notes="$(awk -v heading="## ${1:?Expected a version}" '
    /^## / { found = $0 == heading; next }
    found { print }
' "$(dirname -- "${BASH_SOURCE[0]}")/../CHANGELOG.md")"
if [[ -z "${notes//[[:space:]]/}" ]]; then
    echo "CHANGELOG.md has no section \"## $1\"." >&2
    exit 1
fi
printf '%s\n' "$notes" | sed '/./,$!d'
