#!/usr/bin/env node
// SessionStart/SessionEnd hooks. Usage: node lifecycle.js <start|end> [--provider <name>]
// (hook JSON, incl. session_id, on stdin)

const fs = require("fs");
const os = require("os");
const path = require("path");
const cp = require("child_process");

const BUNDLE_ID = "io.github.infinityscripter.claude-control-bar";
const EXEC = "ClaudeControlBar";
const dir = path.join(os.homedir(), ".claude", "control-bar");
const event = process.argv[2];
// See update.js for why one file serves every agent. Each but Claude gets its own directory,
// never a second shape.
const providerFlag = process.argv.indexOf("--provider");
const agent = providerFlag > 0 ? process.argv[providerFlag + 1] || "" : "";
const codex = agent === "codex";
const other = providerFlag > 0 && !codex;
// The same list and helpers as update.js — keep them in step.
const TAKEN = ["claude", "cursor", "antigravity", "grok",
  "usage", "tcc-backup", "quit-intent", "self-heal-probed", "statusline-inner-command"];
if (other && (!/^[a-z0-9-]{1,32}$/.test(agent) || TAKEN.includes(agent))) process.exit(0);
if (process.argv.some((arg) => arg.startsWith("--provider="))) process.exit(0);
const stateDir = providerFlag > 0 ? path.join(dir, agent, "state.d") : path.join(dir, "state.d");
const cut = (s, length) => typeof s === "string" ? Array.from(s).slice(0, length).join("") : "";
const agentPid = (pid) => Number.isInteger(pid) && pid > 0 && pid < 2 ** 31 ? pid : 0;
// One file per session, written by hooks/statusline.py: the context percentage Claude Code
// itself reported. It lives and dies with the session file, or context.d grows without bound.
// The others have none (Codex states the context in its own rollout), and these files are
// Claude's: nobody else's start or end may remove one.
const contextDir = path.join(dir, "context.d");
const sessionDirs = providerFlag > 0 ? [stateDir] : [stateDir, contextDir];

// 0700/0600 everywhere below, not the umask default. A session file carries the working
// directory, the transcript path and the pid, and the home folder is group-readable by staff
// on macOS — which is every local account on the machine.
// Another agent's folder waits for a valid event: see run().
if (!other) fs.mkdirSync(stateDir, { recursive: true, mode: 0o700 });

const running = () => { try { cp.execSync(`pgrep -x ${EXEC}`, { stdio: "ignore" }); return true; } catch { return false; } };
const safeId = (s) => String(s || "").replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 64) || "unknown";

// kill(pid, 0) probes existence without signalling: it throws ESRCH when the process is gone
// and EPERM when it exists but belongs to someone else (same user here, so it should not
// happen — treated as alive anyway, because deleting a live session's file is the worse error).
// The session's controlling terminal, for focusing its exact window and tab on a click. Mirrors
// ttyDev() in update.js — keep the two in step. Seeded here as well as there so a session that has
// only just started, and is already a clickable row, clicks to the right place.
const ttyDev = () => {
  try {
    let pid = String(process.pid);
    for (let i = 0; i < 6 && pid && pid !== "1"; i++) {
      const [tty, ppid] = cp.execSync(`ps -o tty=,ppid= -p ${pid}`, { encoding: "utf8" })
        .trim().split(/\s+/);
      if (tty && tty.startsWith("tty")) return "/dev/" + tty;
      pid = ppid;
    }
  } catch {}
  return "";
};

const alive = (pid) => {
  if (!(pid > 0)) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; }
};

const forget = (id) => {
  for (const d of sessionDirs) {
    try { fs.rmSync(path.join(d, id + ".json"), { force: true }); } catch {}
  }
};

// The rollout's first line is a session_meta record naming the surface and whether this thread
// is the user's or a worker's. Read once, at SessionStart: neither fact changes mid-session,
// and the per-event hook must not pay for a file open it does not need.
//
// `originator` is the honest source for the surface — a Codex session in the IDE and one in
// the desktop app both report `source: "vscode"`, so the hook payload cannot tell them apart.
// An unknown originator yields no surface rather than a guessed one: a wrong "CLI" badge on a
// desktop session is worse than no badge.
const CODEX_SURFACES = {
  // Two spellings for the terminal: codex_cli_rs is what older builds wrote, "codex-tui" is what
  // 0.154 writes — measured across 303 rollouts on this machine, where codex_cli_rs appears zero
  // times. Dropping the old one would blank the badge for anyone still on a build that sends it.
  codex_cli_rs: "cli", "codex-tui": "cli", codex_vscode: "ide", codex_work_desktop: "app",
  "Codex Desktop": "app", codex_exec: "exec",
};

// How much of that first line is worth reading. It used to be 8 KB, and on this machine every one
// of 303 rollouts opens with more than that — median 19 KB, largest 70 KB — so the parse threw on
// half an object, the catch said "unknown", and no session from this build ever got a badge.
// Half a megabyte leaves the line room to grow; past it the answer is no answer, never a
// truncated line handed to JSON.parse.
const CODEX_META_BYTES = 524288;

// The two hooks are installed as separate scripts and classify the same endpoint.
function claudeModelService() {
  if (["BEDROCK", "VERTEX", "FOUNDRY"].some((host) => process.env[`CLAUDE_CODE_USE_${host}`] === "1")) {
    return "custom";
  }
  const base = process.env.ANTHROPIC_BASE_URL;
  if (!base) return "anthropic";
  try {
    const url = new URL(base);
    if (url.protocol !== "https:") return "custom";
    switch (url.hostname) {
      case "api.anthropic.com": return "anthropic";
      case "api.deepseek.com": return "deepseek";
      case "api.z.ai":
      case "open.bigmodel.cn": return "zai";
      case "openrouter.ai": return "openrouter";
    }
  } catch {}
  return "custom";
}

const codexMeta = (transcript) => {
  if (!transcript) return { surface: "", worker: false };
  let fd;
  try {
    fd = fs.openSync(transcript, "r");
    const buf = Buffer.alloc(CODEX_META_BYTES);
    const read = fs.readSync(fd, buf, 0, CODEX_META_BYTES, 0);
    const text = buf.toString("utf8", 0, read);
    const end = text.indexOf("\n");
    // No newline: the file's own size tells the two cases apart — a file one record long (the
    // whole read is the line) against a line that does not end inside what we took.
    if (end === -1 && read < fs.fstatSync(fd).size) return { surface: "", worker: false };
    const meta = (JSON.parse(end === -1 ? text : text.slice(0, end)) || {}).payload || {};
    const service = typeof meta.model_provider === "string" ? meta.model_provider.trim().toLowerCase() : "";
    return {
      surface: CODEX_SURFACES[meta.originator] || "",
      modelService: ["openai", "deepseek", "zai", "openrouter"].includes(service) ? service : service && "custom",
      // Anything that is not the user's own thread is somebody's worker: `subagent` and
      // `guardian_review` both appear in this machine's rollouts. A missing field is an older
      // Codex that had no workers at all, so it counts as the user's.
      worker: typeof meta.thread_source === "string" && meta.thread_source !== "user",
    };
  } catch {
    return { surface: "", worker: false };
  } finally {
    if (fd !== undefined) { try { fs.closeSync(fd); } catch {} }
  }
};

const HOUR_MS = 3_600_000;

// With the app up, a dead pid is not the whole answer, so a file also has to have been silent
// for a while. A resumed session rewrites its file under a new pid, and a sweep that read the old
// pid a moment earlier would delete the new event. A Codex terminal session gets a day rather
// than an hour: the pid on record can be Codex's shared daemon, the app keeps the row for as long
// as the terminal's owner lives, and a file swept sooner takes that row away with it.
const silentLongEnough = (file, state) => {
  const grace = (codex && state.surface === "cli" ? 24 : 1) * HOUR_MS;
  try { return Date.now() - fs.statSync(file).mtimeMs >= grace; } catch { return false; }
};

const reapDeadSessions = (appRunning) => {
  let files = [];
  try { files = fs.readdirSync(stateDir); } catch { return; }
  for (const f of files.filter((n) => n.endsWith(".json"))) {
    const full = path.join(stateDir, f);
    let state = {};
    try { state = JSON.parse(fs.readFileSync(full, "utf8")) || {}; } catch {}
    if (alive(state.pid || 0)) continue;
    // The age is read here, after the pid and straight before the unlink: an event that landed
    // in between has made the file young again.
    // Another agent that sends no pid is not known to be gone, app or no app.
    if ((appRunning || (other && !state.pid)) && !silentLongEnough(full, state)) continue;
    forget(f.slice(0, -5));
  }
  // Strays: statusline.py runs detached, and a capture from the session's last redraw can land
  // AFTER SessionEnd's forget() — re-creating context.d/<sid>.json with no state file to pair
  // with. The loop above walks stateDir only, so such a file was never visited again and the
  // directory grew without bound, the exact leak the header comment promises away.
  let ctx = [];
  if (providerFlag > 0) return;   // Only Claude writes context files, so only its sweep owns them.
  try { ctx = fs.readdirSync(contextDir); } catch { return; }
  for (const f of ctx.filter((n) => n.endsWith(".json"))) {
    if (!fs.existsSync(path.join(stateDir, f))) {
      try { fs.rmSync(path.join(contextDir, f), { force: true }); } catch {}
    }
  }
};

const writeAtomic = (file, obj) => {
  const tmp = file + "." + process.pid + ".tmp";
  // The mode is set at creation rather than chmod'ed after: the temp file is written in full
  // before the rename, so a later chmod would leave it world-readable for that whole window.
  fs.writeFileSync(tmp, JSON.stringify(obj), { mode: 0o600 });
  fs.renameSync(tmp, file);
};

let input = "", done = false;
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", () => run());
process.stdin.on("error", () => run());
setTimeout(run, 1000); // hooks always pipe stdin, but never hang the session

function run() {
  if (done) return; done = true;
  let id = "", cwd = "", transcript = "", source = "", cursor = false, pid;
  // The transcript path is carried from the very first event so the next hook can measure the
  // context window without waiting for one that happens to include it.
  try { const j = JSON.parse(input); id = j.session_id; cwd = j.cwd || ""; transcript = j.transcript_path || ""; source = j.source || ""; cursor = !!j.cursor_version; pid = j.pid; } catch {}
  // Cursor's own agent, not a Claude Code session — see the same check in update.js.
  if (cursor) process.exit(0);
  if (other) {
    if (!id || typeof id !== "string") process.exit(0);
    cwd = cut(cwd, 1024);
    transcript = "";
  }
  id = safeId(id);
  const statePath = path.join(stateDir, id + ".json");

  if (event === "start") {
    const meta = codex ? codexMeta(transcript) : { surface: "", worker: false };
    // SessionStart fires for brand-new sessions AND for resumes (--resume/--continue, wake
    // after sleep, compaction). Only a genuinely new session voids a prior explicit Quit (see
    // update.js's self-relaunch suppress) — a resume honors it, or the app "comes back on its
    // own" the moment a laptop lid opens. No source at all is an old Claude Code: it keeps the
    // pre-source behavior, else one Quit would leave the app permanently down there.
    // bootstrap.py's may_launch() applies this same list in parallel — keep the two in step.
    const resumed = ["resume", "compact", "fork"].includes(source);
    if (!resumed && !meta.worker) {
      try { fs.rmSync(path.join(dir, "quit-intent"), { force: true }); } catch {}
    }
    // Leftovers from a crash would inflate the count, so they go — but only the ones whose
    // process is actually gone. The app not running is no evidence a SESSION is dead: two
    // sessions opening at once both see it down, and the second one's blanket wipe took out
    // the first one's file before the app had ever read it. Liveness is the pid, nothing else.
    // The sweep also runs with the app up, under a stricter rule: the app only stops showing a
    // closed session and never deletes its file, and SessionEnd does not always come, so nothing
    // else would ever empty this directory while the app stays running.
    reapDeadSessions(running());
    // A worker can reap stale files, but belongs to its parent's row and must not launch the app.
    if (meta.worker) process.exit(0);
    // Seed an idle file: counts the session immediately, and clears any frozen state from a
    // resume (SessionStart fires on resume with no active turn).
    try {
      // started:false — a merely-opened conversation seeds this for launch + liveness but stays out of
      // the dropdown until it has real activity (update.js flips started:true on a prompt/tool).
      const seed = { state: "idle", label: "", tool: "", project: cwd ? path.basename(cwd) : "", cwd, sessionId: id, transcript, entrypoint: process.env.CLAUDE_CODE_ENTRYPOINT || "", term_program: process.env.TERM_PROGRAM || "", term_bundle: process.env.__CFBundleIdentifier || "", tty: ttyDev(), pid: process.ppid, started: false, startedAt: 0, ts: Math.floor(Date.now() / 1000) };
      if (codex) {
        seed.provider = "codex";
        seed.surface = meta.surface;
        let modelService = meta.modelService;
        if (!modelService) {
          try { modelService = JSON.parse(fs.readFileSync(statePath, "utf8")).modelService; } catch {}
        }
        if (modelService) seed.modelService = modelService;
      } else if (other) {
        Object.assign(seed, { provider: agent, modelService: "custom", entrypoint: "",
          project: cut(seed.project, 80), pid: agentPid(pid) });
      } else {
        seed.modelService = claudeModelService();
        // A compaction restarts the session mid-turn, and the next read of the title is a turn away.
        try {
          const { title } = JSON.parse(fs.readFileSync(statePath, "utf8"));
          if (title) seed.title = title;
        } catch {}
      }
      fs.mkdirSync(stateDir, { recursive: true, mode: 0o700 });
      writeAtomic(statePath, seed);
    } catch {}
    if (!resumed || !fs.existsSync(path.join(dir, "quit-intent"))) {
      cp.spawn("open", ["-g", "-b", BUNDLE_ID], { stdio: "ignore", detached: true }).unref();
    }
  } else if (event === "end") {
    // Removing the file drops this session from the aggregate — this is also what recovers a
    // frozen animation on force-quit (SessionEnd fires, but no Stop). No state rewrite needed.
    //
    // Unless the file belongs to another thread. SessionEnd carries no agent id — Codex's own
    // schema defines none on it — so a worker's end is told apart by the only other thing it
    // brings: the rollout it was written for. Deleting a file recorded against a different
    // rollout takes a live session's row off the panel while it is still working.
    //
    // A state file read, not the rollout read SessionStart does: this hook promises Codex it can
    // finish inside one second, and it keeps that promise by only ever touching small files of
    // our own.
    if (codex && transcript) {
      let prev = {};
      try { prev = JSON.parse(fs.readFileSync(statePath, "utf8")); } catch {}
      if (prev.transcript && prev.transcript !== transcript) process.exit(0);
    }
    forget(id);
  }
  process.exit(0);
}
