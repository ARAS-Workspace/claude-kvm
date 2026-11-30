#!/usr/bin/env bash
# Records the screen of the Mac while a run drives it, with the ffmpeg Tools/setup-mac-toolchain.sh installed.
#   Tests/Agent/record.sh start <ssh config>           begin; says whether the recording is running
#   Tests/Agent/record.sh stop <ssh config> <file>     end, and fetch the recording to <file>
# The Mac is the host named `mac` in the ssh config. ffmpeg runs in Terminal, opened hidden, because macOS
# lets a program record the screen only inside the desktop session and only once a person has allowed it:
# System Settings > Privacy & Security > Screen Recording > Terminal. Without that there is no recording, which
# `start` says and does not treat as a failure: the run goes on without its film.
set -uo pipefail

ACTION="${1:-}"
CONFIG="${2:-}"
if [[ -z "$CONFIG" || ! -f "$CONFIG" ]]; then
    echo "Usage: Tests/Agent/record.sh start|stop <ssh config> [file]" >&2
    exit 2
fi
mac() { ssh -F "$CONFIG" mac "$@"; }

case "$ACTION" in
    start)
        # A .command file opens in Terminal and runs; -g and -j keep Terminal behind and hidden.
        mac 'mkdir -p ~/claude-kvm-e2e && cd ~/claude-kvm-e2e && pkill -INT -f avfoundation; rm -f recording.mp4 recording.log && cat > record.command && chmod +x record.command && open -g -j -a Terminal record.command' <<'COMMAND'
#!/bin/sh
exec /opt/homebrew/bin/ffmpeg -nostdin -y -f avfoundation -capture_cursor 1 -framerate 10 \
    -i "Capture screen 0:none" -c:v libx264 -preset ultrafast -pix_fmt yuv420p \
    "$HOME/claude-kvm-e2e/recording.mp4" > "$HOME/claude-kvm-e2e/recording.log" 2>&1
COMMAND
        for _ in 1 2 3 4 5 6 7 8; do
            sleep 1
            if mac 'test -s ~/claude-kvm-e2e/recording.mp4 && pgrep -f avfoundation > /dev/null'; then
                echo "recording"
                exit 0
            fi
        done
        echo "::warning::the Mac's screen is not being recorded; the last lines of ffmpeg's log follow"
        mac 'tail -5 ~/claude-kvm-e2e/recording.log 2> /dev/null; killall Terminal > /dev/null 2>&1; true'
        exit 0
        ;;
    stop)
        FILE="${3:-}"
        [[ -n "$FILE" ]] || { echo "Usage: Tests/Agent/record.sh stop <ssh config> <file>" >&2; exit 2; }
        # ffmpeg closes the file properly on an interrupt; wait for it to be gone before reading the file.
        mac 'pkill -INT -f avfoundation; for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f avfoundation > /dev/null || break; sleep 1; done; killall Terminal > /dev/null 2>&1; true'
        if mac 'test -s ~/claude-kvm-e2e/recording.mp4'; then
            mac 'cat ~/claude-kvm-e2e/recording.mp4' > "$FILE"
            mac 'rm -f ~/claude-kvm-e2e/recording.mp4 ~/claude-kvm-e2e/record.command'
            echo "recording fetched: $(wc -c < "$FILE" | tr -d ' ') bytes"
        else
            echo "no recording on the Mac"
        fi
        exit 0
        ;;
    *)
        echo "Usage: Tests/Agent/record.sh start|stop <ssh config> [file]" >&2
        exit 2
        ;;
esac
