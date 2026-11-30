#!/usr/bin/env bash
# Prepare a rented Mac as the target of the end-to-end runs: the machine the daemon reaches over VNC, and the
# workflows reach over SSH to disturb it and to read what arrived.
# Run on that Mac, as the user whose desktop is shared, from a terminal: sudo and macOS ask for the password
# themselves, this script never reads one. It may be run again; a step already in place is left as it is.
#
#   Tools/setup-mac-toolchain.sh            prepare the machine, then report
#   Tools/setup-mac-toolchain.sh --check    report only; changes nothing and asks for no password
#
# What it sets:
#   power     the machine, its display and its disk never sleep; it restarts by itself after a power failure
#   lock      no screen saver and no lock on the session: a locked desktop needs a password nobody types in a run
#   updates   macOS does not download or install an update in the middle of a run
#   ssh       password logins are refused once a key is authorised; the workflows hold only a key
#   tools     ffmpeg, which records the screen of a run
#   files     ~/claude-kvm-e2e, where a run leaves and reads what it checks
#
# What it leaves to a person, and names at the end: the permissions macOS grants only on its own screen.
set -euo pipefail

CHECK=0
for arg in "$@"; do
    case "$arg" in
        --check) CHECK=1 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "ERROR: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

E2E_DIR="${HOME}/claude-kvm-e2e"
SSHD_DROPIN="/etc/ssh/sshd_config.d/000-claude-kvm.conf"
FFMPEG="/opt/homebrew/bin/ffmpeg"
BREW="/opt/homebrew/bin/brew"

say()  { printf '\n== %s\n' "$*"; }
ok()   { printf '  ok      %s\n' "$*"; }
todo() { printf '  TODO    %s\n' "$*"; PENDING=$((PENDING + 1)); }
note() { printf '          %s\n' "$*"; }
PENDING=0

[ "$(uname -s)" = "Darwin" ] || { echo "ERROR: this prepares a Mac; it is running on $(uname -s)" >&2; exit 1; }
[ "$(uname -m)" = "arm64" ] || { echo "ERROR: the daemon and its target tools are for Apple Silicon" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "ERROR: run as the user whose desktop is shared, not as root" >&2; exit 1; }

# ── Readers: each says whether a step is in place, and changes nothing ─────────────────────────────────────────

pm_value() { pmset -g custom | awk -v key="$1" '$1 == key { print $2; exit }'; }

power_in_place() {
    # A machine without a disk that spins down lists no disksleep
    local disk
    disk="$(pm_value disksleep)"
    [ "$(pm_value sleep)" = "0" ] && [ "$(pm_value displaysleep)" = "0" ] && [ "${disk:-0}" = "0" ]
}

screensaver_in_place() {
    [ "$(defaults -currentHost read com.apple.screensaver idleTime 2>/dev/null || echo unset)" = "0" ]
}

# sysadminctl answers on stderr, with a timestamp before the words
lock_in_place() { sysadminctl -screenLock status 2>&1 | grep -q -i 'screenLock is off'; }

updates_in_place() {
    [ "$(defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload 2>/dev/null || echo unset)" = "0" ] \
        && [ "$(defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates 2>/dev/null || echo unset)" = "0" ]
}

# The files sshd reads this user's keys from: the first AuthorizedKeysFile it meets, the included files before
# sshd_config itself, or its own default. A provider may name a file of its own there.
authorised_key_files() {
    local named file
    named="$(cat /etc/ssh/sshd_config.d/* /etc/ssh/sshd_config 2>/dev/null \
        | awk 'tolower($1) == "authorizedkeysfile" { $1 = ""; print; exit }')"
    for file in ${named:-.ssh/authorized_keys}; do
        file="${file//%h/${HOME}}"
        file="${file//%u/$(id -un)}"
        case "$file" in
            /*) echo "$file" ;;
            *) echo "${HOME}/${file}" ;;
        esac
    done
}

has_authorised_key() {
    local file
    while IFS= read -r file; do
        if [ -s "$file" ] && grep -q -v -E '^[[:space:]]*(#|$)' "$file"; then return 0; fi
    done < <(authorised_key_files)
    return 1
}

ssh_in_place() { [ -f "$SSHD_DROPIN" ] && grep -q -E '^PasswordAuthentication no$' "$SSHD_DROPIN"; }

listens_on() { nc -z -G 2 127.0.0.1 "$1" > /dev/null 2>&1; }

# ── Steps ─────────────────────────────────────────────────────────────────────────────────────────────────────

if [ "$CHECK" -eq 0 ]; then
    say "Administrator rights"
    echo "  sudo asks for this account's password once; the script does not see it."
    sudo -v

    say "Power"
    if power_in_place; then
        ok "already never sleeps"
    else
        sudo pmset -a sleep 0 displaysleep 0 disksleep 0 powernap 0 autorestart 1
        ok "sleep, display sleep and disk sleep are off; restarts after a power failure"
    fi

    say "Screen saver and lock"
    if screensaver_in_place; then
        ok "screen saver already off"
    else
        defaults -currentHost write com.apple.screensaver idleTime -int 0
        ok "screen saver off"
    fi
    if lock_in_place; then
        ok "screen lock already off"
    else
        echo "  macOS asks for this account's password to turn the screen lock off."
        sysadminctl -screenLock off -password - || true
    fi

    say "Software updates"
    if updates_in_place; then
        ok "already not downloaded or installed automatically"
    else
        sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
        sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
        ok "no automatic download, no automatic macOS update"
    fi

    say "SSH"
    if ssh_in_place; then
        ok "password logins already refused"
    elif ! has_authorised_key; then
        note "no key in $(authorised_key_files | tr '\n' ' '): password logins are left as they are,"
        note "or nobody could get in."
        note "Authorise the key the workflows will hold, then run this again."
    else
        # The first value sshd reads for a keyword is the one it keeps; 000 sorts before what macOS ships there.
        printf '%s\n' \
            '# Written by claude-kvm Tools/setup-mac-toolchain.sh: the end-to-end runs hold a key, never a password.' \
            'PasswordAuthentication no' \
            'KbdInteractiveAuthentication no' \
            | sudo tee "$SSHD_DROPIN" > /dev/null
        sudo chmod 644 "$SSHD_DROPIN"
        if sudo sshd -t; then
            ok "password logins refused; sshd reads this at the next connection"
            note "Keep this session open and try a new login with the key before closing it."
        else
            sudo rm -f "$SSHD_DROPIN"
            echo "ERROR: sshd refused the configuration; $SSHD_DROPIN was removed again" >&2
            exit 1
        fi
    fi

    say "Tools"
    if [ -x "$FFMPEG" ]; then
        ok "ffmpeg already installed"
    elif [ -x "$BREW" ]; then
        "$BREW" install ffmpeg
        ok "ffmpeg installed"
    else
        note "Homebrew is not installed, and this script does not install it. Install it from https://brew.sh,"
        note "then run this again."
    fi

    say "Files"
    mkdir -p "$E2E_DIR"
    chmod 700 "$E2E_DIR"
    ok "$E2E_DIR"
fi

# ── Report ────────────────────────────────────────────────────────────────────────────────────────────────────

say "Machine"
printf '  %s %s (%s), %s\n' "$(sw_vers -productName)" "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)" "$(uname -m)"
printf '  user %s, console %s\n' "$(id -un)" "$(stat -f%Su /dev/console)"
system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|UI Looks like' | sed 's/^ */  display /' || true

say "State"
if power_in_place; then ok "never sleeps"; else todo "the machine, its display or its disk may sleep"; fi
if screensaver_in_place; then ok "screen saver off"; else todo "screen saver is on"; fi
if lock_in_place; then ok "screen lock off"; else todo "screen lock is on: System Settings > Lock Screen > Require password > Never"; fi
if updates_in_place; then ok "no automatic updates"; else todo "macOS may download or install an update by itself"; fi
if [ "$(stat -f%Su /dev/console)" = "$(id -un)" ]; then
    ok "this user holds the desktop"
else
    todo "this user is not logged in at the desktop: log in over Screen Sharing; a run cannot type the password"
fi
if has_authorised_key; then ok "an SSH key is authorised"; else todo "no SSH key authorised for this user in $(authorised_key_files | tr '\n' ' ')"; fi
if ssh_in_place; then ok "SSH refuses password logins"; else todo "SSH still accepts password logins"; fi
if listens_on 22; then ok "Remote Login answers on 22"; else todo "Remote Login is off: System Settings > General > Sharing"; fi
if listens_on 5900; then ok "Screen Sharing answers on 5900"; else todo "Screen Sharing is off: System Settings > General > Sharing"; fi
if [ -x "$FFMPEG" ]; then ok "ffmpeg $("$FFMPEG" -version | awk 'NR == 1 { print $3 }')"; else todo "ffmpeg is missing"; fi
if [ -d "$E2E_DIR" ]; then ok "$E2E_DIR"; else todo "$E2E_DIR is missing"; fi

say "Left to a person, on the machine's own screen"
echo "  macOS grants these only from System Settings > Privacy & Security, and this script cannot read whether"
echo "  they are granted. Each is asked for the first time it is needed; answer it over Screen Sharing."
echo "    Screen Recording   for Terminal, which runs ffmpeg in the desktop session"
echo "    Automation         for sshd-keygen-wrapper to control Terminal, Finder and System Events"
echo "    Accessibility      for sshd-keygen-wrapper, if a run sends a key press with System Events"

echo ""
if [ "$PENDING" -eq 0 ]; then
    echo "Ready: nothing left for this script to set."
else
    echo "${PENDING} item(s) marked TODO above."
    exit 1
fi
