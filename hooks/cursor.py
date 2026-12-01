#!/usr/bin/env python3
"""Project Cursor Agent hook metadata into the panel's session directory."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

EVENTS = {"sessionStart", "sessionEnd", "beforeSubmitPrompt", "preToolUse", "postToolUse",
          "postToolUseFailure", "stop"}
MAX_AGE = 24 * 3600


def record(p, event):
    sid = p.get("conversation_id") or p.get("session_id")
    if (p.get("hook_event_name") != event or event not in EVENTS or not isinstance(sid, str)
            or not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", sid)):
        return
    root = Path.home() / ".claude/control-bar/cursor"
    states = root / "state.d"
    states.mkdir(mode=0o700, parents=True, exist_ok=True)
    file = states / (sid + ".json")
    # Keep closed generations briefly, outside the board's *.json inventory: a delayed hook
    # must not bring a just-closed chat back. The next genuine generation may reopen it.
    closed = states / (sid + ".closed")
    with (root / "events.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = int(time.time())
        if event == "sessionStart":
            for old in states.iterdir():
                if old.suffix in (".json", ".closed") and old.stat().st_mtime < now - MAX_AGE:
                    old.unlink()
        source = file if file.exists() else closed
        prev = json.loads(source.read_text()) if source.exists() else {}
        gen = p.get("generation_id")
        if not isinstance(gen, str) or len(gen) > 256:
            gen = ""
        current = prev.get("turn_id", "")
        history = prev.get("previous_turns", [])
        if event == "sessionEnd":
            if file.exists() and not (gen and current and gen != current):
                os.replace(file, closed)
            return
        if event == "sessionStart":
            if file.exists():
                return
            # Reopening a chat seeds it as inactive. Keep the last turn ID so a delayed stop
            # for the closed generation cannot activate it again.
            state, label, active = "idle", "", False
        elif event == "beforeSubmitPrompt":
            if gen and (gen == current or gen in history):
                return
            if current:
                history = (history + [current])[-32:]
            state, label, active = "thinking", "Thinking…", True
        else:
            if (not file.exists() or not prev.get("started") or (gen and current and gen != current)
                    or prev["state"] in ("done", "idle")):
                return
            if event == "preToolUse":
                state, label = "tool", "Using tool"
            elif event == "stop":
                state, label = ("idle", "") if p.get("status") in ("error", "aborted") else ("done", "Done")
            else:
                state, label = "thinking", "Thinking…"
            active = True

        roots = p.get("workspace_roots")
        cwd = p.get("cwd") or (roots[0] if isinstance(roots, list) and roots else None) or prev.get("cwd", "")
        term = os.getenv("TERM_PROGRAM") or prev.get("term_program", "")
        bundle = os.getenv("__CFBundleIdentifier") or prev.get("term_bundle", "")
        surface = "cli" if term else "ide" if bundle == "com.todesktop.230313mzl4w4u92" else ""
        out = dict(provider="cursor", sessionId=sid, state=state, label=label, started=active, ts=now,
                   startedAt=(prev.get("startedAt") or now) if state in ("thinking", "tool") else 0,
                   cwd=cwd, project=os.path.basename(cwd), turn_id=current if event == "sessionStart" else gen or current,
                   previous_turns=history, model=p.get("model_id") or p.get("model") or prev.get("model", ""),
                   t3_thread=os.getenv("T3CODE_THREAD_ID") or prev.get("t3_thread", ""),
                   term_program=term, term_bundle=bundle, surface=surface)
        if event == "beforeSubmitPrompt":
            out["startedAt"] = now
        temp = file.with_suffix(".tmp")
        temp.write_text(json.dumps(out))
        os.replace(temp, file)
        if closed.exists():
            closed.unlink()
        # IdleQuit leaves the chat's JSON on disk. A fresh prompt in the same chat must
        # wake the bar in the background too, unless the user explicitly quit it.
        wake = event in ("sessionStart", "beforeSubmitPrompt")
        if wake and not (root.parent / "quit-intent").exists():
            identity = (root.parent / "cursor-identity.env").read_text()
            bundle_id = re.search(r'^BUNDLE_ID="([a-zA-Z0-9.-]+)"$', identity, re.MULTILINE)
            if bundle_id:
                subprocess.Popen(["/usr/bin/open", "-g", "-b", bundle_id[1]], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    os.umask(0o077)
    event = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        # Hooks for a completed tool may include a large result. Nothing beyond metadata is
        # retained; skip oversize payloads rather than consuming unbounded memory.
        data = sys.stdin.buffer.read(4 * 1024 * 1024 + 1)
        if len(data) <= 4 * 1024 * 1024:
            record(json.loads(data), event)
    except (ValueError, KeyError, TypeError, AttributeError, OSError):
        pass
    # An invalid permission-hook response can block a tool. Always return its neutral result,
    # including on malformed input and a full/unwritable state directory.
    print(json.dumps({"permission": "allow"} if event == "preToolUse" else
                     {"continue": True} if event == "beforeSubmitPrompt" else {}))
