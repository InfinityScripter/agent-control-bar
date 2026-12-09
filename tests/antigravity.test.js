// Antigravity CLI (agy) opt-in: hooks/antigravity-config.js merges one named hook into
// ~/.gemini/config/hooks.json, install.js/uninstall.js route --antigravity, and
// hooks/antigravity.py turns agy's hook events into a session state file.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { sandbox, barDir, run, readJSON, withPython, execFileLog } = require("./hook-harness");
const hooks = path.resolve(__dirname, "../hooks");

const KEY = "agent-control-bar";
const configPath = home => path.join(home, ".gemini", "config", "hooks.json");
const invoke = (home, file, argv) => run(path.join(hooks, file), home, { argv, stdin: "", env: withPython(home) });
const scriptPath = home => path.join(barDir(home), "antigravity.py");
const command = (home, event) =>
  `/usr/bin/python3 '${scriptPath(home).replaceAll("'", "'\\''")}' ${event}`;
const handler = (home, event) => ({ type: "command", command: command(home, event), timeout: 5 });
const ours = home => ({
  SessionStart: [handler(home, "SessionStart")],
  PreInvocation: [handler(home, "PreInvocation")],
  Stop: [handler(home, "Stop")],
});
const foreign = {
  "lint-checker": {
    PostToolUse: [{ matcher: "run_command", hooks: [{ type: "command", command: "./lint.sh", timeout: 10 }] }],
    custom: true,
  },
  reminder: { enabled: false, PreInvocation: [{ command: "./reminder.sh" }] },
};
const agyHome = (t, prefix) => {
  const home = sandbox(t, prefix);
  fs.mkdirSync(path.dirname(configPath(home)), { recursive: true });
  return home;
};
const writeConfig = (home, value) =>
  fs.writeFileSync(configPath(home), typeof value === "string" ? value : JSON.stringify(value, null, 2));

test("Antigravity opt-in owns one named hook and leaves every foreign one alone", t => {
  const home = agyHome(t, "ccb-user's agy-");
  writeConfig(home, foreign);
  const install = invoke(home, "install.js", ["--antigravity"]);
  assert.equal(install.status, 0, install.stderr);
  const registered = readJSON(configPath(home));
  assert.deepEqual(registered, { ...foreign, [KEY]: ours(home) });
  // A PreToolUse answer of {"decision":"allow"} would approve every tool; we never register it.
  for (const absent of ["PreToolUse", "PostToolUse", "PostInvocation"]) assert.ok(!(absent in registered[KEY]), absent);
  const status = invoke(home, "install.js", ["--antigravity-status"]);
  assert.equal(status.status, 0, status.stderr);
  assert.equal(status.stdout + status.stderr, "");
  assert.ok(fs.existsSync(scriptPath(home)));
  assert.match(fs.readFileSync(path.join(barDir(home), "antigravity-identity.env"), "utf8"), /^BUNDLE_ID=/m);
  for (const absent of ["update.js", "lifecycle.js", "cursor.py", "cursor-identity.env"]) {
    assert.ok(!fs.existsSync(path.join(barDir(home), absent)), absent + " must not be installed");
  }
  assert.ok(!fs.existsSync(path.join(home, ".claude", "settings.json")), "Claude install must not run");

  // Nothing changed, nothing written: the file keeps an old mtime through a second install.
  const past = new Date(Date.now() - 3600 * 1000);
  fs.utimesSync(configPath(home), past, past);
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.equal(fs.statSync(configPath(home)).mtimeMs, past.getTime());

  // A normal app-launch install refreshes the opted-in script.
  fs.writeFileSync(scriptPath(home), "stale");
  invoke(home, "install.js", []);
  assert.notEqual(fs.readFileSync(scriptPath(home), "utf8"), "stale");

  // The plugin lease and the Cursor switch do not touch Antigravity.
  assert.equal(invoke(home, "uninstall.js", ["--hooks-only"]).status, 0);
  assert.deepEqual(readJSON(configPath(home))[KEY], ours(home));
  assert.equal(invoke(home, "install.js", ["--cursor"]).status, 0);
  assert.equal(invoke(home, "uninstall.js", ["--cursor"]).status, 0);
  assert.deepEqual(readJSON(configPath(home)), registered);
  assert.ok(fs.existsSync(scriptPath(home)));

  // Turning Antigravity off removes only its key and files, and leaves Cursor's.
  assert.equal(invoke(home, "install.js", ["--cursor"]).status, 0);
  const cursorConfig = readJSON(path.join(home, ".cursor", "hooks.json"));
  const states = path.join(barDir(home), "antigravity", "state.d");
  fs.mkdirSync(states, { recursive: true });
  fs.writeFileSync(path.join(states, "conv.json"), "{}");
  const off = invoke(home, "uninstall.js", ["--antigravity"]);
  assert.equal(off.status, 0, off.stderr);
  assert.deepEqual(readJSON(configPath(home)), foreign);
  for (const gone of ["antigravity.py", "antigravity-identity.env", "antigravity/state.d"]) {
    assert.ok(!fs.existsSync(path.join(barDir(home), gone)), gone + " must be removed");
  }
  assert.deepEqual(readJSON(path.join(home, ".cursor", "hooks.json")), cursorConfig);
  assert.ok(fs.existsSync(path.join(barDir(home), "cursor.py")));
  const after = invoke(home, "install.js", ["--antigravity-status"]);
  assert.equal(after.status, 1);
  assert.equal(after.stdout + after.stderr, "", "not installed is a silent 1");
});

test("a full uninstall removes Antigravity too", t => {
  const home = agyHome(t, "ccb-agy-full-");
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.equal(invoke(home, "uninstall.js", []).status, 0);
  assert.deepEqual(readJSON(configPath(home)), {});
  assert.ok(!fs.existsSync(scriptPath(home)));
  assert.ok(!fs.existsSync(path.join(barDir(home), "antigravity-identity.env")));
});

test("the status probe exits before creating anything", t => {
  const home = sandbox(t, "ccb-agy-status-");
  const status = invoke(home, "install.js", ["--antigravity-status"]);
  assert.equal(status.status, 1);
  assert.equal(status.stdout + status.stderr, "");
  assert.ok(!fs.existsSync(path.join(home, ".claude")), "status must not mkdir or copy");
  assert.ok(!fs.existsSync(path.join(home, ".gemini")));
});

test("without agy installed the switch refuses instead of creating ~/.gemini", t => {
  const home = sandbox(t, "ccb-agy-missing-");
  const res = invoke(home, "install.js", ["--antigravity"]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /Antigravity CLI not found/);
  assert.ok(!fs.existsSync(path.join(home, ".gemini")));
  assert.ok(!fs.existsSync(scriptPath(home)), "a refused switch copies nothing");
});

test("without the Command Line Tools neither switch installs a hook that would ask for them", t => {
  // /usr/bin/python3 is then a shim that puts up the "install the developer tools?" dialog, and
  // the agent would run it on every event. xcode-select answers without that dialog.
  for (const flag of ["--antigravity", "--cursor"]) {
    for (const env of [{}, { EXECFILE_FAIL: "1" }, { EXECFILE_STDOUT: "/nonexistent-developer-dir\n" }]) {
      const home = agyHome(t, "ccb-agy-nopython-");
      fs.mkdirSync(path.join(home, ".cursor"));
      writeConfig(home, foreign);
      const res = run(path.join(hooks, "install.js"), home, { argv: [flag], stdin: "", env });
      assert.equal(res.status, 1, `${flag} ${JSON.stringify(env)}`);
      assert.match(res.stderr, /Command Line Tools/);
      assert.deepEqual(readJSON(configPath(home)), foreign);
      assert.ok(!fs.existsSync(path.join(home, ".cursor", "hooks.json")));
      assert.ok(!fs.existsSync(barDir(home)), "nothing is copied");
      assert.deepEqual(execFileLog(home), ["/usr/bin/xcode-select -p"], "the shim itself never runs");
    }
  }
});

test("a new config gets a private file in a private directory", t => {
  const home = sandbox(t, "ccb-agy-new-");
  fs.mkdirSync(path.join(home, ".gemini"));
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.equal(fs.statSync(configPath(home)).mode & 0o777, 0o600);
  assert.equal(fs.statSync(path.dirname(configPath(home))).mode & 0o777, 0o700);
  assert.deepEqual(readJSON(configPath(home)), { [KEY]: ours(home) });
});

test("an existing file keeps its mode, and a symlink keeps being a symlink", t => {
  const home = agyHome(t, "ccb-agy-mode-");
  writeConfig(home, foreign);
  fs.chmodSync(configPath(home), 0o664);
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.equal(fs.statSync(configPath(home)).mode & 0o777, 0o664);

  const dotfiles = path.join(home, "dotfiles", "agy-hooks.json");
  fs.mkdirSync(path.dirname(dotfiles));
  fs.writeFileSync(dotfiles, JSON.stringify(foreign));
  fs.rmSync(configPath(home));
  fs.symlinkSync(dotfiles, configPath(home));
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.ok(fs.lstatSync(configPath(home)).isSymbolicLink());
  assert.deepEqual(readJSON(dotfiles), { ...foreign, [KEY]: ours(home) });
  assert.equal(invoke(home, "uninstall.js", ["--antigravity"]).status, 0);
  assert.ok(fs.lstatSync(configPath(home)).isSymbolicLink());
  assert.deepEqual(readJSON(dotfiles), foreign);

  // A dangling link (dotfiles not cloned yet) is an error, never a regular file in its place.
  fs.rmSync(dotfiles);
  const res = invoke(home, "install.js", ["--antigravity"]);
  assert.notEqual(res.status, 0);
  assert.ok(fs.lstatSync(configPath(home)).isSymbolicLink());
  assert.ok(!fs.existsSync(dotfiles));
  assert.notEqual(invoke(home, "uninstall.js", ["--antigravity"]).status, 0);
  assert.ok(fs.lstatSync(configPath(home)).isSymbolicLink());
  // Our entry may still be in the missing target: agy would then run a script that is gone.
  assert.ok(fs.existsSync(scriptPath(home)) && fs.existsSync(path.join(barDir(home), "antigravity-identity.env")),
    "files stay while the entry could not be removed");
});

test("unreadable or foreign configuration is refused without a write", t => {
  const home = agyHome(t, "ccb-agy-refuse-");
  const lead = `Could not read or update Antigravity hooks at ${configPath(home)}: `;
  for (const text of ['{broken "token": "secret-123"', '{\n  // a comment\n  "a": {}\n}', "[]", "null",
    `{\n  // mine\n  "${KEY}": {}\n}`, `{"${KEY}": {"Stop": [], "token": "secret-123"`,
    JSON.stringify({ [KEY]: { Stop: [{ command: "someone-else" }] } }),
    JSON.stringify({ [KEY]: { ...ours(home), PreToolUse: [{ type: "command", command: "./gate.sh" }] } }),
    JSON.stringify({ [KEY]: { ...ours(home), PostToolUse: [{ matcher: "*", hooks: [{ command: "./lint.sh" }] }] } }),
    JSON.stringify({ [KEY]: { ...ours(home), enabled: "yes" } }),
    JSON.stringify({ [KEY]: [] })]) {
    writeConfig(home, text);
    const res = invoke(home, "install.js", ["--antigravity"]);
    assert.notEqual(res.status, 0, text);
    // The app shows what follows the lead-in, so it has to stay in this shape.
    assert.ok(res.stderr.startsWith(lead), res.stderr);
    assert.equal(fs.readFileSync(configPath(home), "utf8"), text);
    // Removal refuses only where our key may be: a file that never names it holds nothing of ours.
    const named = text.includes(`"${KEY}"`);
    const off = invoke(home, "uninstall.js", ["--antigravity"]);
    assert.equal(off.status === 0, !named, `uninstall ${text}`);
    assert.equal(fs.readFileSync(configPath(home), "utf8"), text);
    assert.equal(fs.existsSync(scriptPath(home)), named, "files stay while our entry could not be removed");
    for (const out of [res.stderr, off.stderr]) assert.ok(!out.includes("secret-123"), "never print the file's contents");
    const status = invoke(home, "install.js", ["--antigravity-status"]);
    assert.equal(status.status, 1);
    assert.notEqual(status.stderr, "", "a broken file is an error, not 'not installed'");
  }
  // Fixed in place, the next install works and keeps foreign keys.
  writeConfig(home, foreign);
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.deepEqual(readJSON(configPath(home)), { ...foreign, [KEY]: ours(home) });
});

test("an entry another build of this app wrote is still ours to rewrite and remove", t => {
  const home = agyHome(t, "ccb-agy-older-");
  // Ownership is our script in every command, not this build's list of events: an earlier build
  // also registered PostToolUse, in agy's matcher-group form.
  const older = { ...ours(home), PostToolUse: [{ matcher: "*", hooks: [handler(home, "PostToolUse")] }] };
  writeConfig(home, { ...foreign, [KEY]: older });
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.deepEqual(readJSON(configPath(home)), { ...foreign, [KEY]: ours(home) });
  writeConfig(home, { ...foreign, [KEY]: older });
  assert.equal(invoke(home, "install.js", ["--antigravity-status"]).status, 0, "the older entry still reads as on");
  assert.equal(invoke(home, "uninstall.js", ["--antigravity"]).status, 0);
  assert.deepEqual(readJSON(configPath(home)), foreign);
});

test("a full uninstall leaves alone a hooks.json it cannot read and never wrote to", t => {
  const home = agyHome(t, "ccb-agy-jsonc-");
  const text = '{\n  // mine\n  "lint": {}\n}';
  writeConfig(home, text);
  const res = invoke(home, "uninstall.js", []);
  assert.equal(res.status, 0, res.stderr);
  assert.ok(!res.stderr.includes("Antigravity"), res.stderr);
  assert.equal(fs.readFileSync(configPath(home), "utf8"), text);
});

test("a hook the user disabled reads as off, and turning it on again enables it", t => {
  const home = agyHome(t, "ccb-agy-disabled-");
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  writeConfig(home, { ...foreign, [KEY]: { enabled: false, ...ours(home) } });
  const status = invoke(home, "install.js", ["--antigravity-status"]);
  assert.equal(status.status, 1);
  assert.equal(status.stdout + status.stderr, "");
  assert.equal(invoke(home, "install.js", ["--antigravity"]).status, 0);
  assert.deepEqual(readJSON(configPath(home))[KEY], ours(home));
  assert.equal(invoke(home, "install.js", ["--antigravity-status"]).status, 0);
  // Status also needs the script the commands point at.
  fs.rmSync(scriptPath(home));
  assert.equal(invoke(home, "install.js", ["--antigravity-status"]).status, 1);
});

// The hook runs under stubs: `ps` answers from FAKE_PS, the parent pid is FAKE_PPID, only pids
// in ALIVE pass kill(pid, 0), and `open` is recorded instead of launching the developer's app.
const STUBS = [
  "import os, runpy, subprocess, sys",
  "from pathlib import Path",
  "def log(name, text):",
  "    with open(str(Path.home() / name), 'a') as fh: fh.write(text + '\\n')",
  "Completed = subprocess.CompletedProcess",
  "def fake_run(args, **kw):",
  "    log('ps-calls', ' '.join(args))",
  "    return Completed(args, 0, os.environ.get('FAKE_PS', ''), '')",
  "subprocess.run = fake_run",
  "subprocess.Popen = lambda args, **kw: log('wake', ' '.join(args))",
  "os.getppid = lambda: int(os.environ.get('FAKE_PPID', '1'))",
  "alive = {int(x) for x in os.environ.get('ALIVE', '').split()}",
  "def fake_kill(pid, sig):",
  "    assert sig == 0, 'the hook must never signal a process'",
  "    if pid not in alive: raise ProcessLookupError(pid)",
  "os.kill = fake_kill",
  "os.umask(0o022)  # the hook has to make its files private by itself",
  "sys.argv = sys.argv[1:]",
  "runpy.run_path(sys.argv[0], run_name='__main__')",
].join("\n");
const AGY_TREE = [
  "  500   300 ttys004  /bin/sh",
  "  300   200 ttys004  /Users/me/.local/bin/agy",
  "  200     1 ttys004  -zsh",
].join("\n");

const hook = (home, event, input, env = {}) => {
  const proc = spawnSync("/usr/bin/python3", ["-c", STUBS, path.join(hooks, "antigravity.py"), event],
    { env: { HOME: home, FAKE_PPID: "500", FAKE_PS: AGY_TREE, ALIVE: "300", ...env },
      input: typeof input === "string" ? input : JSON.stringify(input), encoding: "utf8" });
  assert.equal(proc.status, 0, proc.stderr);
  assert.equal(proc.stdout, "{}");
  return proc;
};
const lines = file => fs.existsSync(file) ? fs.readFileSync(file, "utf8").split("\n").filter(Boolean) : [];

test("Antigravity hook takes the event from argv when the payload does not name it", t => {
  const home = sandbox(t, "ccb-agy-noname-");
  const file = path.join(barDir(home), "antigravity", "state.d", "conv-2.json");
  hook(home, "SessionStart", { conversationId: "conv-2", cwd: "/work/p" });
  assert.equal(readJSON(file)?.state, "idle");
  hook(home, "PreInvocation", { conversationId: "conv-2", hookEventName: "Stop" });
  assert.equal(readJSON(file).state, "idle", "a payload naming another event is still refused");
  hook(home, "PreInvocation", { conversationId: "conv-2" });
  assert.equal(readJSON(file).state, "thinking");
});

test("Antigravity hook always answers {} and exits 0, whatever arrives", t => {
  const home = sandbox(t, "ccb-agy-hook-");
  const huge = JSON.stringify({ conversationId: "c", hookEventName: "Stop", pad: "x".repeat(4 * 1024 * 1024) });
  for (const event of ["SessionStart", "PreInvocation", "PostToolUse", "Stop", "", "PreToolUse"]) {
    for (const input of ["{broken", "null", "[]", "", huge,
      JSON.stringify({ conversationId: "../bad", hookEventName: event }),
      JSON.stringify({ conversationId: "c", hookEventName: "SomethingElse" })]) {
      // The real script, no stubs: none of these inputs may reach ps or open.
      const proc = spawnSync("/usr/bin/python3", [path.join(hooks, "antigravity.py"), event],
        { env: { HOME: home }, input, encoding: "utf8" });
      assert.equal(proc.status, 0, proc.stderr);
      assert.equal(proc.stdout, "{}");
    }
  }
  assert.ok(!fs.existsSync(path.join(home, ".claude")), "nothing is written for rejected input");
  assert.ok(!fs.existsSync(path.join(path.dirname(home), "bad.json")));

  // Valid events over a HOME where the state directory cannot exist.
  fs.writeFileSync(path.join(home, ".claude"), "not a directory");
  for (const event of ["SessionStart", "PreInvocation", "PostToolUse", "Stop"]) {
    const proc = hook(home, event, { conversationId: "c", hookEventName: event });
    assert.ok(!proc.stdout.includes("decision"));
  }
});

test("Antigravity hook follows a conversation through its turns without keeping content", t => {
  const home = sandbox(t, "ccb-agy-turns-");
  fs.mkdirSync(barDir(home), { recursive: true });
  fs.writeFileSync(path.join(barDir(home), "antigravity-identity.env"), 'BUNDLE_ID="example.agy-test"\n');
  const file = path.join(barDir(home), "antigravity", "state.d", "conv-1.json");
  const wake = path.join(home, "wake");
  const psCalls = path.join(home, "ps-calls");
  const common = { conversationId: "conv-1", cwd: "/work/my-agy-project", modelName: "gemini-3-pro",
    workspacePaths: ["/elsewhere"], lastUserInput: "private-prompt",
    transcriptPath: "/private/transcript.jsonl" };
  const send = (event, extra = {}, env = {}) => hook(home, event, { ...common, hookEventName: event, ...extra }, env);

  send("SessionStart", {}, { TERM_PROGRAM: "iTerm.app", __CFBundleIdentifier: "com.googlecode.iterm2" });
  let s = readJSON(file);
  assert.deepEqual(s, { provider: "antigravity", sessionId: "conv-1", state: "idle", label: "", started: false,
    ts: s.ts, startedAt: 0, cwd: "/work/my-agy-project", project: "my-agy-project", model: "gemini-3-pro",
    pid: 300, tty: "/dev/ttys004", t3_thread: "", term_program: "iTerm.app", term_bundle: "com.googlecode.iterm2",
    surface: "cli" });
  assert.ok(Math.abs(s.ts - Date.now() / 1000) < 60 && Number.isInteger(s.ts));
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(path.dirname(file)).mode & 0o777, 0o700);
  assert.deepEqual(lines(wake), ["/usr/bin/open -g -b example.agy-test"]);
  assert.equal(lines(psCalls).length, 1, "SessionStart measures the agy process");

  // PostToolUse is not registered, and an event this hook does not handle changes nothing.
  const before = fs.readFileSync(file, "utf8");
  send("PostToolUse", { toolCall: { name: "run_command", args: {} } });
  assert.equal(fs.readFileSync(file, "utf8"), before);

  // protojson omits a zero invocationNum: a missing one is the start of a turn.
  send("PreInvocation");
  s = readJSON(file);
  assert.equal(s.state, "thinking");
  assert.equal(s.label, "Thinking…");
  assert.equal(s.started, true);
  assert.equal(s.startedAt, s.ts);
  assert.equal(s.term_program, "iTerm.app", "carried over from the previous record");
  assert.equal(lines(wake).length, 2);
  assert.equal(lines(psCalls).length, 1, "a live agy pid is carried over without running ps");

  fs.writeFileSync(file, JSON.stringify({ ...s, ts: 1000, startedAt: 1000 }));
  send("PreInvocation", { invocationNum: 3 });
  s = readJSON(file);
  assert.equal(s.state, "thinking");
  assert.equal(s.startedAt, 1000, "a follow-up model call keeps the turn's start");
  assert.ok(s.ts > 1000, "and refreshes the heartbeat");
  assert.equal(s.label, "Thinking…");
  assert.equal(lines(wake).length, 2, "only a turn start wakes the app");

  send("Stop", { terminationReason: "NO_TOOL_CALL", executionNum: 0 });
  s = readJSON(file);
  assert.equal(s.state, "done");
  assert.equal(s.label, "Done");
  assert.equal(s.startedAt, 0);
  // An old ts makes any rewrite visible, even within the same second.
  fs.writeFileSync(file, JSON.stringify({ ...s, ts: 1000 }));
  const done = fs.readFileSync(file, "utf8");
  send("Stop", { terminationReason: "NO_TOOL_CALL" });
  assert.equal(fs.readFileSync(file, "utf8"), done, "late events do not revive or rewrite a finished turn");

  for (const stop of [{ terminationReason: "USER_CANCELED" }, { terminationReason: "ERROR" },
    { terminationReason: "NO_TOOL_CALL", error: "secret-error" }]) {
    send("PreInvocation", { invocationNum: 0 });
    assert.equal(readJSON(file).state, "thinking");
    send("Stop", stop);
    s = readJSON(file);
    assert.equal(s.state, "idle", JSON.stringify(stop));
    assert.equal(s.label, "");
    assert.equal(s.startedAt, 0);
  }

  // Quit from the menu keeps the app closed, even on a new turn.
  fs.writeFileSync(path.join(barDir(home), "quit-intent"), "");
  fs.rmSync(wake);
  send("PreInvocation", { invocationNum: 0 });
  send("SessionStart");
  assert.ok(!fs.existsSync(wake));
  fs.rmSync(path.join(barDir(home), "quit-intent"));

  const text = fs.readFileSync(file, "utf8");
  for (const secret of ["private-prompt", "transcript", "secret-error", "lastUserInput"]) {
    assert.ok(!text.includes(secret), secret + " must not be stored");
  }

  // agy restarted on the same conversation: the dead pid is measured again.
  const calls = lines(psCalls).length;
  send("PreInvocation", { invocationNum: 1 }, { ALIVE: "", FAKE_PS: "  500   1 ??  /bin/sh" });
  s = readJSON(file);
  assert.equal(lines(psCalls).length, calls + 1);
  assert.equal(s.pid, 0, "no agy ancestor means no pid");
  assert.equal(s.tty, "");
});

test("Antigravity hook records the host and picks up resumed and stale conversations", t => {
  const home = sandbox(t, "ccb-agy-host-");
  const states = path.join(barDir(home), "antigravity", "state.d");
  const send = (id, event, extra = {}, env = {}) =>
    hook(home, event, { conversationId: id, hookEventName: event, ...extra }, env);

  // Resumed without a SessionStart: the first model call creates the record.
  send("resumed", "PreInvocation", { invocationNum: 4, workspacePaths: ["/work/other"] },
    { T3CODE_THREAD_ID: "thread-9" });
  let s = readJSON(path.join(states, "resumed.json"));
  assert.equal(s.state, "thinking");
  assert.equal(s.started, true);
  assert.ok(s.startedAt > 0);
  assert.equal(s.cwd, "/work/other");
  assert.equal(s.project, "other");
  assert.equal(s.t3_thread, "thread-9");
  assert.equal(s.model, "");

  // Launched without a terminal and without an agy ancestor: no pid, no tty, no surface.
  send("headless", "SessionStart", {}, { FAKE_PS: "  500   1 ??  /usr/libexec/something" });
  s = readJSON(path.join(states, "headless.json"));
  assert.equal(s.pid, 0);
  assert.equal(s.tty, "");
  assert.equal(s.surface, "");
  assert.equal(s.term_program, "");

  // A second SessionStart from the same process changes nothing.
  send("same", "SessionStart");
  const first = fs.readFileSync(path.join(states, "same.json"), "utf8");
  const recent = new Date(Math.floor(Date.now() / 1000 - 60) * 1000);
  fs.utimesSync(path.join(states, "same.json"), recent, recent);
  send("same", "SessionStart");
  assert.equal(fs.readFileSync(path.join(states, "same.json"), "utf8"), first);
  assert.equal(fs.statSync(path.join(states, "same.json")).mtimeMs, recent.getTime());

  // SessionStart clears records older than a day and those of a dead agy.
  const old = Date.now() / 1000 - 25 * 3600;
  for (const [name, pid] of [["old", 0], ["dead", 777], ["live", 300], ["zero", 0]]) {
    fs.writeFileSync(path.join(states, name + ".json"), JSON.stringify({ pid }));
  }
  fs.writeFileSync(path.join(states, "junk.json"), "{not json");
  fs.utimesSync(path.join(states, "old.json"), old, old);
  send("fresh", "SessionStart");
  const left = fs.readdirSync(states).sort();
  assert.ok(!left.includes("old.json") && !left.includes("dead.json"), left.join(" "));
  for (const kept of ["live.json", "zero.json", "junk.json", "fresh.json", "resumed.json"]) {
    assert.ok(left.includes(kept), kept + " must be kept");
  }
  assert.ok(!left.some(name => name.endsWith(".tmp")));
});

test("Antigravity hook measures agy only when it must and keeps its files private", t => {
  const home = sandbox(t, "ccb-agy-measure-");
  const states = path.join(barDir(home), "antigravity", "state.d");
  const psCalls = path.join(home, "ps-calls");
  const send = (id, event, extra = {}, env = {}) =>
    hook(home, event, { conversationId: id, hookEventName: event, ...extra }, env);

  // A fresh HOME under a lax umask: the directories and the lock it makes are private anyway.
  // agy without a terminal: ps prints "??", which names no device.
  send("bg", "SessionStart", {}, { FAKE_PS: "  500   300 ??  /bin/sh\n  300     1 ??  /usr/local/bin/agy" });
  assert.equal(fs.statSync(path.join(barDir(home), "antigravity")).mode & 0o777, 0o700);
  assert.equal(fs.statSync(path.join(barDir(home), "antigravity", "events.lock")).mode & 0o777, 0o600);
  let s = readJSON(path.join(states, "bg.json"));
  assert.equal(s.pid, 300);
  assert.equal(s.tty, "");
  assert.equal(s.surface, "");

  // No agy ancestor at the start: follow-up model calls leave ps alone, the next turn asks again.
  send("late", "SessionStart", {}, { FAKE_PS: "  500   1 ??  /bin/sh" });
  assert.equal(readJSON(path.join(states, "late.json")).pid, 0);
  const calls = lines(psCalls).length;
  send("late", "PreInvocation", { invocationNum: 2 });
  assert.equal(lines(psCalls).length, calls, "no ps on a follow-up model call");
  send("late", "PreInvocation");
  assert.equal(lines(psCalls).length, calls + 1);
  s = readJSON(path.join(states, "late.json"));
  assert.equal(s.pid, 300);
  assert.equal(s.tty, "/dev/ttys004");

  // A dead agy's record goes on a session start, not on every model call.
  fs.writeFileSync(path.join(states, "dead.json"), JSON.stringify({ pid: 777 }));
  send("late", "PreInvocation", { invocationNum: 1 });
  send("late", "Stop", { terminationReason: "NO_TOOL_CALL" });
  assert.ok(fs.existsSync(path.join(states, "dead.json")));
  send("other", "SessionStart");
  assert.ok(!fs.existsSync(path.join(states, "dead.json")));
});
