// An agent that is neither Claude Code nor Codex reports under its own name. The thing to hold:
// it keeps to its own folder, and Claude's session and context records stay as they were.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { spawnSync } = require("node:child_process");
const {
  scripts, sandbox, run, spawnLog, barDir, stateDir, readJSON,
} = require("./hook-harness");

const agentDir = (home, name = "demo") => path.join(barDir(home), name, "state.d");
const sessionFile = (home, id, name) => path.join(agentDir(home, name), id + ".json");

// Claude records a sweep would take: a session with a dead process, and a context file without
// a session. A live one stands beside them.
const seedClaude = (home) => {
  const context = path.join(barDir(home), "context.d");
  fs.mkdirSync(stateDir(home), { recursive: true });
  fs.mkdirSync(context, { recursive: true });
  fs.writeFileSync(path.join(stateDir(home), "live.json"), JSON.stringify({ state: "tool", pid: process.pid }));
  fs.writeFileSync(path.join(stateDir(home), "dead.json"), JSON.stringify({ state: "idle", pid: 0 }));
  fs.writeFileSync(path.join(stateDir(home), "s1.json"), JSON.stringify({ state: "done", pid: 0 }));
  for (const id of ["live", "stray", "s1"]) {
    fs.writeFileSync(path.join(context, id + ".json"), JSON.stringify({ pct: 42, window: 200000, cost: 7, ts: Date.now() / 1000 }));
  }
};
const claudeRecords = (home) => ["state.d", "context.d"].flatMap((d) =>
  fs.readdirSync(path.join(barDir(home), d)).sort().map((f) =>
    [d, f, fs.readFileSync(path.join(barDir(home), d, f), "base64")]));

const hook = (home, script, event, payload, name = "demo", opts = {}) => {
  const res = run(scripts[script], home, { ...opts, argv: [event, "--provider", name],
    stdin: typeof payload === "string" ? payload : JSON.stringify(payload) });
  assert.equal(res.status, 0, res.stderr);
};

// What a Claude session exports to everything it starts, an agent of another kind included.
const CLAUDE_ENV = { CLAUDE_CODE_ENTRYPOINT: "cli", ANTHROPIC_BASE_URL: "https://api.deepseek.com/anthropic",
  T3CODE_THREAD_ID: "thread-1" };

test("an agent of its own walks every event and leaves Claude's records byte for byte", (t) => {
  const home = sandbox(t);
  seedClaude(home);
  const before = claudeRecords(home);
  const repo = path.join(home, "repo");
  fs.mkdirSync(repo);
  const chat = path.join(home, "chat.jsonl");
  fs.writeFileSync(chat, JSON.stringify({ type: "custom-title", customTitle: "private" }) + "\n");
  // Claude's session id on purpose: two agents generate theirs independently.
  const payload = { session_id: "s1", cwd: repo, tool_name: "Bash", pid: process.pid, transcript_path: chat };
  const steps = [["lifecycle", "start", "idle"], ["update", "prompt", "thinking"], ["update", "pre", "tool"],
    ["update", "post", "thinking"], ["update", "permreq", "permission"], ["update", "post", "thinking"],
    ["update", "stop", "done"]];
  for (const [script, event, state] of steps) {
    hook(home, script, event, payload, "demo", { env: CLAUDE_ENV });
    const out = readJSON(sessionFile(home, "s1"));
    assert.equal(out.state, state, event);
    assert.equal(out.provider, "demo", event);
    assert.equal(out.modelService, "custom", event);
    assert.equal(out.pid, process.pid, event);
    assert.equal(out.entrypoint, "", event);
    assert.equal(out.transcript, "", event);
    assert.equal(out.t3_thread || "", "", event);
    for (const key of ["title", "pct", "cost"]) assert.equal(out[key] ?? null, null, `${event}: ${key}`);
  }
  assert.equal(fs.statSync(sessionFile(home, "s1")).mode & 0o777, 0o600);
  assert.equal(fs.statSync(agentDir(home)).mode & 0o777, 0o700);
  assert.match(spawnLog(home).join("\n"), /^open /, "the app is woken for it");
  hook(home, "lifecycle", "end", payload);
  assert.deepEqual(fs.readdirSync(agentDir(home)), []);
  assert.deepEqual(claudeRecords(home), before);
});

test("through a shell the pid is the agent's own, not the shell's", (t) => {
  const home = sandbox(t);
  seedClaude(home);
  const before = claudeRecords(home);
  // The harness stubs a script it requires itself; a shell needs them preloaded instead.
  const stubs = path.join(home, "stubs.js");
  fs.writeFileSync(stubs, `const cp = require("node:child_process");
cp.execSync = () => { throw new Error("stubbed"); };
cp.spawn = () => ({ unref() {} });\n`);
  const shell = (script, event, payload) => {
    const res = spawnSync("sh", ["-c", `"$NODE" -r "$STUBS" "$SCRIPT" ${event} --provider demo`], {
      env: { ...process.env, HOME: home, NODE: process.execPath, STUBS: stubs, SCRIPT: scripts[script] },
      input: JSON.stringify(payload), encoding: "utf8" });
    assert.equal(res.status, 0, res.stderr);
  };
  for (const pid of [process.pid, undefined]) {
    for (const [script, event] of [["lifecycle", "start"], ["update", "prompt"]]) {
      shell(script, event, { session_id: "sh", pid });
      assert.equal(readJSON(sessionFile(home, "sh")).pid, pid || 0, event);
    }
  }
  shell("lifecycle", "end", { session_id: "sh" });
  assert.deepEqual(fs.readdirSync(agentDir(home)), []);
  assert.deepEqual(claudeRecords(home), before);
});

test("a taken or malformed name, and a payload without session_id, write nothing", (t) => {
  const home = sandbox(t);
  seedClaude(home);
  const before = claudeRecords(home);
  const names = ["claude", "cursor", "antigravity", "grok", "usage", "tcc-backup", "quit-intent",
    "self-heal-probed", "statusline-inner-command",
    "", "Demo", "Codex", "a_b", "..", "../x", "a/b", "demo\n", "x".repeat(33)];
  const calls = names.map((name) => [name, { session_id: "s1" }]).concat(
    [{}, { session_id: "" }, { session_id: 7 }, "null", "not json"].map((payload) => ["demo", payload]));
  for (const [name, payload] of calls) {
    for (const [script, event] of [["lifecycle", "start"], ["update", "prompt"], ["update", "stop"], ["lifecycle", "end"]]) {
      hook(home, script, event, payload, name, { env: { CONTROL_BAR_DEBUG: "1" } });
    }
  }
  // A flag with nothing after it names no one, so it is not Claude's either.
  for (const flag of ["--provider", "--provider=demo"]) {
    for (const [script, event] of [["lifecycle", "start"], ["update", "prompt"]]) {
      const res = run(scripts[script], home, { argv: [event, flag], stdin: '{"session_id":"s1"}' });
      assert.equal(res.status, 0, res.stderr);
    }
  }
  assert.deepEqual(fs.readdirSync(barDir(home)).sort(), ["context.d", "state.d"]);
  assert.deepEqual(fs.readdirSync(path.dirname(home)).includes("x"), false);
  assert.deepEqual(claudeRecords(home), before);
  assert.deepEqual(spawnLog(home), []);
});

test("an agent's labels are cut to 80 characters and its path to 1024", (t) => {
  const home = sandbox(t);
  const payload = { session_id: "long", cwd: "/" + "d".repeat(2000), tool_name: "😀".repeat(200), pid: "12" };
  for (const [script, event] of [["lifecycle", "start"], ["update", "pre"]]) {
    hook(home, script, event, payload);
    const out = readJSON(sessionFile(home, "long"));
    assert.equal(out.cwd.length, 1024, event);
    assert.equal(out.project, "d".repeat(80), event);
    assert.equal(out.pid, 0, "a pid that is not a number is no pid");
    if (event === "pre") assert.equal(out.tool, "😀".repeat(80));
  }
});

test("an agent's start keeps a session without a pid for an hour, with or without the app", (t) => {
  for (const APP_RUNNING of ["0", "1"]) {
    const home = sandbox(t);
    seedClaude(home);
    const before = claudeRecords(home);
    fs.mkdirSync(agentDir(home), { recursive: true });
    const age = (id, pid, minutes) => {
      fs.writeFileSync(sessionFile(home, id), JSON.stringify({ state: "done", pid }));
      const at = Date.now() / 1000 - minutes * 60;
      fs.utimesSync(sessionFile(home, id), at, at);
    };
    age("quiet", 0, 30);
    age("old", 0, 90);
    age("open", process.pid, 90);
    hook(home, "lifecycle", "start", { session_id: "new" }, "demo", { env: { APP_RUNNING } });
    assert.deepEqual(fs.readdirSync(agentDir(home)).sort(), ["new.json", "open.json", "quiet.json"]);
    assert.deepEqual(claudeRecords(home), before);
  }
});

test("the sh example in docs/integrations.md walks a session through its states", (t) => {
  const home = sandbox(t);
  fs.mkdirSync(barDir(home), { recursive: true });
  for (const script of ["update", "lifecycle"]) {
    fs.copyFileSync(scripts[script], path.join(barDir(home), script + ".js"));
  }
  const stubs = path.join(home, "stubs.js");
  fs.writeFileSync(stubs, `const cp = require("node:child_process");
cp.execSync = () => { throw new Error("stubbed"); };
cp.spawn = () => ({ unref() {} });\n`);
  const doc = fs.readFileSync(path.join(__dirname, "..", "docs", "integrations.md"), "utf8");
  // The pauses print the session file instead, which the end of the example removes.
  const res = spawnSync("sh", ["-e"], {
    env: { ...process.env, HOME: home, NODE_OPTIONS: `--require=${stubs}`,
      PATH: path.dirname(process.execPath) + ":" + process.env.PATH },
    input: `sleep() { cat "$HOME/.claude/control-bar/demo/state.d/demo-1.json"; echo; }\n`
      + doc.match(/```sh\n# demo-agent\.sh\n([\s\S]*?)```/)[1],
    encoding: "utf8" });
  assert.equal(res.status, 0, res.stderr);
  assert.deepEqual(res.stdout.trim().split("\n").map((line) => JSON.parse(line).state),
    ["thinking", "tool", "permission", "done"]);
  assert.deepEqual(fs.readdirSync(agentDir(home)), []);
});

test("a full uninstall removes the sessions of agents with their own names", (t) => {
  const home = sandbox(t);
  for (const name of ["demo", "opencode", "codex"]) {
    hook(home, "lifecycle", "start", { session_id: "s" }, name);
  }
  const limits = path.join(barDir(home), "opencode", "limits.json");
  fs.writeFileSync(limits, "{}");
  fs.writeFileSync(path.join(barDir(home), "quit-intent"), "");
  assert.equal(run(scripts.uninstall, home, { argv: ["--hooks-only"] }).status, 0);
  assert.ok(fs.existsSync(agentDir(home)), "the plugin's hand-over leaves sessions alone");
  const res = run(scripts.uninstall, home);
  assert.equal(res.status, 0, res.stderr);
  assert.equal(fs.existsSync(agentDir(home)), false);
  assert.equal(fs.existsSync(agentDir(home, "opencode")), false);
  assert.ok(fs.existsSync(limits), "OpenCode Go's limits are not a session folder");
  assert.ok(fs.existsSync(agentDir(home, "codex")), "Codex's folder is left as before");
});
