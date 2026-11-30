# Checks shared by staging.sh and release.sh, sourced by both.
# Every GitHub question goes through gh over HTTPS; only the tag push uses git, to origin.

REPO="ARAS-Workspace/claude-kvm"
BRANCH="daemon-tool"

# MARKETING_VERSION from project.yml, the one place the version is written.
read_version() {
    local version
    version="$(grep -m1 -E '^ +MARKETING_VERSION:' "$1" | sed -E 's/^ +MARKETING_VERSION: *"?([^"]*)"? *$/\1/')"
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "ERROR: MARKETING_VERSION in $1 is '${version}', expected MAJOR.MINOR.PATCH" >&2
        return 1
    fi
    echo "$version"
}

# The commit tagged must be the tip of daemon-tool on GitHub.
require_head_is_branch() {
    local tip
    tip="$(gh api "repos/${REPO}/commits/${BRANCH}" --jq .sha)" || return 1
    if [[ "$tip" != "$1" ]]; then
        echo "ERROR: HEAD ${1:0:7} is not the tip of ${REPO} ${BRANCH} (${tip:0:7}); push it first" >&2
        return 1
    fi
}

# "<status> <conclusion>" of the newest run of a workflow on a commit, empty when it never ran there.
run_state() {
    gh run list --repo "$REPO" --workflow "$1" --commit "$2" --limit 1 \
        --json status,conclusion --jq '.[] | "\(.status) \(.conclusion)"'
}

require_green() {
    local state
    state="$(run_state "$1" "$2")" || return 1
    if [[ "$state" != "completed success" ]]; then
        echo "ERROR: $1 on ${2:0:7} is '${state:-not run}', expected a completed, successful run" >&2
        echo "       gh run list --repo ${REPO} --workflow $1 --commit $2" >&2
        return 1
    fi
}

remote_tag_exists() {
    local refs
    refs="$(gh api "repos/${REPO}/git/matching-refs/tags/$1" --jq '.[].ref')" || return 2
    grep -qx "refs/tags/$1" <<< "$refs"
}
