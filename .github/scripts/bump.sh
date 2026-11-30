#!/usr/bin/env bash
# Bump the daemon's version, following phantom-wg.
# The version is plain SemVer, MARKETING_VERSION in project.yml, the one
# place it is written: the build puts it in the binary, and --version reads
# it from there. Rewrites project.yml and commits it as `Bump v<new>`,
# leaving only the push to the operator.
# Usage:
#   .github/scripts/bump.sh          2.0.0 → 2.0.1
#   .github/scripts/bump.sh minor    2.0.1 → 2.1.0
#   .github/scripts/bump.sh major    2.1.0 → 3.0.0
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PROJECT_YML="${REPO_ROOT}/project.yml"
PART="${1:-patch}"

# The commit below stages one explicit path, but a dirty tree still means
# the operator has work in flight that a version commit would sit on top of
# unreviewed.
if ! git -C "${REPO_ROOT}" diff --quiet || ! git -C "${REPO_ROOT}" diff --cached --quiet; then
    echo "ERROR: working tree has uncommitted changes — commit or stash them first" >&2
    git -C "${REPO_ROOT}" status --short >&2
    exit 1
fi

CURRENT="$(grep -m1 -E '^ +MARKETING_VERSION:' "$PROJECT_YML" | sed -E 's/^ +MARKETING_VERSION: *"?([^"]*)"? *$/\1/')"
if [[ ! "$CURRENT" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: MARKETING_VERSION in project.yml is '${CURRENT}', expected MAJOR.MINOR.PATCH" >&2
    exit 1
fi

IFS='.' read -r MAJOR MINOR PATCH <<< "$CURRENT"
case "$PART" in
    major) MAJOR=$((MAJOR + 1)); MINOR=0; PATCH=0 ;;
    minor) MINOR=$((MINOR + 1)); PATCH=0 ;;
    patch) PATCH=$((PATCH + 1)) ;;
    *) echo "Usage: .github/scripts/bump.sh [major|minor|patch]" >&2; exit 1 ;;
esac
NEW="${MAJOR}.${MINOR}.${PATCH}"

ENTRIES=$(grep -c -E '^ +MARKETING_VERSION:' "$PROJECT_YML")
sed -i '' -E "s/^( +MARKETING_VERSION: )\"${CURRENT//./\\.}\"/\1\"${NEW}\"/" "$PROJECT_YML"

# A partial rewrite would ship a binary that lies about its own version.
if [[ "$(grep -c -E "^ +MARKETING_VERSION: \"${NEW//./\\.}\"" "$PROJECT_YML")" -ne "$ENTRIES" ]]; then
    echo "ERROR: project.yml was only partly rewritten — check MARKETING_VERSION" >&2
    exit 1
fi

git -C "${REPO_ROOT}" commit --quiet --only -m "Bump v${NEW}" -- "${PROJECT_YML}"

echo "${CURRENT} → ${NEW}"
echo "Add the v${NEW} entry to CHANGELOG, push daemon-tool, and wait for build-daemon;"
echo "staging.sh and release.sh then check that it passed on the commit they tag."
