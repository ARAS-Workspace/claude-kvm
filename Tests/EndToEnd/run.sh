#!/usr/bin/env bash
# Runs the end-to-end suites against a built daemon.
#   Tests/EndToEnd/run.sh <path to claude-kvm-daemon>
# Each suite starts the daemon itself, on sockets and profiles of its own under
# the temporary directory, and talks to a VNC server it fakes on 127.0.0.1. No
# suite reaches another machine, the user's profiles or the installed service.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAEMON="${1:-}"
if [[ -z "$DAEMON" || ! -x "$DAEMON" ]]; then
    echo "Usage: Tests/EndToEnd/run.sh <path to claude-kvm-daemon>" >&2
    exit 2
fi
DAEMON="$(cd "$(dirname "$DAEMON")" && pwd)/$(basename "$DAEMON")"

SUITES=(serve-check profile-check mcp-check idle-exit-check serve-requests-check serve-vnc-check outage-check)
failed=0
for suite in "${SUITES[@]}"; do
    echo "== ${suite}"
    if ! node "${HERE}/${suite}.mjs" "$DAEMON"; then
        failed=$((failed + 1))
        echo "-- ${suite} FAILED"
    fi
done

echo ""
if [[ "$failed" -ne 0 ]]; then
    echo "${failed} of ${#SUITES[@]} suites failed"
    exit 1
fi
echo "all ${#SUITES[@]} suites passed"
