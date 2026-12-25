# OpenCode

A small [plugin](../../integrations/opencode/agent-control-bar.js) puts your OpenCode 2 sessions in
Agent Control Bar. It is built on [the hooks any agent can use](../integrations.md), so you need
Node.js and Agent Control Bar newer than 0.35.0, installed in Applications and opened once.

## Set up

```sh
mkdir -p ~/.config/opencode/plugins
curl -fsSL https://raw.githubusercontent.com/InfinityScripter/agent-control-bar/main/integrations/opencode/agent-control-bar.js \
  -o ~/.config/opencode/plugins/agent-control-bar.js
opencode service restart
```

The restart stops what OpenCode is doing now, so do it between turns. To turn the plugin off, delete
the file and restart again.

## What you see

One row per session, named after its folder:

| In OpenCode | The row reads |
| --- | --- |
| A turn runs | Working |
| It asks for a permission or asks you a question, a subagent included | Needs you |
| The turn ends, fails or is interrupted | Done |
| You delete the session | The row is gone |

A new session opens the app, even after Quit, as a Claude Code session does. The rows follow
**Settings › Services › Other services**. A row also leaves when OpenCode's server
exits.

## Inside T3 Code

Turn on **Settings › Agents › OpenCode › Sessions in local T3 Code**, off by default: the app then
reads OpenCode's chats from the running T3 server, with their titles. It needs no plugin. With the
plugin installed too, a chat is still one row.

## Limits

- A subagent has no row of its own. One left to work in the background after its turn does not keep
  the row Working.
- A click on a row brings forward the terminal OpenCode's background server was started from, which
  may not be the one you work in.
- A one-off run with a private server, such as `opencode run --standalone`, can exit before its last
  report. Its row just leaves.

## What was tested

OpenCode 2.5.1 on macOS, with a stand-in model on this machine in place of a real one: a turn, a
permission, a question, a subagent's permission and a deleted session, with the plugin in a
project's `.opencode/plugins`; one turn through the background server with the plugin in the global
folder. The session files were checked, not the app's panel.

The T3 Code switch was checked on a test database. Not tested: a real model, the interactive
terminal app, a live OpenCode chat in T3 Code, and OpenCode 1.x, whose plugins work differently.
