#!/usr/bin/env node
// Claude Code's PermissionRequest hook behind Settings › Agents › Answer permission prompts in the
// panel. It leaves one Bash command in ~/.claude/control-bar/asks.d for the app to show with Allow and
// Deny, and waits. The terminal keeps its own prompt all along: whatever ends the wait without an
// answer prints nothing, and Claude Code goes on as if this hook were not there.
//
// The folder is the switch: the app creates it when the setting is turned on and removes it when it
// is turned off. A hook of its own, because update.js must never wait.

const cp = require("child_process");
const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");

const dir = path.join(os.homedir(), ".claude", "control-bar");
const asks = path.join(dir, "asks.d");
// Under the hook's own 600 s in install.js and hooks.json, so that it ends here and cleans up.
const WAIT = 590_000;

// Same as in update.js: this names the session's state file, which the app's row is keyed by.
const safeId = (s) => String(s || "").replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 64) || "unknown";
// A session working in the folder of the answers, or above it, may be free to write there unasked.
const reachesAsks = (p) => {
  try {
    const folder = fs.realpathSync.native(asks);
    if (path.relative(fs.realpathSync.native(p.cwd), folder).split(path.sep)[0] !== "..") return true;
    // It may have moved since. The transcript's folder is named after the one it was started in.
    const launch = path.basename(path.dirname(p.transcript_path));
    return !launch.startsWith("-") || folder.replace(/[^A-Za-z0-9]/g, "-").startsWith(launch);
  } catch { return true; }
};
const readJSON = (file) => { try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return null; } };

// Characters that hide, reorder or push away text: control and format ones, blanks other than the
// space, marks drawn over a letter, and right-to-left letters.
const deceptive = /[^\P{C}\n]|[^\P{Z} ]|[\p{Default_Ignorable_Code_Point}\p{M}\u2800\ufffc\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufeff\u{10800}-\u{10fff}\u{1e800}-\u{1efff}]/u;

// The panel must show exactly what would run, short enough to see with the buttons under it. The
// rest is answered in the terminal, and so is an input with anything else to approve in it.
const showable = (input) => typeof input?.command === "string" && input.command.trim()
  && input.command.length <= 600 && input.command.split("\n").length <= 10 && !deceptive.test(input.command)
  && Object.keys(input).every((key) => ["command", "description", "timeout", "run_in_background"].includes(key));

let raw = "";
process.stdin.on("data", (d) => (raw += d));
process.stdin.on("end", () => {
  if (!fs.existsSync(asks)) return;
  let p = {};
  try { p = JSON.parse(raw); } catch {}
  // Only Claude Code in a terminal: elsewhere nobody has checked that its own prompt stays usable.
  if (process.env.CLAUDE_CODE_ENTRYPOINT !== "cli" || p.cursor_version) return;
  // The same for its other modes: these two were tried.
  if (!["default", "acceptEdits"].includes(p.permission_mode)) return;
  if (p.tool_name !== "Bash" || !showable(p.tool_input) || reachesAsks(p)) return;
  try { cp.execSync("pgrep -x ClaudeControlBar", { stdio: "ignore" }); } catch { return; }

  const session = safeId(p.session_id);
  const statePath = path.join(dir, "state.d", session + ".json");
  const id = crypto.randomBytes(16).toString("hex");
  const askPath = path.join(asks, id + ".json");
  const answerPath = path.join(asks, id + ".answer");
  const tmp = askPath + ".tmp";
  process.on("exit", () => {
    for (const file of [tmp, askPath, answerPath]) { try { fs.rmSync(file, { force: true }); } catch {} }
  });
  for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, () => process.exit(0));
  try {
    // Left by a hook that was killed before it could clean up.
    for (const name of fs.readdirSync(asks)) {
      const file = path.join(asks, name);
      if (!/^[0-9a-f]{32}\.(json|answer)(\.tmp)?$/.test(name)) continue;
      try { if (Date.now() - fs.statSync(file).mtimeMs > WAIT) fs.rmSync(file); } catch {}
    }
    fs.writeFileSync(tmp, JSON.stringify({ id, session, pid: process.pid, command: p.tool_input.command,
      ts: Date.now() / 1000 }), { mode: 0o600 });
    fs.renameSync(tmp, askPath);
  } catch { return; }   // turned off this very moment, or a full disk

  const agent = process.ppid;
  const started = Date.now();
  let prompted = false;
  setInterval(() => {
    let answer;
    try { answer = fs.readFileSync(answerPath, "utf8"); } catch {}
    if (answer === "allow" || answer === "deny") {
      const decision = answer === "allow" ? { behavior: "allow" }
        : { behavior: "deny", message: "Denied by the user in Agent Control Bar." };
      const said = JSON.stringify({ hookSpecificOutput: { hookEventName: "PermissionRequest", decision } });
      fs.writeSync(1, said + "\n");
      process.exit(0);
    }
    // After a Yes in the terminal Claude Code leaves this hook running. The session's next event
    // tells: update.js has moved it on from "permission".
    const state = readJSON(statePath)?.state;
    prompted ||= state === "permission";
    if ((prompted && state !== "permission") || process.ppid !== agent
        || Date.now() - started > WAIT || !fs.existsSync(askPath)) process.exit(0);
  }, 50);   // sooner than the session's next prompt, or the row would show this command under it
});
