# Connect your own agent

Any agent, plugin or script that can run a command when something happens can put its sessions in
Agent Control Bar. Run the app's two hook scripts with your agent's name. There is nothing to
register and no new release to wait for.

You need Node.js and Agent Control Bar newer than 0.35.0 (older versions take your sessions for
Claude Code’s), installed in Applications and opened once: it puts the scripts here.

```
~/.claude/control-bar/lifecycle.js
~/.claude/control-bar/update.js
```

Use the full path. Run them with `node`, and send one JSON object to standard input.

## Name

`--provider <name>` takes 1 to 32 lowercase Latin letters, digits and hyphens. `claude`, `cursor`,
`antigravity`, `grok`, `usage`, `tcc-backup`, `quit-intent`, `self-heal-probed` and `statusline-inner-command` are taken,
and `codex` belongs to Codex. The name is what the panel and the banner show. `opencode` is shown as
**OpenCode**.

## Commands

| When your agent | Command | The row reads |
| --- | --- | --- |
| Starts a session | `node lifecycle.js start --provider demo` | Idle |
| Gets a message from the user | `node update.js prompt --provider demo` | Working |
| Starts a tool | `node update.js pre --provider demo` | Working |
| Finishes a tool | `node update.js post --provider demo` | Working |
| Waits for an answer or a permission | `node update.js permreq --provider demo` | Needs you |
| Gets that answer | `node update.js post --provider demo` | Working |
| Ends its turn | `node update.js stop --provider demo` | Done |
| Ends the session | `node lifecycle.js end --provider demo` | The row is gone |

Always send `post` after the user answers, otherwise the row stays in **Needs you**. Send the events
of one session one after another: the last one wins.

## Fields

| Field | Needed | What it does |
| --- | --- | --- |
| `session_id` | Yes | A string that tells your sessions apart. Characters other than letters, digits, `_`, `.` and `-` are dropped, and the first 64 are used. |
| `cwd` | No | The working folder, up to 1024 characters. Its name, up to 80 characters, and its git branch label the row. |
| `tool_name` | No | The tool that runs, sent with `pre`. Claude Code's names such as `Bash`, `Edit` and `Read` get their own words in the menu bar, any other reads **Using tool**. |
| `pid` | No | The number of your agent's process. Send it with every event. |

A call with a taken or malformed name, or without `session_id`, writes nothing and exits 0. Other
fields are ignored.

Give `pid` whenever you can: the row leaves as soon as that process exits. Do not send the pid of a
shell that only runs the hook. Without `pid` the row stays while the session is active.

## Times

- A row with no new event turns Idle: after 15 minutes of thinking, 60 minutes of a tool or
  30 minutes of waiting.
- A session idle for 15 minutes is folded away. Without `pid` it is removed from the list, and its
  next event brings it back.
- A new agent shows up within 5 seconds.
- The app reads up to 16 agents and the 100 newest session files of each.
- A file your agent never ended is deleted at a later `start` of the same agent: once its process is
  gone, or after an hour of silence when there is no `pid`. While the app runs, it also waits for an
  hour of silence. Nothing else deletes these files, so an agent that sends no `start` keeps them all.

`start` also opens the app, even after Quit. Once you uninstall the app, the two scripts stay and do
nothing, so your agent’s calls go on without errors until you remove them. A click on a row brings forward the terminal or app your agent runs in,
when the hook can tell which one that is.

## Where it shows

Your sessions follow **Settings › Services › Other services**. The same switch covers Claude Code and
Codex sessions that run on other services. Hiding Claude does not hide your agent. In the menu bar
all such agents share one icon, shown while one of them works or waits.

For OpenCode there is a [ready plugin](integrations/opencode.md). Its session rows follow **Other
services**; the OpenCode Go limits still follow their own switch and key.

## Try it

Save this as `demo-agent.sh` and run `sh demo-agent.sh`. A `demo` session goes through every state
in half a minute.

```sh
# demo-agent.sh
bar="$HOME/.claude/control-bar"
send() { # script, event
  printf '{"session_id":"demo-1","cwd":"%s","tool_name":"Bash","pid":%d}' "$PWD" "$$" |
    PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" node "$bar/$1.js" "$2" --provider demo
}
send lifecycle start
send update prompt
sleep 5   # Working
send update pre
sleep 5   # Running command
send update post
send update permreq
sleep 10  # Needs you
send update post
send update stop
sleep 10  # Done
send lifecycle end
```

In your own integration, build the JSON with a JSON encoder: a folder name with a quote would break
the `printf` above.
