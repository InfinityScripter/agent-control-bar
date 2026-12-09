// The Antigravity CLI (agy) reads ~/.gemini/config/hooks.json: an object of NAMED hooks, each
// carrying its own events. We own exactly one name and never look inside the others, so a
// user's linters, gates and plugins survive every install and removal byte-for-byte by meaning.
//
// PreToolUse is deliberately absent. Its answer has a required `decision`, and every valid
// value changes behaviour: "allow" auto-approves the tool past the user's own permission list,
// "ask"/"force_ask" prompt for tools the user already allowed. Every hook is synchronous on agy's
// critical path, so nothing is registered that the panel does not need: PostInvocation carries
// nothing PreInvocation does not, and after PostToolUse the next PreInvocation refreshes the row
// anyway, while the tool's name would never be shown (a working row shows its thinking word).
const fs = require("node:fs");
const path = require("node:path");

const KEY = "agent-control-bar";
const events = ["SessionStart", "PreInvocation", "Stop"];
const isObject = value => value !== null && typeof value === "object" && !Array.isArray(value);
// Errors we raise ourselves name no file content and may be shown as they are.
const refuse = message => Object.assign(Error(message), { safe: true });

exports.configureAntigravity = (home, script, action) => {
  const file = path.join(home, ".gemini", "config", "hooks.json");
  let target = file;
  let previous;
  let mode = 0o600;
  try {
    try {
      // Work on the target of an existing symlink (a dotfiles checkout); never replace the link.
      if (fs.lstatSync(file).isSymbolicLink()) target = fs.realpathSync(file);
      previous = fs.readFileSync(target, "utf8");
      mode = fs.statSync(target).mode & 0o7777;
    } catch (error) {
      // A dangling link is a missing dotfiles target, not a missing file: writing here would put
      // a regular file in the link's place.
      if (error.code !== "ENOENT" || fs.lstatSync(file, { throwIfNoEntry: false })) throw error;
      if (action !== "install") return action === "remove";
    }

    // Agy may accept a file JSON.parse does not (comments). One that never names our key holds
    // nothing of ours, so removal is done without reading it; everywhere else, JSONC and broken
    // JSON throw here and are left exactly as they are.
    if (action === "remove" && previous !== undefined && !previous.includes(`"${KEY}"`)) return true;
    const config = previous === undefined ? {} : JSON.parse(previous);
    if (!isObject(config)) throw refuse("the file is not a JSON object of named hooks");
    const original = JSON.stringify(config);
    const quoted = "'" + script.replaceAll("'", "'\\''") + "'";
    const ourCommand = `/usr/bin/python3 ${quoted} `;
    const isOurHandler = item => isObject(item) && typeof item.command === "string"
      && item.command.startsWith(ourCommand);
    const ours = config[KEY];

    // The name is ours only while every command under it runs our script, whichever events a build
    // of this app registered (agy nests a tool event's handlers in matcher groups), plus agy's own
    // `enabled`. Anything else means someone else chose this name, and overwriting or deleting it
    // would destroy their hook.
    if (ours !== undefined) {
      const foreign = !isObject(ours)
        || (ours.enabled !== undefined && typeof ours.enabled !== "boolean")
        || Object.entries(ours).some(([field, entries]) => field !== "enabled"
          && (!Array.isArray(entries) || !entries.every(entry => isOurHandler(entry)
            || (isObject(entry) && Array.isArray(entry.hooks) && entry.hooks.every(isOurHandler)))));
      if (foreign) throw refuse(`"${KEY}" holds a hook this app did not write`);
    }

    if (action === "status") {
      // `enabled: false` is the user switching our hook off in agy itself: report it as off.
      return isObject(ours) && ours.enabled !== false
        && events.every(event => ours[event]?.length > 0)
        && fs.existsSync(script);
    }
    if (action === "install") {
      // Turning the switch on is an explicit request, so a previous `enabled: false` goes.
      config[KEY] = {
        ...(ours?.enabled === true ? { enabled: true } : {}),
        ...Object.fromEntries(events.map(event =>
          [event, [{ type: "command", command: ourCommand + event, timeout: 5 }]])),
      };
    } else {
      delete config[KEY];
    }
    // The app runs the installer on every launch; an unchanged file must keep its mtime.
    if (JSON.stringify(config) === original) return true;

    const dir = path.dirname(target);
    // Not recursive: install.js has made sure ~/.gemini exists, and creating it for a CLI that is
    // not there would make it look installed to others.
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { mode: 0o700 });
    const temp = target + "." + process.pid + ".tmp";
    try {
      fs.writeFileSync(temp, JSON.stringify(config, null, 2) + "\n", { mode: 0o600, flag: "wx" });
      // The write's mode went through the umask; the user's own mode (a group-shared dotfile)
      // is restored exactly.
      fs.chmodSync(temp, mode);
      const current = fs.existsSync(target) ? fs.readFileSync(target, "utf8") : undefined;
      if (current !== previous) throw refuse("hooks.json changed while updating it; retry");
      fs.renameSync(temp, target);
    } finally { fs.rmSync(temp, { force: true }); }
    return true;
  } catch (error) {
    // Invalid JSON may contain user-owned commands or credentials. Never log a parser excerpt.
    // Settings shows what follows "<file>: " (HookInstall.switchProblem).
    const reason = error.safe ? error.message : error.code || "invalid or changed configuration";
    console.error(`Could not read or update Antigravity hooks at ${file}: ${reason}`);
    return false;
  }
};
