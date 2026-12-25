// Agent Control Bar plugin for OpenCode 2: reports each session to the app's hooks, which show it
// in the menu bar. Copy it into ~/.config/opencode/plugins. See docs/integrations/opencode.md.

import { spawn } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";

const STEPS = {
  "session.created": "start",
  "session.execution.started": "prompt",
  "session.tool.input.started": "pre",
  "session.tool.success": "post",
  "session.tool.failed": "post",
  "permission.asked": "ask",
  "form.created": "ask", // the question tool
  "permission.replied": "answer",
  "form.replied": "answer",
  "form.cancelled": "answer",
  "session.execution.succeeded": "stop",
  "session.execution.failed": "stop",
  "session.execution.interrupted": "stop",
  "session.deleted": "end",
  "session.moved": "moved",
};
const SCRIPTS = { start: "lifecycle", end: "lifecycle", prompt: "update", pre: "update", post: "update",
  ask: "update", answer: "update", stop: "update" };
const COMMANDS = { ask: "permreq", answer: "post" };
// The menu bar has words for Claude Code's tool names.
const TOOLS = { shell: "Bash", edit: "Edit", write: "Write", patch: "Edit", read: "Read", grep: "Grep",
  glob: "Glob", webfetch: "WebFetch", websearch: "WebSearch", subagent: "Task" };

export default {
  id: "agent-control-bar",
  setup(ctx) {
    const bar = join(homedir(), ".claude", "control-bar");
    const here = ctx.location.directory;
    const found = new Map(); // session id -> its top session, or null for another folder's
    const asking = new Map(); // top session id -> its open questions, each with the session that asked
    const finished = new Set(); // top sessions whose turn is over

    const report = (step, payload) => new Promise((done) => {
      const child = spawn("node", [join(bar, SCRIPTS[step] + ".js"), COMMANDS[step] || step, "--provider", "opencode"], {
        // OpenCode's background server may have been started with a short PATH.
        env: { ...process.env, PATH: `${process.env.PATH}:/opt/homebrew/bin:/usr/local/bin` },
        stdio: ["pipe", "ignore", "ignore"],
      });
      child.on("error", done);
      child.on("close", done);
      child.stdin.on("error", () => {});
      child.stdin.end(JSON.stringify(payload));
    });

    // OpenCode loads one copy of a plugin for each open folder, and every copy hears every
    // folder's events: a session is reported by the copy of its own folder alone.
    const find = async (sessionID) => {
      if (!found.has(sessionID)) {
        let info = await ctx.session.get({ sessionID });
        const ours = info.location.directory === here;
        const child = !!info.parentID;
        while (ours && info.parentID) info = await ctx.session.get({ sessionID: info.parentID });
        found.set(sessionID, ours ? { top: info.id, child } : null);
      }
      return found.get(sessionID);
    };

    const handle = async ({ type, data }) => {
      const step = STEPS[type];
      const sessionID = data?.form?.sessionID ?? data?.sessionID;
      if (!step || !sessionID) return;
      if (step === "moved") return void found.delete(sessionID);
      // A deleted session can no longer be asked about, and ending an unknown one does nothing.
      if (step === "end") return report(step, { session_id: sessionID });
      const session = await find(sessionID);
      if (!session) return;
      // A subagent works inside its parent's row. Only its questions show, and the end of its turn
      // closes the ones it left open.
      const { top, child } = session;
      if (child && step !== "ask" && step !== "answer" && step !== "stop") return;

      const open = asking.get(top) ?? new Map();
      asking.set(top, open);
      const request = data.form?.id ?? data.requestID ?? data.id;
      let next = step;
      if (step === "ask") open.set(request, sessionID);
      if (step === "answer") open.delete(request);
      if (step === "prompt" || step === "stop") {
        const before = open.size;
        for (const [id, asker] of open) if (asker === sessionID) open.delete(id);
        if (child) {
          if (open.size === before) return;
          next = "answer";
        } else if (step === "prompt") finished.delete(top);
        else finished.add(top);
      }
      // A tool or a turn that ends beside an open question must not take the row out of Needs you.
      if (open.size && step !== "ask") return;
      // A background subagent can ask after its parent's turn is over: the answer leaves it Done.
      if (next === "answer" && finished.has(top)) next = "stop";

      return report(next, { session_id: top, cwd: here, pid: process.pid,
        tool_name: TOOLS[data.name] || data.name });
    };

    // One event at a time: the last report wins.
    (async () => {
      for await (const event of ctx.event.subscribe({ types: Object.keys(STEPS) })) {
        await handle(event).catch(() => {});
      }
    })().catch(() => {});
  },
};
