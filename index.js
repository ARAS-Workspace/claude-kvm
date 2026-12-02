#!/usr/bin/env node
// claude-kvm: starts the MCP server of the claude-kvm daemon.
//
// The server itself is `claude-kvm-daemon mcp`, a native program. This file
// only finds it and hands it this process's stdin and stdout; it holds no
// connection, reads no credentials and carries no tools of its own.

import { spawn, spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const NAME = "claude-kvm-daemon";
const INSTALL = "brew install ARAS-Workspace/tap/claude-kvm-daemon";

function fail(message) {
  process.stderr.write(`claude-kvm: ${message}\n`);
  process.exit(1);
}

/** The daemon to run: the one named, the one the service runs, Homebrew's, or the one on PATH. */
function findDaemon() {
  const named = process.env.CLAUDE_KVM_DAEMON_PATH;
  if (named) {
    if (!existsSync(named))
      fail(`CLAUDE_KVM_DAEMON_PATH names ${named}, which does not exist.`);
    return named;
  }
  const places = [
    join(homedir(), "Library/Application Support/claude-kvm/bin", NAME),
    join("/opt/homebrew/bin", NAME),
  ];
  return places.find((place) => existsSync(place)) ?? NAME;
}

if (process.platform !== "darwin" || process.arch !== "arm64") {
  fail("the daemon runs on macOS with Apple Silicon only.");
}

const daemon = findDaemon();
const probe = spawnSync(daemon, ["--version"], { encoding: "utf8" });
if (probe.error) {
  fail(`${NAME} is not installed. Install it with:\n  ${INSTALL}`);
}
const major = Number.parseInt(probe.stdout, 10);
if (!(major >= 2)) {
  fail(
    `${daemon} is version ${probe.stdout.trim() || "unknown"}; version 2 or later is needed. Update it with:\n  ${INSTALL}`,
  );
}

const child = spawn(daemon, ["mcp"], { stdio: "inherit" });
child.on("error", (error) =>
  fail(`${daemon} could not be started: ${error.message}`),
);
child.on("exit", (code, signal) => process.exit(signal ? 1 : (code ?? 0)));
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.on(signal, () => child.kill(signal));
}
