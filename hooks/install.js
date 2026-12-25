#!/usr/bin/env node
// Installs the status-bar hooks into ~/.claude/settings.json (merging, never
// clobbering existing hooks) and copies update.js to ~/.claude/control-bar/.
// Re-runnable: existing status-bar hooks are stripped before re-adding.

const fs = require("fs");
const os = require("os");
const path = require("path");
const cp = require("child_process");

const home = os.homedir();
const sbDir = path.join(home, ".claude", "control-bar");
const updateDest = path.join(sbDir, "update.js");
const lifecycleDest = path.join(sbDir, "lifecycle.js");
const answerDest = path.join(sbDir, "answer.js");
const settingsPath = path.join(home, ".claude", "settings.json");
const ownerPath = path.join(sbDir, "owner.json");

// Two install channels, one set of hooks. As a Claude Code plugin the hooks are declared in
// hooks/hooks.json; as a brew/DMG app they are written into settings.json from here. Claude
// Code MERGES plugin hooks with settings.json hooks and runs every matching command, with no
// deduplication — so a user who has both gets two node processes per tool call, forever.
//
// The plugin wins, always: Claude Code removes its declared hooks on `plugin uninstall`, while
// hooks written into settings.json outlive any uninstall this app might not get to run. The
// lease is reclaimed the moment the plugin directory is gone from disk — a fact, not a timeout.
const readJSON = (file) => { try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return null; } };
const owner = readJSON(ownerPath);
const pluginOwns = !!(owner && owner.channel === "plugin" && owner.pluginRoot && fs.existsSync(owner.pluginRoot));

// Write-then-rename, not copyFileSync: these two files are EXECUTED by hooks that fire in
// parallel with this installer (it runs on every app launch, including the self-heal relaunch
// mid-session), and copyFileSync truncates the destination in place — node parsing a
// half-written update.js fails the user's live PreToolUse with a SyntaxError. The rename swaps
// whole files, and the mode is set at the temp file's creation, which also closes the old
// copy-then-chmod window. Owner-only because these are hook scripts Claude Code runs as this
// user; PRIVACY.md calls them trusted local code for exactly that reason.
//
// Done before the lease check below, unlike the hook registration: the lease decides WHOSE
// hook entries Claude Code runs, and both channels' Codex entries point at these two copies,
// so they have to be on disk whoever won.
const cursorDest = path.join(sbDir, "cursor.py");
const cursorOnly = process.argv.includes("--cursor");
const antigravityDest = path.join(sbDir, "antigravity.py");
const antigravityOnly = process.argv.includes("--antigravity");
// The app tells "not installed" (1, silent) from a broken config (1 with a reason) by the output,
// and asks on every Settings open: a probe must not create or copy anything.
if (process.argv.includes("--cursor-status")) {
  process.exit(require("./cursor-config").configureCursor(home, cursorDest, "status") ? 0 : 1);
}
if (process.argv.includes("--antigravity-status")) {
  process.exit(require("./antigravity-config").configureAntigravity(home, antigravityDest, "status") ? 0 : 1);
}
// A switch refuses before anything is copied, so a refused one leaves no script behind. The reason
// is shown in Settings as it is printed here.
const refuse = (reason) => { console.error(reason); process.exit(1); };
// Both switches register /usr/bin/python3. On a Mac without the Command Line Tools that is a shim
// putting up the "install the developer tools?" dialog, which the agent would then run on every
// event. `xcode-select -p` answers without that dialog (probeToolchain in main.swift does the same).
const python3Present = () => {
  try {
    const developer = String(cp.execFileSync("/usr/bin/xcode-select", ["-p"],
      { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] })).trim();
    if (!developer) return false;
    fs.accessSync(path.join(developer, "usr", "bin", "python3"), fs.constants.X_OK);
    return true;
  } catch { return false; }
};
if ((cursorOnly || antigravityOnly) && !python3Present()) {
  refuse("Python 3 needs the Command Line Tools: run xcode-select --install");
}
// Creating ~/.gemini for a CLI that is not there would make it look installed to others.
if (antigravityOnly && !fs.existsSync(path.join(home, ".gemini"))) refuse("Antigravity CLI not found (no ~/.gemini)");
fs.mkdirSync(sbDir, { recursive: true, mode: 0o700 });
const copies = cursorOnly || antigravityOnly ? [] : [["update.js", updateDest], ["lifecycle.js", lifecycleDest],
  ["answer.js", answerDest]];
// Refresh an opted-in installation even when its agent is closed. Without opt-in, leave it alone.
// Each hook reads its own identity copy: removing one agent must not unhook the other's wake-up.
const identity = fs.existsSync(path.join(__dirname, "identity.env")) ? "identity.env" : "../identity.env";
if (cursorOnly || fs.existsSync(cursorDest)) {
  copies.push([identity, path.join(sbDir, "cursor-identity.env")], ["cursor.py", cursorDest]);
}
if (antigravityOnly || fs.existsSync(antigravityDest)) {
  copies.push([identity, path.join(sbDir, "antigravity-identity.env")], ["antigravity.py", antigravityDest]);
}
for (const [src, dest] of copies) {
  const tmp = `${dest}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, fs.readFileSync(path.join(__dirname, src)), { mode: 0o600 });
  fs.renameSync(tmp, dest);
}
// Both switches stop here: falling through would install Claude Code's hooks into settings.json.
if (cursorOnly) {
  process.exit(require("./cursor-config").configureCursor(home, cursorDest, "install") ? 0 : 1);
}
if (antigravityOnly) {
  process.exit(require("./antigravity-config").configureAntigravity(home, antigravityDest, "install") ? 0 : 1);
}

const shellQuote = (value) => `'${value.replace(/'/g, `'\\''`)}'`;
// Ownership is the exact scripts a hook command points at — the only ones this installer has
// ever written — not the directory as a substring. "~/.claude/control-bar" is also a PREFIX of
// a user's own "~/.claude/control-bar-extra/custom.js", and a substring of any command that
// merely reads a file out of our directory; the substring check deleted both kinds of stranger.
// The bare spelling is anchored on the right for the same reason — without the boundary,
// "update.js" is a prefix of a neighbour's "update.js.bak". It cannot be dropped either: 0.0.1
// wrote its commands unquoted, and upgrades still have to recognise them. The shellQuote
// spelling is NOT redundant: with an apostrophe in the home path the escaped form is the only
// one the command contains — drop that branch and such a home never gets its hooks cleaned.
// (uninstall.js and bootstrap.py mirror this predicate; keep the three copies in step.)
const ownScripts = [updateDest, lifecycleDest, answerDest];
const boundary = (ch) => ch === undefined || ch === " " || ch === "'" || ch === '"';
const pointsAt = (command, script) => {
  for (let at = command.indexOf(script); at !== -1; at = command.indexOf(script, at + 1)) {
    if (boundary(command[at + script.length])) return true;
  }
  return command.includes(shellQuote(script));
};
const isOurs = (command) => ownScripts.some((script) => pointsAt(command, script));
// Per-hook, not per-entry: a foreign hook sharing an entry object with ours has to survive the
// filter. Used for both agents' files, which is why it takes the array rather than reaching
// for a global.
const stripOurs = (arr) =>
  (arr || [])
    .map((entry) => ({
      ...entry,
      hooks: (entry.hooks || []).filter((h) => !isOurs(h.command || "")),
    }))
    .filter((entry) => (entry.hooks || []).length > 0);
const cmd = (evt) =>
  `PATH="/opt/homebrew/bin:/usr/local/bin\${PATH:+:$PATH}" node ${shellQuote(updateDest)} ${evt}`;
const life = (evt) =>
  `PATH="/opt/homebrew/bin:/usr/local/bin\${PATH:+:$PATH}" node ${shellQuote(lifecycleDest)} ${evt}`;

// --- Codex CLI --------------------------------------------------------------------------
// Codex has a hook system of its own, almost mirroring Claude Code's: the same JSON shape in
// ~/.codex/hooks.json, the same events bar two — there is no Notification (the permission
// signal is PermissionRequest) and there is an Interrupt (Esc arrives as an event instead of
// being inferred from a transcript marker).
//
// Installed for BOTH channels, unlike Claude's: ~/.codex/hooks.json is the only place Codex
// looks, so the plugin channel standing down here would leave every plugin user's Codex
// sessions invisible. Nothing else about Codex is touched — in particular not config.toml,
// where the hook TRUST lives. This installer runs on every launch, and approving from here would
// be the app deciding on the user's behalf; the approval comes from a click instead (`mcpbar.py
// codex-hooks approve`), and Codex records it with the hash it computes itself.
const codexHome = path.join(home, ".codex");
const codexHooksPath = path.join(codexHome, "hooks.json");
// Codex kills SessionEnd and Interrupt after one second (three at most) — our end hook only
// deletes a file, which is why it can honestly promise that. Ten seconds for the rest covers a
// cold node start on a busy machine without ever holding a tool call for long.
const codexEvents = [
  ["UserPromptSubmit", cmd("prompt"), 10],
  ["PreToolUse", cmd("pre"), 10],
  ["PostToolUse", cmd("post"), 10],
  ["PermissionRequest", cmd("permreq"), 10],
  ["Stop", cmd("stop"), 10],
  ["Interrupt", cmd("stop"), 3],
  ["SessionStart", life("start"), 10],
  ["SessionEnd", life("end"), 3],
];

// False when ~/.codex/hooks.json could not be read or written — the one outcome that leaves a
// Codex user without sessions. The reason is said on the first line of output, which is the line
// the app shows.
const installCodexHooks = () => {
  if (!fs.existsSync(codexHome)) return true;  // no Codex here, nothing to hook into
  let file = { hooks: {} };
  if (fs.existsSync(codexHooksPath)) {
    file = readJSON(codexHooksPath);
    // Said out loud and left alone, exactly as for settings.json: rewriting it from {} would
    // take the user's own Codex hooks with it, and Claude's install must still proceed.
    if (!file || typeof file !== "object" || Array.isArray(file)) {
      console.error("~/.codex/hooks.json does not parse — Codex hooks not installed.");
      return false;
    }
  }
  if (!file.hooks || typeof file.hooks !== "object" || Array.isArray(file.hooks)) file.hooks = {};
  const before = JSON.stringify(file, null, 2) + "\n";

  for (const [evt, command, timeout] of codexEvents) {
    const kept = stripOurs(file.hooks[evt]);
    kept.push({ hooks: [{ type: "command", command: command + " --provider codex", timeout }] });
    file.hooks[evt] = kept;
  }

  const next = JSON.stringify(file, null, 2) + "\n";
  // Changing a hook's command makes Codex ask for trust again, so an unchanged file must not be
  // rewritten at all — this installer runs on every app launch.
  if (next === before) return true;
  try {
    fs.mkdirSync(codexHome, { recursive: true, mode: 0o700 });
    const tmp = `${codexHooksPath}.${process.pid}.tmp`;
    let mode;
    try { mode = fs.statSync(codexHooksPath).mode; } catch {}
    fs.writeFileSync(tmp, next, mode === undefined ? undefined : { mode });
    fs.renameSync(tmp, codexHooksPath);
    console.log("Installed Codex hooks into", codexHooksPath);
    console.log("Codex will ask you to trust them once, on its next start.");
    return true;
  } catch (err) {
    console.error("could not write " + codexHooksPath + ":", err.message);
    return false;
  }
};

const codexWritten = installCodexHooks();
// The exit status for "Claude's hooks are in place, Codex's are not" (EX_CANTCREAT). Its own
// code rather than a plain failure: the app must not announce that the session hooks are missing
// and start retrying over a Claude install that worked. A 0 was worse — it read as "Installed".
const CODEX_NOT_WRITTEN = 73;

if (pluginOwns) {
  console.log("Plugin channel owns the hooks (" + owner.pluginRoot + ") — nothing to install.");
  process.exit(codexWritten ? 0 : CODEX_NOT_WRITTEN);
}

// Retire the old 0.0.2 background watcher LaunchAgent on upgrade (0.0.3+ self-quits).
const OLD_AGENT_LABEL = "com.local.claudestatusbar.watcher";
const oldAgentPlist = path.join(home, "Library", "LaunchAgents", OLD_AGENT_LABEL + ".plist");
try { cp.execSync(`launchctl bootout gui/${process.getuid()}/${OLD_AGENT_LABEL}`, { stdio: "ignore" }); } catch {}
if (fs.existsSync(oldAgentPlist)) { fs.rmSync(oldAgentPlist); console.log("Removed old desktop watcher LaunchAgent."); }

fs.rmSync(path.join(sbDir, "watcher.sh"), { force: true });
// Retire pre-multi-session artifacts (single global state + empty liveness markers).
fs.rmSync(path.join(sbDir, "state.json"), { force: true });
fs.rmSync(path.join(sbDir, "sessions.d"), { recursive: true, force: true });

// A fingerprint of the file as we found it. Compared again just before the rename, because
// settings.json is shared: Claude Code writes it, the user edits it, and a plain read-modify-write
// would silently drop whatever landed in between. The one-off .bak only ever holds the state at
// first install, so it cannot recover a change made months later.
const stamp = () => {
  try { const st = fs.statSync(settingsPath); return `${st.mtimeMs}:${st.size}`; } catch { return ""; }
};

// Where the bytes actually belong. settings.json is commonly a symlink into ~/dotfiles, and
// renaming over the link replaces the link itself with a regular file — the dotfiles original
// then silently stops receiving changes and the user's sync is broken without a single error
// message. realpath answers that for a live link; for a DANGLING one (dotfiles not cloned yet)
// it throws, and the old fallback to the link path performed the exact replacement this resolve
// exists to prevent — so the link is followed by hand instead.
const resolveSettingsPath = () => {
  try { return fs.realpathSync(settingsPath); } catch {}
  try {
    if (fs.lstatSync(settingsPath).isSymbolicLink()) {
      return path.resolve(path.dirname(settingsPath), fs.readlinkSync(settingsPath));
    }
  } catch {}
  return settingsPath;
};

// Temp file in the same directory, then rename. A truncating write that dies halfway — no space
// left, a killed process — leaves the user with an empty settings.json and no working session.
// rename() within one filesystem is atomic: a reader sees either the whole old file or the whole
// new one, never a half of either.
const writeSettingsAtomic = (text, readAt) => {
  if (stamp() !== readAt) {
    console.error("settings.json changed while we were working on it — leaving it alone.");
    console.error("Nothing was written. The app tries again shortly, against the current file.");
    return false;
  }
  let mode;
  try { mode = fs.statSync(settingsPath).mode; } catch {}
  const target = resolveSettingsPath();
  const tmp = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, text, mode === undefined ? undefined : { mode });
  fs.renameSync(tmp, target);
  return true;
};

let settings = {};
const readAt = stamp();
if (fs.existsSync(settingsPath)) {
  try {
    settings = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
  } catch (err) {
    // Said out loud and left alone. An unhandled parse error killed the install with a stack
    // trace nobody sees (the app starts this without a terminal), so the symptom was an app
    // with no sessions in it and no explanation anywhere. Rewriting the file from {} instead
    // would be far worse: it would take the user's own settings with it.
    console.error("settings.json does not parse — hooks not installed:", err.message);
    console.error("Fix " + settingsPath + " and the app installs them on its next try.");
    process.exit(1);
  }
  const bak = settingsPath + ".bak-control-bar";
  if (!fs.existsSync(bak)) {
    // A backup of a secret is still the secret: owner bits only, and set AT creation —
    // copyFileSync inherits the source's mode, and a chmod after it leaves the file group-
    // readable (staff = every local account) for the window in between. Loud but non-fatal:
    // a machine that rejects the write must still get its hooks installed, and mcpbar.py's
    // per-refresh sweep in secure_root() revisits every .bak-control-bar* file after us.
    try {
      fs.writeFileSync(bak, fs.readFileSync(settingsPath),
        { mode: fs.statSync(settingsPath).mode & 0o700 });
    } catch (err) {
      console.error("could not write settings backup " + bak + ":", err.message);
    }
  }
}
// Compared against the re-serialised parse, not the raw file: the user's own formatting would
// otherwise read as a difference on every single launch.
const before = JSON.stringify(settings, null, 2) + "\n";
settings.hooks = settings.hooks || {};

const addUnmatched = (evt, command) => {
  settings.hooks[evt] = stripOurs(settings.hooks[evt]);
  settings.hooks[evt].push({ hooks: [{ type: "command", command }] });
};
const addMatched = (evt, command) => {
  settings.hooks[evt] = stripOurs(settings.hooks[evt]);
  settings.hooks[evt].push({ matcher: "*", hooks: [{ type: "command", command }] });
};

// Status hooks (drive the animation/label)
addUnmatched("UserPromptSubmit", cmd("prompt"));
addMatched("PreToolUse", cmd("pre"));
addMatched("PostToolUse", cmd("post"));
addUnmatched("Notification", cmd("notify"));
addMatched("PermissionRequest", cmd("permreq"));
// Waits for a click in the panel, once the setting is on; until then it exits at once.
settings.hooks.PermissionRequest.push({ matcher: "Bash", hooks: [{ type: "command", timeout: 600,
  command: `PATH="/opt/homebrew/bin:/usr/local/bin\${PATH:+:$PATH}" node ${shellQuote(answerDest)}` }] });
addUnmatched("Stop", cmd("stop"));
// Lifecycle hooks (launch the app on open; the app quits itself when no longer needed)
addUnmatched("SessionStart", life("start"));
addUnmatched("SessionEnd", life("end"));

// Written only when something actually differs. The app runs this on every launch so it can
// reclaim the hooks the moment the plugin goes away; rewriting an unchanged settings.json each
// time would churn the file the user edits by hand and bump its mtime for every watcher on it.
const next = JSON.stringify(settings, null, 2) + "\n";
if (next === before) {
  console.log("Hooks already current in", settingsPath);
} else if (writeSettingsAtomic(next, readAt)) {
  fs.mkdirSync(sbDir, { recursive: true, mode: 0o700 });
  // Atomic like every other state write: another install.js (two app launches racing, or a
  // launch racing SessionStart) reads this file, and a half-written owner.json parses to null —
  // which reads as "no lease" and re-creates the duplicate hooks the lease exists to prevent.
  const ownerTmp = `${ownerPath}.${process.pid}.tmp`;
  fs.writeFileSync(ownerTmp, JSON.stringify({ channel: "app", pluginRoot: "", ts: Date.now() }), { mode: 0o600 });
  fs.renameSync(ownerTmp, ownerPath);
  console.log("Installed control-bar hooks into", settingsPath);
  console.log("Scripts:", updateDest, "and", lifecycleDest);
  console.log("Backup (first run only):", settingsPath + ".bak-control-bar");
} else {
  // Nothing was installed, so this run is not a success. The app takes the exit status as the
  // verdict — it retries on a failure and shows why — and a 0 here told it everything was in
  // place while the hooks were missing. 75 is EX_TEMPFAIL: the file was busy, not broken.
  process.exitCode = 75;
}
// Only over an otherwise clean run: a settings.json that was not written is the bigger failure,
// and the app retries on it.
if (!codexWritten && !process.exitCode) process.exitCode = CODEX_NOT_WRITTEN;

// claude-status-bar — the project this was forked from — installs its own hooks under
// ~/.claude/statusbar. They are NOT stripped here on purpose: it is a separate product, and
// silently disabling something the user installed deliberately is worse than the duplication.
// Said out loud instead, because the symptom (two menu bar icons animating in step) is
// otherwise a mystery.
const legacy = path.join(home, ".claude", "statusbar");
const stillThere = Object.values(settings.hooks || {}).some((entries) =>
  (entries || []).some((entry) => (entry.hooks || []).some((h) => (h.command || "").includes(legacy))));
if (stillThere) {
  console.log("\nNote: claude-status-bar hooks are also installed (" + legacy + ").");
  console.log("Both apps will react to the same events. Remove one, or run its uninstaller.");
}
