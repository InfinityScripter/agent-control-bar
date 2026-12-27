# Troubleshooting

**No icon by the clock?** Run `pgrep -x ClaudeControlBar` in Terminal before changing any settings.

- **No output.** Open the copy in Applications. An idle app can quit when it has no sessions or accounts to monitor. A new session hook can launch it again.
- **A process ID.** The app is running. Open it once more, from Finder or Spotlight, to get the panel without the icon. Then check your menu bar manager and make room by the clock. The icon can be off-screen even when the process is healthy.
- **The panel opens but a project is missing.** Check [the agent’s setup](README.md#connect-an-agent), **Settings › Panel › Sessions** and the subscriptions you selected in **Services**. Clear any Live search, start a new session and send a prompt.

On first launch the app stays open for at least five minutes. To keep it running between sessions, enable **Settings › Menu Bar › Keep in menu bar when idle**. In either case, [background checks](PRIVACY.md#network) can contact your account providers and start configured MCP servers. Choose **Quit** in the panel to stop checks.

To measure the icon’s position, quit the running copy first and run the installed binary in diagnostic mode.

```bash
CONTROL_BAR_DIAGNOSE=1 "/Applications/Agent Control Bar.app/Contents/MacOS/ClaudeControlBar"
```

It compares the icon’s position with the screen bounds. One example from a full menu bar is `item window=(-1110.0, 1410.0, …) screen=(0, 0, 2560, 1440)` —
the item exists, is visible, and sits at x = −1110.

A percentage or clock can take as much space as a pair of limit bars. Try hiding one of them or Command-dragging menu bar items to rearrange them.

**Installing from the disk image?** Move the app to `/Applications` or `~/Applications` and open that copy once. Running directly from the DMG or a build directory skips automatic hook installation. On later launches the installed app checks its hooks and repairs them if needed.

**Was Claude Code already running when you installed the app?** Send a prompt or wait for the next tool call. If the session still does not appear, start a new `claude` session.

**Using Chat or Cowork in the Claude desktop app?** These modes do not send Claude Code hooks. To see the Claude icon react to a prompt, use **Code** in the desktop app or run `claude` in a terminal. The other agents report their own activity.

**Icon stuck on "thinking" in the terminal after you interrupted?** If you press Esc or Ctrl+C during the early thinking phase, before any output has streamed, Claude Code doesn't emit a signal for the app to catch, so the icon can sit on thinking until it times out (about 15 minutes). Sending any new prompt clears it right away. This one is terminal only, and it's an upstream Claude Code quirk, covered under [Known issues](#known-issues) below.

**Icon disappeared weeks ago and never came back?** If you installed Node via Homebrew, versions before 0.4.2 wrote a version-specific Node path into the hooks, and a `brew upgrade node` broke them silently. Fixed in 0.4.2: update the app and launch it once, and the hooks repair themselves.

**Status line stopped showing limits after an update or a rename?** The limits capture wraps your
`statusLine` command with a script that lives next to the app, and that path moves: the plugin
path carries the version, and the app bundle was renamed to Agent Control Bar. Claude Code says
nothing when a `statusLine` command points at a file that is gone — the line just stops. Every
launch of an installed copy repairs this by itself: if the command in
`~/.claude/settings.json` is the one the app wrote and its file no longer exists, the path is
re-pointed to the live wrapper (a dated `settings.json.bak-control-bar-…` backup is taken first;
your own inner command and the other `statusLine` fields stay). Start a new Claude Code session
to see it. To check, or to repair by hand:

```bash
/usr/bin/python3 "/Applications/Agent Control Bar.app/Contents/Resources/scripts/mcpbar.py" statusline --heal
```

It answers `statusLine wrapper is alive`, `… re-pointed to <path>`, or `capture off` when the
status line is not this app's. Installed as a plugin, the script lives inside the plugin: its
path is the `script` entry of `~/.claude/control-bar/paths.json`.

**No data — not signed in, or *Limits poll failed*?** The Claude figures come from Anthropic's
usage endpoint with the OAuth token Claude Code keeps in the Keychain. When that token is gone —
you signed out of Claude Code, or logged in with `setup-token`, which lacks the scope the
endpoint wants — the poll gets nothing, and the panel says so in a block above the limits strip
instead of letting yesterday's numbers look fresh. Sign in again in a terminal (`claude auth
login`) and the block clears on the next poll: within five minutes, or when you open the panel
after a minute. *Limits poll failed: HTTPError* (or `URLError`, `timeout`) is the network or the
endpoint, not the login; it retries on the same schedule. Settings → Limits & Keys → Claude limits shows the
same outcome as a **Last poll** line. The raw record is
`~/.claude/control-bar/limits-status.json`; no line there at all means the backend predates it.

**Icon stuck on "thinking" in the desktop app?** If a session hits your usage limit mid-turn, Claude Code fires no hook to close it out, so the icon keeps thinking until it times out (about 15 minutes). To clear it right away, click the icon in the menu bar and press **Quit**.

**Sessions tab says *Session hooks aren't installed* or *Session hooks can't run*?** Every row comes from files the hooks write, so the app checks them itself: at launch, every few minutes while something is wrong, and when you open the panel on an empty Sessions tab. The line under the warning is the cause, taken from whatever failed:
- `… does not start: Library not loaded: libllhttp.9.3.dylib` (or another library): Homebrew upgraded something node was built against. `brew upgrade node` fixes it; the warning clears on the app's next look, or press **Try again**.
- `install.js failed: settings.json does not parse …`: fix the JSON in `~/.claude/settings.json`.
- *can't run* means the hooks are written, but the node their commands call is broken. They put `/opt/homebrew/bin` and `/usr/local/bin` first on their PATH, so a broken node there fails every hook even when another node on the machine works.

The same status, with the cause selectable for copying, is in Settings → Agents → Claude Code. Installed as a plugin, the session-start script also skips a node that does not start when it removes the app's duplicate hooks, and writes which one and why to `~/.claude/control-bar/problems.log` (`skipped node that does not start: …`).

**Codex sessions don’t show up?** Open **Settings › Agents › Codex** and check the hook status. If the app hasn’t detected Codex, start Codex once and reopen Settings.

1. Choose **Show file** and inspect the entries for `~/.claude/control-bar/update.js` and `lifecycle.js` in `~/.codex/hooks.json`. These scripts read session metadata, token counts and the number of uncommitted changes. [What the hooks do](README.md#connect-an-agent).
2. If you trust those commands, choose **Approve** in the app or review them in Codex. Start a new Codex session and send a prompt.
3. If the hooks are missing, the reinstall button in **Settings › Agents › Repair session hooks** installs them and also requests approval in Codex. An automatic check at launch never grants approval.

Changing a hook command can require a new approval. Codex MCP servers can appear even before you grant it.

Check what the app sees with `/usr/bin/python3 "/Applications/Agent Control Bar.app/Contents/Resources/scripts/mcpbar.py" doctor` — it prints the newest Codex session file it found, how many Codex MCP servers it knows about, and how many of our hooks Codex has not been told to trust.

**Seeing 2 icons?** The desktop app shows its own menu bar icon (the quick-screenshot one). To avoid two icons sitting side by side, open Claude's **Settings → General** and turn that built-in menu bar item off.

**MCP checks fail with `EPERM`, or you declined "access files on a network volume"?** Both are
the same story. macOS counts FUSE mounts (arc, sshfs, some Docker setups) as network volumes, so
when a Claude Code session lives on one, the health check needs the "files on a network volume"
permission to look at that project's servers. The system asks exactly once — decline it and every
later check fails with `EPERM`, and macOS never asks again on its own. The panel now says this
under the failed check and offers both ways out:

- **Grant access to network volumes…** opens System Settings → Privacy & Security → Files &
  Folders — enable Agent Control Bar there; or
- copy the **Ask again** command (`tccutil reset SystemPolicyNetworkVolumes <bundle id>`), run it
  in a terminal, and the original permission dialog returns on the next check.

---

## Knobs and diagnostics

None of these have a UI; they exist for someone who wants a different number.

- `~/.claude/control-bar/uiconfig.json` — panel layout, read on every open, no rebuild needed. Set `boxWidth` to a positive number in points. The default is 300. Values below 280 are raised to 280 and the panel always fits within the visible screen width with an 8 pt margin on each side. Missing, invalid and nonpositive values use the default. The row-geometry keys (`nameMax`, `pillInset`, `timerGap`) described the old hand-laid-out menu row and do nothing now — the panel lays its rows out and truncates by pixel. Example: `{"boxWidth": 340}`.
- `defaults write io.github.infinityscripter.claude-control-bar hideIdleAfter -int 1800` — how long, in seconds, a resting session stays in the panel (default 900; 0 keeps every row). Render-only: the session itself is tracked by its process, and the most recent one is always shown.
- Environment variables for the hooks and the backend: `CONTROL_BAR_DEBUG=1` logs every hook event to `control-bar/hooks.log` (capped and rotated, see [PRIVACY.md](PRIVACY.md)); `CONTROL_BAR_TTL` (seconds, default 600) is how old the MCP picture may be before `/mcp-health` re-checks; `CONTROL_BAR_LANG=en` or `ru` picks the language of that report.
- Diagnostic modes of the binary: `CONTROL_BAR_DIAGNOSE=1` (above), `CONTROL_BAR_DIAGNOSE=menu` opens the panel by itself so it can be screenshotted, `CONTROL_BAR_DIAGNOSE=toggle` replays what a click on the icon does to an open panel and prints whether it closed (the icon cannot be clicked at all when the menu bar has parked it off-screen, which is where that bug hides), and `CONTROL_BAR_DUMP_MENU=1` prints the panel as text and quits — near enough what VoiceOver would read. `CONTROL_BAR_DIAGNOSE=usage` opens the Usage window by itself. `CONTROL_BAR_RENDER_USAGE=<output folder>` together with `CONTROL_BAR_RENDER_FIXTURES=<a folder shaped like ~/.claude/control-bar>` draws the Usage window into PNG files from that folder and quits, without starting the app, the network or the Keychain (the other switches are listed at the top of `Sources/UsageRender.swift`). `CONTROL_BAR_UPDATE_NOW=1` runs the one-click update at launch without the panel (the update path can be rehearsed against a local HTTP server by seeding `latestVersion` and `latestAsset` in the app's defaults; the seeded asset needs its `sha256`, and once `UpdateFeed.signingKey` is set, a `signature` URL serving the image's `.sig`).

---

## Known issues

**Interrupting during the reasoning phase (CLI only) can freeze the icon on "thinking".** If you hit Ctrl+C while a turn is still in the extended-thinking phase, before any answer text has streamed, Claude Code writes nothing to the transcript and fires no hook, so there's no signal for the app to react to. The session sits on "thinking" until the 15-minute cap.
- Clears instantly if you type a new prompt in that session or close the terminal.
- Interrupting *after* answer text starts streaming recovers normally, within a poll.
- The desktop app is unaffected. Root cause is upstream in Claude Code, not fixable from here.

**Clicking a session raises the app but leaves the wrong tab selected.** For Terminal and iTerm, enable **Settings › Agents › Open the exact terminal tab** and allow Automation when macOS asks. Other terminals can only be brought to the front. Desktop and T3 Code sessions can open a specific chat when the app has a supported link.

**Cursor sessions are missing or unexpected.** Check **Settings › Agents › Cursor › Editor and terminal sessions** for local Cursor hooks. **Sessions in local T3 Code** is a separate switch. A local editor row brings Cursor forward. A T3 Code row can open the corresponding thread. Tracking sessions does not require the API key used for Cursor subscription limits.

## Report a problem

Choose **Settings › About & Updates › Report a problem**, or [open the form](https://github.com/InfinityScripter/agent-control-bar/issues/new?template=bug_report.yml). Remove personal paths, project names and keys from anything you paste.

---
Back to the [README](README.md).
