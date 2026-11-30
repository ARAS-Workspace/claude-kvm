#!/usr/bin/env node
// Runs the mutations of mutations.mjs: each takes one fix back in a copy of the source and runs the tests that
// are said to hold it. A mutation is KILLED when those tests fail, which is what is wanted. It SURVIVED when
// they still pass: the fix is then held by nothing. It is STALE when its text is no longer in the source, and
// INVALID when the mutated source does not build. Anything but KILLED fails the run.
//
//   node Tests/Mutations/run.mjs            every mutation
//   node Tests/Mutations/run.mjs <id> ...   only those
//
// Needs Xcode, XcodeGen and Node. Works in a copy under the temporary directory; the source is not touched.
// It builds once per mutation, so it takes minutes: run it before a release, not on every push.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { mutations } from './mutations.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const only = process.argv.slice(2);
const chosen = only.length ? mutations.filter((m) => only.includes(m.id)) : mutations;
if (only.length && chosen.length !== only.length) { console.error('unknown mutation id'); process.exit(2); }

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-mutations-'));
const copy = path.join(work, 'source');
const sh = (cmd, args, cwd = copy, timeout = 900000) => spawnSync(cmd, args, { cwd, encoding: 'utf8', timeout, maxBuffer: 256 * 1024 * 1024 });
const project = ['-project', 'Claude-KVM-Daemon.xcodeproj', '-scheme', 'claude-kvm-daemon', '-destination', 'platform=macOS,arch=arm64', 'CODE_SIGNING_ALLOWED=NO'];

sh('rsync', ['-a', '--exclude', 'build', '--exclude', '.git', '--exclude', '*.xcodeproj', root + '/', copy + '/'], root);
if (sh('xcodegen', ['generate']).status !== 0) { console.error('xcodegen failed'); process.exit(2); }

const buildTests = () => sh('xcodebuild', ['build-for-testing', ...project, '-derivedDataPath', 'build/unit']);
const runTests = (names) => sh('xcodebuild', ['test-without-building', ...project, '-derivedDataPath', 'build/unit',
  ...names.map((n) => `-only-testing:ClaudeKVMCoreTests/${n}`)]);
const buildRelease = () => sh('xcodebuild', ['build', ...project, '-configuration', 'Release', '-derivedDataPath', 'build/release']);
const runSuite = (suite) => sh('node', [`Tests/EndToEnd/${suite}.mjs`, path.join(copy, 'build/release/Build/Products/Release/claude-kvm-daemon')], copy, 300000);

// Unmutated, the named tests must pass: a test that fails anyway kills nothing.
console.log(`source: ${root}\ncopy:   ${copy}\n`);
const units = [...new Set(chosen.flatMap((m) => m.unit ?? []))];
const suites = [...new Set(chosen.map((m) => m.suite).filter(Boolean))];
if (units.length) {
  if (buildTests().status !== 0) { console.error('the unmutated tests do not build'); process.exit(2); }
  if (runTests(units).status !== 0) { console.error('the unmutated unit tests fail'); process.exit(2); }
}
if (suites.length) {
  if (buildRelease().status !== 0) { console.error('the unmutated source does not build'); process.exit(2); }
  for (const suite of suites) if (runSuite(suite).status !== 0) { console.error(`unmutated ${suite} fails`); process.exit(2); }
}
console.log(`baseline: ${units.length} unit test(s) and ${suites.length} suite(s) pass unmutated\n`);

const results = [];
for (const mutation of chosen) {
  const started = Date.now();
  const originals = new Map();
  let verdict = null;
  for (const edit of mutation.edits) {
    const file = path.join(copy, edit.file);
    const text = originals.has(file) ? fs.readFileSync(file, 'utf8') : (originals.set(file, fs.readFileSync(file, 'utf8')), originals.get(file));
    const count = text.split(edit.find).length - 1;
    if (count !== 1) { verdict = `STALE (${edit.file}: text found ${count} times)`; break; }
    fs.writeFileSync(file, text.replace(edit.find, edit.replace));
  }
  if (!verdict) {
    if (mutation.unit) {
      if (buildTests().status !== 0) verdict = 'INVALID (does not build)';
      else verdict = runTests(mutation.unit).status !== 0 ? 'KILLED' : 'SURVIVED';
    } else {
      if (buildRelease().status !== 0) verdict = 'INVALID (does not build)';
      else verdict = runSuite(mutation.suite).status !== 0 ? 'KILLED' : 'SURVIVED';
    }
  }
  for (const [file, text] of originals) fs.writeFileSync(file, text);
  results.push({ id: mutation.id, verdict });
  console.log(`${verdict.padEnd(10)} ${mutation.id}  (${Math.round((Date.now() - started) / 1000)} s)\n           ${mutation.guards}\n           by ${mutation.unit ? mutation.unit.join(', ') : mutation.suite}`);
}

fs.rmSync(work, { recursive: true, force: true });
const killed = results.filter((r) => r.verdict === 'KILLED').length;
console.log(`\n${killed}/${results.length} mutations killed`);
process.exit(killed === results.length ? 0 : 1);
