# Daemon Tests

> [!IMPORTANT]
> **Archive.** This branch is the former `fix/typetext-uppercase`, cut from the daemon of the first generation of Claude KVM (`claude-kvm-daemon` 1.0.x, archived on [`archive/v2.0.12`](https://github.com/ARAS-Workspace/claude-kvm/tree/archive/v2.0.12)). Its two fixes are on `daemon-tool` as [`82e196c`](https://github.com/ARAS-Workspace/claude-kvm/commit/82e196c) (uppercase letters in `key_type`) and [`3c8b6fd`](https://github.com/ARAS-Workspace/claude-kvm/commit/3c8b6fd) (paced framebuffer update requests). What is only here is this test suite and its workflow. The branch takes no further changes and its workflows, moved to [`.github/archive/fix-typetext-uppercase/workflows`](../.github/archive/fix-typetext-uppercase/workflows), no longer run.

Two tiers, both exercising the daemon built from this branch's source.

## `test/fast` — deterministic input verification

No LLM, no OCR. An xterm on the VNC target runs `cat > /tmp/typed.txt`,
capturing every keystroke the daemon delivers. `driver.py` speaks the
daemon's PC/NDJSON protocol directly, types each line of `corpus.txt`
followed by Return, and the result is compared byte-for-byte.

Local run (Docker + x11vnc container):

```bash
xcodebuild -project Claude-KVM-Daemon.xcodeproj -scheme claude-kvm-daemon \
  -configuration Release -derivedDataPath .build/DerivedData build
test/fast/run.sh
```

Covers uppercase (issue #9), lowercase, mixed case, shifted symbols,
digits and spaces. Extend by adding lines to `corpus.txt`.

## `test/slow` — agentic E2E (Executor + Observer)

The main branch's integration test adapted to this branch: Claude
(Executor) drives the desktop over MCP, Qwen-VL (Observer) verifies the
screen. The MCP layer comes from the published `claude-kvm` npm package;
the daemon under test is injected via `CLAUDE_KVM_DAEMON_PATH`.

```bash
cd test/slow
npm ci
cp .env.example .env   # fill in API keys
node integration.js
```

## CI

`.github/archive/fix-typetext-uppercase/workflows/integration-test.yml` built the daemon from source,
provisioned a DigitalOcean droplet (Xvfb + XFCE + x11vnc), tunnelled VNC over
SSH, ran the fast test, then optionally the slow test, and uploaded a full
screen recording as an artifact.
