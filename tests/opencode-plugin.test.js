// The OpenCode plugin, fed events shaped as OpenCode 2.5.1 sends them, through the real hooks.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const { spawnSync } = require("node:child_process");
const { scripts, sandbox, barDir, readJSON } = require("./hook-harness");

const plugin = path.join(__dirname, "..", "integrations", "opencode", "agent-control-bar.js");

// Runs the plugin in its own process and returns the session files left after each event.
const walk = (t, events) => {
  const home = sandbox(t);
  fs.mkdirSync(barDir(home), { recursive: true });
  for (const script of ["update", "lifecycle"]) {
    fs.copyFileSync(scripts[script], path.join(barDir(home), script + ".js"));
  }
  const stubs = path.join(home, "stubs.js");
  fs.writeFileSync(stubs, `const cp = require("node:child_process");
cp.execSync = () => { throw new Error("stubbed"); };
cp.spawn = () => ({ unref() {} });\n`);
  fs.copyFileSync(plugin, path.join(home, "plugin.mjs"));
  // The plugin asks for the next event once it has reported the one before.
  fs.writeFileSync(path.join(home, "drive.mjs"), `
import fs from "node:fs";
import plugin from "./plugin.mjs";
// For the hooks alone: here they would stub the plugin's own spawn.
process.env.NODE_OPTIONS = ${JSON.stringify(`--require=${stubs}`)};
const dir = process.env.HOME + "/.claude/control-bar/opencode/state.d";
const rows = () => (fs.existsSync(dir) ? fs.readdirSync(dir).sort() : [])
  .map((f) => JSON.parse(fs.readFileSync(dir + "/" + f, "utf8")));
const sessions = { ses_top: { directory: "/work/app" }, ses_sub: { directory: "/work/app", parentID: "ses_top" },
  ses_away: { directory: "/work/other" } };
const seen = [];
plugin.setup({
  location: { directory: "/work/app" },
  session: { get: async ({ sessionID }) => ({ id: sessionID, parentID: sessions[sessionID].parentID,
    location: { directory: sessions[sessionID].directory } }) },
  event: { subscribe: async function* () {
    for (const event of ${JSON.stringify(events)}) {
      yield event;
      seen.push(rows());
    }
    console.log(JSON.stringify({ pid: process.pid, seen }));
  } },
});
`);
  const res = spawnSync(process.execPath, [path.join(home, "drive.mjs")], {
    env: { ...process.env, HOME: home,
      PATH: path.dirname(process.execPath) + ":" + process.env.PATH },
    encoding: "utf8" });
  assert.equal(res.status, 0, res.stderr);
  return JSON.parse(res.stdout);
};

const event = (type, sessionID, data = {}) => ({ type, data: { sessionID, ...data } });
const states = (seen) => seen.map((rows) => rows.map((r) => `${r.sessionId} ${r.state}`).join(", "));

test("one OpenCode session is one row through working, needs you and done", (t) => {
  const { pid, seen } = walk(t, [
    event("session.created", "ses_top"),
    event("session.execution.started", "ses_top"),
    event("session.tool.input.started", "ses_top", { id: "call_1", name: "shell" }),
    event("permission.asked", "ses_top", { id: "per_1", action: "shell" }),
    event("permission.replied", "ses_top", { requestID: "per_1", reply: "once" }),
    event("session.tool.success", "ses_top", { id: "call_1" }),
    { type: "form.created", data: { form: { id: "frm_1", sessionID: "ses_top" } } },
    event("form.replied", "ses_top", { id: "frm_1" }),
    event("session.execution.succeeded", "ses_top"),
    event("session.deleted", "ses_top"),
  ]);
  assert.deepEqual(states(seen), ["ses_top idle", "ses_top thinking", "ses_top tool", "ses_top permission",
    "ses_top thinking", "ses_top thinking", "ses_top permission", "ses_top thinking", "ses_top done", ""]);
  const [row] = seen[2];
  assert.deepEqual([row.provider, row.cwd, row.project, row.tool, row.pid],
    ["opencode", "/work/app", "app", "Bash", pid]);
});

test("a subagent adds no row, and only its questions show on its parent's", (t) => {
  const { seen } = walk(t, [
    event("session.execution.started", "ses_top"),
    event("session.created", "ses_sub", { parentID: "ses_top" }),
    event("session.execution.started", "ses_sub"),
    event("permission.asked", "ses_sub", { id: "per_1", action: "edit" }),
    event("permission.asked", "ses_top", { id: "per_2", action: "shell" }),
    event("permission.replied", "ses_sub", { requestID: "per_1" }),
    // A tool beside an open question leaves the row asking.
    event("session.tool.success", "ses_top", { id: "call_1" }),
    event("permission.replied", "ses_top", { requestID: "per_2" }),
    event("session.execution.succeeded", "ses_sub"),
  ]);
  assert.deepEqual(states(seen), ["ses_top thinking", "ses_top thinking", "ses_top thinking",
    "ses_top permission", "ses_top permission", "ses_top permission", "ses_top permission",
    "ses_top thinking", "ses_top thinking"]);
});

test("a background subagent's question outlasts its parent's turn", (t) => {
  const { seen } = walk(t, [
    event("session.execution.started", "ses_top"),
    event("permission.asked", "ses_sub", { id: "per_1", action: "shell" }),
    event("session.execution.succeeded", "ses_top"),
    event("permission.replied", "ses_sub", { requestID: "per_1" }),
    // Stopped with its question unanswered: the turn's end closes it.
    event("session.execution.started", "ses_top"),
    event("permission.asked", "ses_sub", { id: "per_2", action: "shell" }),
    event("session.execution.interrupted", "ses_sub"),
  ]);
  assert.deepEqual(states(seen), ["ses_top thinking", "ses_top permission", "ses_top permission",
    "ses_top done", "ses_top thinking", "ses_top permission", "ses_top thinking"]);
});

test("a session of another open folder is left to that folder's copy", (t) => {
  const { seen } = walk(t, [
    event("session.execution.started", "ses_away"),
    event("permission.asked", "ses_away", { id: "per_1", action: "shell" }),
  ]);
  assert.deepEqual(states(seen), ["", ""]);
});
