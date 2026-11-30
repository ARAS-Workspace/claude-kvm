#!/usr/bin/env bash
# Trigger the daemon-staging workflow: a signed and notarized package as workflow artifacts, no GitHub Release.
# The version is read from project.yml (MARKETING_VERSION). Tags HEAD as daemon-staging-v<version> and pushes the
# tag to origin, once HEAD is the tip of daemon-tool on GitHub and build-daemon passed on it. A staging tag may be
# moved: it names a trial, not a release.
# Usage: .github/scripts/staging.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=release-checks.sh
source "${SCRIPT_DIR}/release-checks.sh"

VERSION="$(read_version "${REPO_ROOT}/project.yml")"
TAG="daemon-staging-v${VERSION}"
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
echo "Staging triggered: ${TAG}"
echo "Watch: gh run list --repo ${REPO} --workflow daemon-staging.yml"
