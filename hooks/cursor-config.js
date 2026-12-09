// Cursor's user hooks are flat arrays. Match the entire installed command so another
// hook that reads the same script, or a neighbour with a similar name, survives.
const fs = require("node:fs");
const path = require("node:path");

const events = ["sessionStart", "sessionEnd", "beforeSubmitPrompt", "preToolUse",
  "postToolUse", "postToolUseFailure", "stop"];
const isObject = value => value !== null && typeof value === "object" && !Array.isArray(value);

exports.configureCursor = (home, script, action) => {
  const file = path.join(home, ".cursor", "hooks.json");
  let target = file;
  let previous;
  let mode = 0o600;
  try {
    try {
      // Work on the target of an existing symlink; never replace the symlink itself.
      if (fs.lstatSync(file).isSymbolicLink()) target = fs.realpathSync(file);
      previous = fs.readFileSync(target, "utf8");
      mode = fs.statSync(target).mode;
    } catch (error) {
      if (error.code !== "ENOENT" || fs.lstatSync(file, { throwIfNoEntry: false })) throw error;
      if (action !== "install") return action === "remove";
    }

    const config = previous === undefined ? { version: 1, hooks: {} } : JSON.parse(previous);
    if (!isObject(config) || (config.version !== undefined && config.version !== 1)
        || (config.hooks !== undefined && !isObject(config.hooks))) throw Error("unsupported hook format");
    const original = JSON.stringify(config);
    if (!config.hooks && action !== "install") return action === "remove";
    config.hooks ??= {};
    const quoted = "'" + script.replaceAll("'", "'\\''") + "'";
    for (const event of events) {
      const command = `/usr/bin/python3 ${quoted} ${event}`;
      const items = config.hooks[event] ?? [];
      if (!Array.isArray(items)) throw Error("unsupported hook list");
      const present = items.some(item => item?.command === command);
      if (action === "status" && !present) return false;
      if (action === "install" && !present) config.hooks[event] = [...items, { command }];
      if (action === "remove" && present) {
        config.hooks[event] = items.filter(item => item?.command !== command);
        if (!config.hooks[event].length) delete config.hooks[event];
      }
    }
    if (action === "status") return fs.existsSync(script);
    if (action === "install") config.version = 1;
    if (JSON.stringify(config) === original) return true;
    fs.mkdirSync(path.dirname(target), { recursive: true, mode: 0o700 });
    const temp = target + "." + process.pid + ".tmp";
    try {
      fs.writeFileSync(temp, JSON.stringify(config, null, 2) + "\n", { mode, flag: "wx" });
      const current = fs.existsSync(target) ? fs.readFileSync(target, "utf8") : undefined;
      if (current !== previous) throw Error("hooks changed while installing; retry");
      fs.renameSync(temp, target);
    } finally { fs.rmSync(temp, { force: true }); }
    return true;
  } catch (error) {
    // Invalid JSON may contain user-owned commands or credentials. Do not log its parser excerpt.
    // Settings shows what follows "<file>: " (HookInstall.switchProblem).
    console.error(`Could not read or update Cursor hooks at ${file}: ${error.code || "invalid or changed configuration"}`);
    return false;
  }
};
