// hooks/answer.js: one Bash command offered to the panel, and every way the wait can end.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { spawn } = require("node:child_process");
const { scripts, sandbox, run, execLog, barDir, stateDir } = require("./hook-harness");

const asksDir = (home) => path.join(barDir(home), "asks.d");
const payload = (over = {}) => ({ session_id: "s1", tool_name: "Bash", permission_mode: "default", cwd: __dirname,
  transcript_path: "/x/.claude/projects/-Projects-panel/s1.jsonl",
  tool_input: { command: "rm -rf build", description: "Clean" }, ...over });
const env = { CLAUDE_CODE_ENTRYPOINT: "cli", APP_RUNNING: "1" };
const switchedOn = (t) => {
  const home = sandbox(t);
  fs.mkdirSync(asksDir(home), { recursive: true });
  return home;
};
const until = async (read) => {
  for (let i = 0; i < 400; i++) {
    const value = read();
    if (value) return value;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  assert.fail("nothing happened in 10 s");
};

// Starts the hook, waits for its ask and hands both over; `ended` is its output once it exits.
const waiting = async (t, home) => {
  const child = spawn(process.execPath, ["-e", `require("node:child_process").execSync = () => "";
require(${JSON.stringify(scripts.answer)});`], { env: { ...process.env, ...env, HOME: home } });
  t.after(() => child.kill("SIGKILL"));
  let out = "";
  child.stdout.on("data", (d) => (out += d));
  const ended = new Promise((resolve) => child.on("close", (code) => resolve({ code, out })));
  child.stdin.end(JSON.stringify(payload()));
  const name = await until(() => fs.readdirSync(asksDir(home)).find((f) => f.endsWith(".json")));
  return { child, ended, ask: JSON.parse(fs.readFileSync(path.join(asksDir(home), name), "utf8")), name };
};
const setState = (home, state) => {
  fs.mkdirSync(stateDir(home), { recursive: true });
  fs.writeFileSync(path.join(stateDir(home), "s1.json"), JSON.stringify({ state }));
};

test("Allow and Deny reach Claude Code as its own decisions, and nothing is left behind", async (t) => {
  for (const [answer, behavior] of [["allow", "allow"], ["deny", "deny"]]) {
    const home = switchedOn(t);
    // What a killed hook left goes, and nothing the hook did not name.
    for (const old of ["e".repeat(32) + ".json.tmp", "e".repeat(32) + ".answer", "notes.txt"]) {
      fs.writeFileSync(path.join(asksDir(home), old), "");
      fs.utimesSync(path.join(asksDir(home), old), 1, 1);
    }
    const { ended, ask, name, child } = await waiting(t, home);
    assert.deepEqual(fs.readdirSync(asksDir(home)).sort(), [name, "notes.txt"].sort());
    assert.deepEqual([ask.command, ask.session, ask.pid], ["rm -rf build", "s1", child.pid]);
    assert.match(name, /^[0-9a-f]{32}\.json$/);
    assert.equal(fs.statSync(path.join(asksDir(home), name)).mode & 0o777, 0o600);
    // Another ask's answer, and a word that is neither answer, decide nothing.
    fs.writeFileSync(path.join(asksDir(home), "f".repeat(32) + ".answer"), "allow");
    fs.writeFileSync(path.join(asksDir(home), ask.id + ".answer"), "yes");
    await new Promise((resolve) => setTimeout(resolve, 500));
    assert.equal(child.exitCode, null);
    fs.writeFileSync(path.join(asksDir(home), ask.id + ".answer"), answer);
    const { code, out } = await ended;
    assert.equal(code, 0);
    const said = JSON.parse(out).hookSpecificOutput;
    assert.equal(said.hookEventName, "PermissionRequest");
    assert.equal(said.decision.behavior, behavior);
    assert.deepEqual(fs.readdirSync(asksDir(home)).sort(), ["f".repeat(32) + ".answer", "notes.txt"]);
  }
});

test("a prompt settled elsewhere ends the wait without a decision", async (t) => {
  const endings = {
    "answered in the terminal": (home) => setState(home, "thinking"),
    "the setting turned off": (home) => fs.rmSync(asksDir(home), { recursive: true }),
    "killed by Claude Code": (home, child) => child.kill("SIGTERM"),
  };
  for (const [how, end] of Object.entries(endings)) {
    const home = switchedOn(t);
    setState(home, "tool");   // update.js has not written "permission" yet
    const { child, ended } = await waiting(t, home);
    setState(home, "permission");
    await new Promise((resolve) => setTimeout(resolve, 500));
    assert.equal(child.exitCode, null, how);
    end(home, child);
    const { code, out } = await ended;
    assert.deepEqual([code, out], [0, ""], how);
    if (fs.existsSync(asksDir(home))) assert.deepEqual(fs.readdirSync(asksDir(home)), [], how);
  }
});

test("what the panel cannot show whole, or nobody has checked, stays in the terminal", (t) => {
  const input = (tool_input) => payload({ tool_input });
  const cases = [
    [{ ...env, APP_RUNNING: "" }, payload()],
    [{ ...env, CLAUDE_CODE_ENTRYPOINT: "claude-desktop" }, payload()],
    [env, payload({ cursor_version: "3" })],
    [env, payload({ tool_name: "Write" })],
    [env, payload({ permission_mode: "auto" })],
    [env, payload({ permission_mode: undefined })],
    [env, payload({ cwd: undefined })],
    [env, payload({ transcript_path: "" })],
    [env, input({ command: "x".repeat(601) })],
    [env, input({ command: "rm -rf build" + "\n".repeat(10) + "ls" })],
    ...["\u202e", "\r", "\t", "\u200b", "\u3164", "\u00a0", "\u2003", "\u2800", "\u2028", "\u0336", "\ufffc", "\u05d0", "\u{1e900}"]
      .map((character) => [env, input({ command: `ls ${character} rm` })]),
    [env, input({ command: "ls", dangerouslyDisableSandbox: true })],
    [env, input({ command: ["ls"] })],
  ];
  for (const [environment, body] of cases) {
    const home = switchedOn(t);
    const res = run(scripts.answer, home, { env: environment, stdin: JSON.stringify(body) });
    assert.deepEqual([res.status, res.stdout], [0, ""], res.stderr);
    // A question that was offered and timed out leaves as little behind. Asking for the app is the
    // last thing before offering, so a refusal shows as not having asked.
    assert.equal(execLog(home).length, environment.APP_RUNNING ? 0 : 1, JSON.stringify(body));
  }
  // A session that may write the answer itself, from the folder or from above it.
  for (const above of ["", ".claude", ".claude/control-bar", ".claude/control-bar/asks.d"]) {
    const home = switchedOn(t);
    const res = run(scripts.answer, home, { env, stdin: JSON.stringify(payload({ cwd: path.join(home, above) })) });
    assert.deepEqual([res.status, res.stdout], [0, ""], above);
    // Started there, and somewhere else by now.
    const launch = fs.realpathSync.native(path.join(home, above)).replace(/[^A-Za-z0-9]/g, "-");
    const moved = payload({ transcript_path: `/x/.claude/projects/${launch}/s1.jsonl` });
    assert.equal(run(scripts.answer, home, { env, stdin: JSON.stringify(moved) }).status, 0);
    assert.deepEqual(execLog(home), [], above);
  }
  const off = sandbox(t);
  assert.equal(run(scripts.answer, off, { env, stdin: JSON.stringify(payload()) }).stdout, "");
  assert.equal(fs.existsSync(barDir(off)), false);
});
