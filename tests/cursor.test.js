const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { sandbox, barDir, run, readJSON, withPython } = require("./hook-harness");
const hooks = path.resolve(__dirname, "../hooks");

test("Cursor opt-in preserves other hooks and only removes its exact commands", t => {
  const home = sandbox(t, "ccb-user's cursor-");
  const config = path.join(home, ".cursor", "hooks.json");
  fs.mkdirSync(path.dirname(config));
  const original = { version: 1, hooks: { stop: [{ command: "someone-elses-hook" }] }, custom: true };
  fs.writeFileSync(config, JSON.stringify(original));
  const invoke = (file, argv) => run(path.join(hooks, file), home, { argv, env: withPython(home) });
  assert.equal(invoke("install.js", ["--cursor"]).status, 0);
  const registered = readJSON(config);
  assert.equal(invoke("install.js", ["--cursor-status"]).status, 0);
  assert.equal(registered.hooks.stop.length, 2);
  assert.ok(fs.existsSync(path.join(barDir(home), "cursor.py")));
  assert.match(fs.readFileSync(path.join(barDir(home), "cursor-identity.env"), "utf8"), /^BUNDLE_ID=/m);
  assert.ok(!fs.existsSync(path.join(home, ".claude", "settings.json")));
  invoke("install.js", ["--cursor"]);
  invoke("uninstall.js", ["--hooks-only"]);
  assert.deepEqual(readJSON(config), registered);
  const states = path.join(barDir(home), "cursor", "state.d");
  fs.mkdirSync(states, { recursive: true });
  fs.writeFileSync(path.join(states, "chat.json"), "{}");
  invoke("uninstall.js", ["--cursor"]);
  assert.ok(!fs.existsSync(path.join(states, "chat.json")));
  assert.deepEqual(readJSON(config), original);
  assert.equal(invoke("install.js", ["--cursor-status"]).status, 1);
  fs.writeFileSync(config, "broken");
  assert.notEqual(invoke("install.js", ["--cursor"]).status, 0);
  assert.equal(fs.readFileSync(config, "utf8"), "broken");
  // A syntax error fixed in place must be recoverable without uninstalling or losing foreign entries.
  fs.writeFileSync(config, JSON.stringify(original));
  assert.equal(invoke("install.js", ["--cursor"]).status, 0);
  assert.deepEqual(readJSON(config), registered);
});

test("Cursor tracks generations without transcript content and never blocks on bad input", t => {
  const home = sandbox(t);
  const file = path.join(barDir(home), "cursor/state.d/chat-1.json");
  fs.mkdirSync(barDir(home), { recursive: true });
  fs.writeFileSync(path.join(barDir(home), "cursor-identity.env"), 'BUNDLE_ID="example.cursor-test"');
  const invoke = (event, generation, extra = {}) => {
    const payload = { conversation_id: "chat-1", generation_id: generation, hook_event_name: event,
      workspace_roots: ["/work/my-project"], model: "composer", prompt: "private-prompt", ...extra };
    const isolated = [
      "import runpy, subprocess, sys",
      "from pathlib import Path",
      "subprocess.Popen = lambda args, **kw: (Path.home() / 'wake').write_text(' '.join(args))",
      "sys.argv = sys.argv[1:]",
      "runpy.run_path(sys.argv[0], run_name='__main__')",
    ].join("\n");
    const proc = spawnSync("/usr/bin/python3", ["-c", isolated, path.join(hooks, "cursor.py"), event],
      { env: { HOME: home }, input: JSON.stringify(payload), encoding: "utf8" });
    assert.equal(proc.status, 0, proc.stderr);
    return JSON.parse(proc.stdout);
  };
  invoke("sessionStart", "");
  assert.equal(readJSON(file).started, false);
  assert.match(fs.readFileSync(path.join(home, "wake"), "utf8"), /open -g -b example\.cursor-test$/);
  fs.rmSync(path.join(home, "wake"));
  fs.writeFileSync(path.join(barDir(home), "quit-intent"), "");
  assert.deepEqual(invoke("beforeSubmitPrompt", "a"), { continue: true });
  assert.equal(readJSON(file).state, "thinking");
  invoke("beforeSubmitPrompt", "b");
  assert.deepEqual(invoke("preToolUse", "b"), { permission: "allow" });
  invoke("stop", "a");
  invoke("beforeSubmitPrompt", "a");
  assert.equal(readJSON(file).state, "tool");
  assert.equal(readJSON(file).project, "my-project");
  assert.equal(readJSON(file).turn_id, "b");
  assert.ok(!fs.readFileSync(file, "utf8").includes("private-prompt"));
  invoke("stop", "b", { status: "aborted" });
  assert.equal(readJSON(file).state, "idle");
  invoke("postToolUse", "b");
  assert.equal(readJSON(file).state, "idle");
  assert.ok(!fs.existsSync(path.join(home, "wake")), "explicit Quit suppressed the prompts");
  fs.rmSync(path.join(barDir(home), "quit-intent"));
  // IdleQuit can end the app without deleting a chat's old JSON.
  fs.writeFileSync(file, JSON.stringify({ ...readJSON(file), ts: 1 }));
  invoke("beforeSubmitPrompt", "c");
  assert.match(fs.readFileSync(path.join(home, "wake"), "utf8"), /open -g -b example\.cursor-test$/);
  fs.rmSync(path.join(home, "wake"));
  invoke("beforeSubmitPrompt", "c");
  assert.ok(!fs.existsSync(path.join(home, "wake")), "retrying the same prompt must not relaunch");
  invoke("sessionEnd", "c");
  invoke("postToolUse", "c");
  assert.ok(!fs.existsSync(file));
  assert.ok(!fs.existsSync(path.join(home, "wake")));
  assert.deepEqual(invoke("preToolUse", "x", {conversation_id: "../bad"}), { permission: "allow" });
});

test("Cursor returns valid permissive responses even when payload or disk is unavailable", t => {
  const home = sandbox(t);
  fs.writeFileSync(path.join(home, ".claude"), "not a directory");
  for (const [event, input, expected] of [
    ["preToolUse", "{broken", { permission: "allow" }],
    ["beforeSubmitPrompt", JSON.stringify({ conversation_id: "c", hook_event_name: "beforeSubmitPrompt" }), { continue: true }],
    ["sessionEnd", "null", {}],
  ]) {
    const proc = spawnSync("/usr/bin/python3", [path.join(hooks, "cursor.py"), event],
      { env: { HOME: home }, input, encoding: "utf8" });
    assert.equal(proc.status, 0, proc.stderr);
    assert.deepEqual(JSON.parse(proc.stdout), expected);
  }
});
