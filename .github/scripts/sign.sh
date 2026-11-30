#!/usr/bin/env bash
# Sign a built claude-kvm-daemon with the Developer ID Application identity, the one way everywhere: in the
# package workflow, in the build workflow, and on a developer's machine.
# The identity is the first Developer ID Application found in the keychain given, or in the default search list.
# The signature carries the hardened runtime, a secure timestamp and the identifier com.claude-kvm.daemon, with
# no entitlements. That identifier and the team are what macOS knows the daemon by: the Local Network permission
# and the passwords it stored in the keychain stay with it from one build to the next. An unsigned or ad-hoc
# build is a different program every time it is rebuilt.
# This signs; it does not notarize.
# Usage: .github/scripts/sign.sh <path to claude-kvm-daemon> [keychain]
set -euo pipefail

BINARY="${1:?Usage: .github/scripts/sign.sh <path to claude-kvm-daemon> [keychain]}"
KEYCHAIN="${2:-}"
[ -f "$BINARY" ] || { echo "ERROR: $BINARY is missing" >&2; exit 1; }

if [ -n "$KEYCHAIN" ]; then
    IDENTITIES="$(security find-identity -v -p codesigning "$KEYCHAIN")"
else
    IDENTITIES="$(security find-identity -v -p codesigning)"
fi
IDENTITY="$(grep -o '"Developer ID Application: [^"]*"' <<< "$IDENTITIES" | head -1 | tr -d '"' || true)"
if [ -z "$IDENTITY" ]; then
    echo "ERROR: no Developer ID Application identity in ${KEYCHAIN:-the keychain search list}" >&2
    exit 1
fi

ARGS=(--force --sign "$IDENTITY" --identifier com.claude-kvm.daemon --options runtime --timestamp)
if [ -n "$KEYCHAIN" ]; then ARGS+=(--keychain "$KEYCHAIN"); fi
codesign "${ARGS[@]}" "$BINARY"

codesign --verify --strict --verbose=2 "$BINARY"
codesign -dvv "$BINARY" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Authority=Developer ID Application|Timestamp|Runtime Version)'
# The signed binary still runs and still knows its version
"$BINARY" --version
