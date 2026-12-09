#!/usr/bin/env python3
"""Project Antigravity CLI (agy) hook events into the panel's session directory.

agy parses a hook's stdout strictly and runs every hook synchronously on its agent loop. This
script therefore answers exactly {} to every event, exits 0 whatever happened, and never runs
anything slow on the path of a model call. Only metadata is kept: never the prompt
(lastUserInput), error text or the transcript path.
"""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

EVENTS = {"SessionStart", "PreInvocation", "Stop"}
MAX_AGE = 24 * 3600
MAX_INPUT = 4 * 1024 * 1024
# The id names a file; anything that could climb out of state.d is rejected.
CONVERSATION_ID = re.compile(r"[A-Za-z0-9_-]{1,128}")
# Stop reasons where the turn did not finish its work: no "Done" and no completion sound.
ABANDONED = {"USER_CANCELED", "ERROR"}


def text(value):
    return value if isinstance(value, str) else ""


def count(value):
    # protojson writes 64-bit integers as strings and omits zero values altogether.
    if isinstance(value, bool):
        return 0
    if isinstance(value, int):
        return value
    if isinstance(value, str) and value.isdigit():
        return int(value)
    return 0


def alive(pid):
    try:
        os.kill(pid, 0)
    except PermissionError:
        return True  # someone else's process, but a live one (the app's pidAlive agrees)
    except OSError:
        return False
    return True


def agy_process():
    """(pid, tty) of the nearest agy ancestor, or (0, "") when there is none.

    The hook's parent is whatever agy spawned it through (sh execs a single command away), so the
    walk goes up a few levels. One ps call answers every level at once.
    """
    try:
        table = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,tty=,comm="], stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, timeout=2).stdout
    except (OSError, subprocess.SubprocessError):
        return 0, ""
    parents = {}
    for line in table.splitlines():
        fields = line.split(None, 3)
        if len(fields) == 4 and fields[0].isdigit() and fields[1].isdigit():
            parents[int(fields[0])] = (int(fields[1]), fields[2], fields[3].strip())
    pid = os.getppid()
    for _ in range(8):
        if pid not in parents:
            break
        ppid, tty, comm = parents[pid]
        # comm is a full path for some processes and a bare name for others.
        if os.path.basename(comm) == "agy":
            return pid, "/dev/" + tty if tty.startswith("tty") else ""
        pid = ppid
    return 0, ""


def write_json(path, data):
    tmp = path.with_name("%s.%d.tmp" % (path.stem, os.getpid()))
    with os.fdopen(os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as fh:
        json.dump(data, fh, ensure_ascii=False)
    os.replace(str(tmp), str(path))


def prune(states, now):
    """Drop records a day old, and those whose agy is gone (agy has no SessionEnd event).

    The app never deletes hook files; it only stops showing them. This hook is their writer, so
    it is the one that clears them, once per new session rather than on every model call.
    """
    for old in states.iterdir():
        if old.suffix not in (".json", ".tmp"):
            continue
        try:
            if old.stat().st_mtime < now - MAX_AGE:
                old.unlink()
                continue
            if old.suffix == ".json":
                pid = count(json.loads(old.read_text()).get("pid"))
                if pid > 0 and not alive(pid):
                    old.unlink()
        except (OSError, ValueError, AttributeError):
            continue  # unreadable or half-gone: the age rule takes it later


def wake(bar):
    # Only a session start or a new turn wakes the app, never the model calls in between, and
    # never after the user chose Quit. open is not waited for: agy is blocked on this hook.
    if (bar / "quit-intent").exists():
        return
    try:
        identity = (bar / "antigravity-identity.env").read_text()
    except OSError:
        return
    bundle_id = re.search(r'^BUNDLE_ID="([a-zA-Z0-9.-]+)"$', identity, re.MULTILINE)
    if bundle_id:
        subprocess.Popen(["/usr/bin/open", "-g", "-b", bundle_id[1]], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def record(p, event):
    # argv names the event; the payload's own name only vetoes a mismatch. agy's per-event
    # contracts do not all list hookEventName, and a missing field must not drop every update.
    if not isinstance(p, dict) or event not in EVENTS or p.get("hookEventName", event) != event:
        return
    sid = p.get("conversationId")
    if not isinstance(sid, str) or not CONVERSATION_ID.fullmatch(sid):
        return
    bar = Path.home() / ".claude/control-bar"
    root = bar / "antigravity"
    states = root / "state.d"
    states.mkdir(mode=0o700, parents=True, exist_ok=True)
    file = states / (sid + ".json")
    turn_start = event == "PreInvocation" and count(p.get("invocationNum")) == 0
    with (root / "events.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = int(time.time())
        if event == "SessionStart":
            prune(states, now)
        try:
            prev = json.loads(file.read_text())
        except (OSError, ValueError):
            prev = {}
        if not isinstance(prev, dict):
            prev = {}
        prev_state = prev.get("state")
        active = prev_state == "thinking" and prev.get("started") is True

        # A late Stop must not rewrite a finished turn: it is accepted only once per turn.
        if event == "Stop" and not active:
            return

        # Carry the agy pid while it lives, so ps does not run on every model call. Measure again
        # on a session start, and when the old process is gone (agy -r continues the conversation
        # in a new one). Without an agy ancestor, look again only at a turn start.
        pid = count(prev.get("pid"))
        tty = text(prev.get("tty"))
        if not prev or event == "SessionStart" or (pid > 0 and not alive(pid)) or (pid == 0 and turn_start):
            pid, tty = agy_process()

        if event == "SessionStart":
            # A repeated start from the same process changes nothing; a new process starts idle.
            if prev and count(prev.get("pid")) == pid:
                wake(bar)
                return
            state, label, started, started_at = "idle", "", False, 0
        elif event == "PreInvocation":
            # Follow-up model calls are the heartbeat of a long turn and keep its start.
            state, label, started = "thinking", "Thinking…", True
            started_at = now if turn_start or not active else count(prev.get("startedAt")) or now
        else:
            abandoned = text(p.get("terminationReason")) in ABANDONED or bool(text(p.get("error")))
            state, label, started, started_at = ("idle", "", True, 0) if abandoned else ("done", "Done", True, 0)

        paths = p.get("workspacePaths")
        cwd = (text(p.get("cwd")) or (text(paths[0]) if isinstance(paths, list) and paths else "")
               or text(prev.get("cwd")))
        term = os.getenv("TERM_PROGRAM") or text(prev.get("term_program"))
        write_json(file, dict(
            provider="antigravity", sessionId=sid, state=state, label=label, started=started, ts=now,
            startedAt=started_at, cwd=cwd, project=os.path.basename(cwd.rstrip("/")),
            model=text(p.get("modelName")) or text(prev.get("model")), pid=pid, tty=tty,
            t3_thread=os.getenv("T3CODE_THREAD_ID") or text(prev.get("t3_thread")),
            term_program=term, term_bundle=os.getenv("__CFBundleIdentifier") or text(prev.get("term_bundle")),
            surface="cli" if term or tty else ""))
    if event == "SessionStart" or turn_start:
        wake(bar)


def main():
    os.umask(0o077)
    event = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        data = sys.stdin.buffer.read(MAX_INPUT + 1)
        if len(data) <= MAX_INPUT:
            record(json.loads(data), event)
        else:
            # An oversized payload is not one this hook handles. Skip it, but drain the rest so
            # agy's write does not fail on a closed pipe.
            while sys.stdin.buffer.read(1 << 20):
                pass
    except Exception as error:  # noqa: BLE001 — any failure must still answer agy normally
        sys.stderr.write("antigravity hook: %s\n" % type(error).__name__)
    # Every event's result type accepts an empty object, and it asks agy for nothing: no injected
    # steps, no termination, no continuation. Anything else on stdout fails its strict parser.
    try:
        sys.stdout.write("{}")
        sys.stdout.flush()
    except Exception:  # noqa: BLE001
        pass


if __name__ == "__main__":
    main()
    sys.exit(0)
