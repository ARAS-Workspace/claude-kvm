#!/usr/bin/env bash
# Trigger an end-to-end workflow against the rented Mac: chaos (the link to the target broken on purpose) or
# agent (a real agent driving the target). Each has its workflow, .github/workflows/e2e-<kind>.yml.
# The version is read from project.yml (MARKETING_VERSION). Tags HEAD as e2e-<kind>-v<version> and pushes the tag
# to origin, once HEAD is the tip of daemon-tool on GitHub and build-daemon passed on it. The tag names a run,
# not a release: when it exists it is deleted and made again, and the workflow runs again.
# Usage: .github/scripts/e2e.sh chaos|agent
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=release-checks.sh
source "${SCRIPT_DIR}/release-checks.sh"

KIND="${1:-}"
if [[ ! "$KIND" =~ ^[a-z]+$ ]]; then
    echo "Usage: .github/scripts/e2e.sh chaos|agent" >&2
    exit 2
fi
WORKFLOW="e2e-${KIND}.yml"
if [[ ! -f "${REPO_ROOT}/.github/workflows/${WORKFLOW}" ]]; then
    echo "ERROR: there is no .github/workflows/${WORKFLOW}" >&2
    exit 2
fi

VERSION="$(read_version "${REPO_ROOT}/project.yml")"
TAG="e2e-${KIND}-v${VERSION}"
HEAD="$(git -C "${REPO_ROOT}" rev-parse HEAD)"

echo "Version : ${VERSION}"
echo "Tag     : ${TAG}"
echo "Commit  : ${HEAD:0:7} $(git -C "${REPO_ROOT}" log -1 --format=%s HEAD)"

require_head_is_branch "$HEAD"
require_green build-daemon.yml "$HEAD"
echo ""

exists=0
remote_tag_exists "$TAG" || exists=$?
if [[ "$exists" -eq 2 ]]; then
    echo "ERROR: could not read the tags of ${REPO}" >&2
    exit 1
fi
if [[ "$exists" -eq 0 ]] || git -C "${REPO_ROOT}" rev-parse -q --verify "refs/tags/${TAG}" > /dev/null; then
    echo "Tag ${TAG} already exists."
    printf "Delete and recreate it on %s? [y/N]: " "${HEAD:0:7}"
    read -r confirm
    if [[ "$confirm" != "y" ]]; then
        echo "Aborted."
        exit 1
    fi
    git -C "${REPO_ROOT}" tag -d "${TAG}" 2> /dev/null || true
    if [[ "$exists" -eq 0 ]]; then
        git -C "${REPO_ROOT}" push origin ":refs/tags/${TAG}"
    fi
fi

git -C "${REPO_ROOT}" tag "${TAG}" "${HEAD}"
git -C "${REPO_ROOT}" push origin "refs/tags/${TAG}"

echo ""
echo "End-to-end run triggered: ${TAG}"
echo "Watch: gh run list --repo ${REPO} --workflow ${WORKFLOW}"
