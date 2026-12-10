<img src="assets/AppIcon.png" alt="" width="80" height="80">

# Agent Control Bar

**English** · [Русский](README.ru.md)

Keep an eye on Claude Code, Codex, Cursor, and Antigravity from the macOS menu bar. Click the icon by the clock to see which agents are working, which conversations need an answer, and how much of your subscription is left.

[Install](#install) · [Connect an agent](#connect-an-agent) · [Working count](#working-count-in-the-menu-bar) · [Usage limits](#usage-limits) · [Missing icon](#if-the-icon-is-missing)

<img src="docs/screenshots/sessions.png" alt="Sessions panel. Claude Code needs an answer while Cursor works on Search filters and Codex works on Checkout tests." width="330">

Here Claude Code needs an answer while Cursor works on search filters and Codex works on checkout tests. The screenshots use demo data from a source build. See the release notes for the features in each DMG.

## Install

You need macOS 13 or later, Node.js, the system `/usr/bin/python3`, and at least one of the three agents. Choose one installation method. If both are installed, the plugin manages the hooks.

**Standalone app.** Download `claude-control-bar.dmg` from the [latest release](https://github.com/InfinityScripter/agent-control-bar/releases/latest), drag Agent Control Bar into Applications, and open it once. This works without Claude Code. Release builds are not notarized. If macOS blocks the first launch, open **System Settings › Privacy & Security** and choose **Open Anyway**.

**Claude Code plugin.** Install Xcode Command Line Tools with `xcode-select --install` if needed. Run these commands one at a time inside Claude Code:

```text
/plugin marketplace add InfinityScripter/agent-control-bar
/plugin install claude-control-bar
```

Start a new Claude Code session. The first build can take a few minutes. The plugin identifier and the DMG filename still use `claude-control-bar`.

## Connect an agent

| Agent | After installation |
| --- | --- |
| Claude Code | Start a new session and send a prompt. An existing session can also appear on its next prompt or tool call. |
| Codex | Click **Approve** in **Settings › General › Codex**, then send a prompt in a new session. **Show file** reveals the app's commands in `~/.codex/hooks.json`. The installer preserves other hooks. |
| Cursor | Turn on **Editor and terminal sessions** in **Settings › General › Cursor**, then send a prompt from the editor or terminal. To include Cursor threads from local T3 Code, turn on **Sessions in local T3 Code** separately. |
| Antigravity | To follow Antigravity threads from local T3 Code, turn on **Sessions in local T3 Code** in **Settings › General › Antigravity**. For the `agy` terminal command, turn on the experimental **Terminal sessions (agy)** switch in the same section, restart any running `agy`, and send a prompt. The switch adds one named hook to `~/.gemini/config/hooks.json` and keeps the other hooks in that file. |

Click the menu bar icon to open the panel. Choose **Settings** in the footer or press ⌘, to open preferences. In **Settings › General › Subscriptions and services**, choose among Claude Code (Anthropic), Codex (OpenAI), Cursor, Antigravity (Google), and other model services. For example, select just Codex and Cursor to follow their sessions in the menu bar and panel. If you also select Z.ai, a Claude Code session using Z.ai appears while it is open. The app can quit when no sessions or agent processes are active and no monitoring is needed. A new session hook starts it again.

**Settings › About › Install hooks again** repairs the installation and asks Codex to approve this app’s hooks.

<details>
<summary>What the Codex hooks do</summary>

The hooks run two local scripts, `~/.claude/control-bar/update.js` and `lifecycle.js`, on session start/end, prompts, tool calls, permission requests, stop and interrupt events.

| Action | Scope |
| --- | --- |
| Read | The hook payload and the head/tail of that session's rollout file for its surface and token counts. |
| Write | Small state files and diagnostic markers under `~/.claude/control-bar/codex/`. |
| Run | `git status --porcelain` for the uncommitted-file count, `pgrep` to check the app, and `open -g -b …` to start it. |
| Send | No network requests. The scripts use Node's built-in modules, without npm dependencies. |

More on local files and permissions: [PRIVACY.md](PRIVACY.md).

</details>

## Working count in the menu bar

Choose **Working session count** in **Settings › General › Menu bar › Appearance**. The number in the dashed ring counts sessions currently thinking or running tools across the agents and model services you show. When nothing is working, the ring becomes solid and shows 0. Open **Sessions › Needs you** to find conversations waiting for an answer.

<img src="docs/screenshots/menu-bar.png" alt="A dashed ring with the number 2 for the working Cursor and Codex sessions." width="40">

**Agent icons** shows each selected agent separately, with an optional turn timer. **Icon only** leaves a single button in the menu bar. Click it to see the same selection in the panel.

## Read and open sessions

In **Sessions › Live**, **Needs you** lists unanswered questions and permission requests. **Working** lists agents thinking or using tools. **Idle** holds the remaining sessions. The timer measures the current turn. Expand a row to see its model, branch, and context usage when available.

Click a row to return to its terminal or editor. Cursor threads from T3 Code open in their own thread. Local Cursor editor sessions bring the editor forward. A Codex desktop session opens its conversation when a thread link is available. For Terminal or iTerm, enable **Exact terminal focus** in General to select the original tab. macOS will ask for Automation permission.

**Remove from list** hides a session and its attention signal across app restarts. The chat keeps running and reappears on its next hook event.

<details>
<summary>Find a recent Claude Code or Codex chat</summary>

Choose **Claude** or **Codex** beside **Live** to search up to 50 recent local chats by title, project, branch, client, or ID. Chats already shown in Live are omitted. Use the terminal button to copy a resume command with the original directory. For supported chats, the open button takes you straight to the conversation.

Claude history comes from local transcripts and excludes SDK automation and subagents. Codex history requires Codex 0.168 or later. Opening a saved Codex chat in ChatGPT requires the desktop app and the default local Codex profile.

</details>

## Usage limits

The panel shows each available Claude or Codex window as one row: what is left, a bar, an arrow for your spending pace and the time to reset. The solid part of a bar is what you can still use. The hatched part returns at reset. A tick marks where the balance would be at an even spending pace. A bar turns amber at 20% left and red at 10%. Each provider's rows sit under a header with its plan and the age of the figures; hover over a row for the reset as a clock time. Codex may report separate ordinary and reserve pools. When the account reports them, Claude's weekly limits for individual models, its monthly spend and Codex's monthly credit limit get rows too, up to four per provider.

To add **Cursor subscription**, open **Settings › General › Connected accounts**, click **Set key…** beside Cursor, and enter your personal Cursor API key. The key stays in macOS Keychain. Each reported allowance gets a row beside the other providers' limits, with the percentage left and the time until the billing cycle ends. When Cursor reports both its Cursor models and other models allowances, the combined Overall figure is hidden. When Cursor provides the start and end dates of the current billing cycle, a tick on each bar shows how much of that time is left. You can track Cursor sessions without this key.

<img src="docs/screenshots/limits.png" alt="Cursor's two allowances as rows: 84% left for Cursor models and 47% for other models. The tick on each bar shows 37% of the billing cycle left." width="330">

<details>
<summary>Data sources and resets</summary>

Claude reads 5-hour and 7-day windows through Anthropic using Claude Code's sign-in. Some plans also report a separate Fable weekly limit. A failed poll shows the age of the last reading. If signed out, choose **Sign in to Claude Code** in the panel. **Limits via Anthropic API** in General controls these requests.

Codex uses its own sign-in to read account limits. If that request fails, the panel uses the latest usable snapshot in local session files and shows its age. The menu bar prefers the ordinary pool and identifies a reserve fallback in its tooltip. Turn off **Codex limits** in General to stop both reads.

Antigravity limits come from `agy usage`, run every 15 minutes with agy's own sign-in once you turn on **Antigravity limits** in **Settings › General › Antigravity** (off by default).

Grok's plan limit comes from `grok usage --json`, with Grok Build's own sign-in. When grok is signed in through Cursor, the plan's two pools, Cursor models and Other models, come from Cursor, asked with that sign-in's token, read-only. OpenCode Go's session, weekly and monthly limits come from `opencode.ai`, asked with the API key OpenCode stores on this Mac, read-only. Both are on by default and run only when the app finds grok, or OpenCode's data: every 15 minutes, and when you open the panel if the last check is over 5 minutes old. If Grok has no plan limit for your sign-in, or you have no OpenCode Go subscription, nothing is drawn for it and the check backs off to every 6 hours. Turn them off with **Grok limits** and **OpenCode Go limits** in **Settings › General**. [PRIVACY.md](PRIVACY.md) describes the request and the key.

The panel and the **Limits** tab of the Usage window show the same figures for every provider: Claude, Codex, Antigravity, Cursor, Grok and OpenCode Go. Cost and Tokens cover Claude and Codex, whose local session data the app reads.

Use **Settings › Appearance › Limits strip** to show all providers together or switch between them. The optional **Reset odds** card uses whenreset.app's estimates. Turn off **Limit reset odds** in General to hide the card and stop those requests.

**Connected accounts** also supports [DeepSeek balances](https://api-docs.deepseek.com/api/get-user-balance/) and [Z.ai plan quotas](https://docs.z.ai/devpack/extension/usage-query-plugin). To hide a service and pause its account checks, turn it off under **Subscriptions and services**. Use **Remove key** to disconnect it.

</details>

## Token usage and cost

Click **Usage** in the footer or press ⌘U. Under **Cost** or **Tokens**, choose a model and a period of 24 hours, 7, 30, or 90 days. The cost estimate uses public API prices and can differ from your bill. Choose **Model prices** to supply your own rates.

The app counts Claude Code and Codex tokens from session files on your Mac. To include older compressed Codex sessions, use Node.js 22.15 or later, or install zstd with `brew install zstd`. The window tells you if it had to skip those files.

The **Limits** tab shows Claude and Codex windows. Click a bar to see its reset time. If your account has banked reset credits, **Use reset** spends one after confirmation. Redemption is irreversible and has only been tested against test servers. The Usage window is based on [T3 Code](https://github.com/pingdotgg/t3code).

## Switch MCP servers and tools

The **MCP** tab groups servers by Claude Code and Codex. Expand a server to switch individual tools on or off. Start a new agent session to pick up the changed tool list.

**Check MCP now** (⌘R) checks the configured servers and refreshes the tool counts. This can contact remote servers. Turn off **Codex MCP servers** in General if discovery is slow. With macOS notifications enabled, the app tells you when a server goes down or comes back.

## Icons, pets and sounds

Pick Claude's icon in **Settings › Appearance › Menu bar icon**: Crab Walking, Claude Spark, the Claude Code spinner or a pet. **Color** offers Orange or System; pets keep their own colors. The separate **Session rows** chooser controls Claude's row icons. **Codex icon and session rows** chooses the companion for both Codex's menu bar block and its rows. **None** restores the plain row indicators.

The default crab counts working sessions: it sleeps at zero, has a cigar at one, walks at two or three, sweats at four or five, and catches fire at six or more. Idle sessions do not count. When a session needs you, it holds up a question-mark sign. Pets show three states: resting, working and waiting.

Clawd, the crab, comes with the app. The chooser also finds pets in `~/.codex/pets` and companions bundled with Codex or ChatGPT desktop apps. Reopen Settings after adding a pet; no restart is needed. If selected artwork disappears, Claude's menu bar icon falls back to the crab and Codex's to its glyph; the selection is kept.

[Watch the agent icons in action](https://github.com/user-attachments/assets/f44cc709-94be-40b7-88b3-2d2d4231e837).

<details>
<summary>Crab animation previews</summary>

These GIFs use the app's animation frames and timing.

| Sleeping | One working session | Two or three |
| :---: | :---: | :---: |
| ![Sleeping crab](assets/crab-moods/sleeping.gif) | ![Crab with a cigar](assets/crab-moods/cigar.gif) | ![Walking crab](assets/crab-moods/walking.gif) |
| Four or five | Six or more | Needs you |
| ![Sweating crab](assets/crab-moods/overheated.gif) | ![Crab on fire](assets/crab-moods/on-fire.gif) | ![Crab waiting for permission](assets/crab-moods/permission.gif) |

</details>

<details>
<summary>Companion previews and custom pets</summary>

These previews show a selection of Codex companions. Each cycles through resting, working and waiting.

| Codex | BSOD | Dewey |
| :---: | :---: | :---: |
| ![Codex companion](assets/codex-pets/codex.gif) | ![BSOD companion](assets/codex-pets/bsod.gif) | ![Dewey companion](assets/codex-pets/dewey.gif) |
| Fireball | Hoots | Null Signal |
| ![Fireball companion](assets/codex-pets/fireball.gif) | ![Hoots companion](assets/codex-pets/hoots.gif) | ![Null Signal companion](assets/codex-pets/null-signal.gif) |
| Rocky | Seedy | Stacky |
| ![Rocky companion](assets/codex-pets/rocky.gif) | ![Seedy companion](assets/codex-pets/seedy.gif) | ![Stacky companion](assets/codex-pets/stacky.gif) |

Community galleries: [awesome-codex-pets](https://github.com/BeiXiao/awesome-codex-pets) and [petdex](https://petdex.dev).

For a custom pet, put `pet.json` and a transparent PNG or WebP sprite sheet in `~/.codex/pets/<name>/`. Cells are 192 × 208, with eight columns. Accepted sheet sizes are 1536 × 1872 (nine rows) and 1536 × 2288 (eleven rows); other sizes are skipped. Rows describe idle, right/left movement, waving, jumping, failure, waiting, working and review. [tools/pet-sheet](tools/pet-sheet) builds Clawd's sheet as an example.

</details>

**Motion** controls panel transitions and session-row pets. Off stops those animations, Subtle (default) animates controls, and Expressive adds row entrances. macOS Reduce Motion limits movement and leaves panel pets still. Menu-bar status animations keep running; panel pets animate only while the panel is open.

In **Sounds › When a turn finishes**, choose a chime after every turn or only after turns longer than 1, 5 or 15 minutes; it is off by default. **When Claude needs you** controls the attention sound for the selected agents. That sound stays quiet when the session's terminal or app is already in front. Choose Off, Tink, Purr, Ping, Glass, Hero or Submarine; selecting a sound plays a preview.

## Privacy

Session history, project paths, and token calculations stay on your Mac. The app contacts GitHub and Homebrew for updates and reads LiteLLM's public model prices. Depending on the checks you enable, it can also contact your subscription providers, whenreset.app, and your MCP servers.

By default, the app sends its version, macOS major version, CPU architecture, and installation method to the developer. The first ping runs after 24 hours and subsequent pings run at most once a day. They contain no device identifier. Turn off **Settings › General › Anonymous usage ping** or set the `CONTROL_BAR_NO_ANALYTICS` environment variable to disable them. [Network requests, local files, and permissions](PRIVACY.md).

## Updates and Claude Code commands

Plugin installs update through Claude Code. For a DMG install, click the panel's **Update available** card, read the release notes, then choose **Download and install**. The app verifies the download's GitHub SHA-256 digest before replacing itself and restarting. **Settings › About › Check now** checks manually. Release history is in [CHANGELOG.md](CHANGELOG.md).

The plugin adds these commands inside Claude Code:

- `/mcp-health` prints server health, tool counts, disabled tools, session context and limits.
- `/limits-capture install|uninstall|status` optionally wraps your `statusLine` command to read the limits Claude Code supplies. `uninstall` restores the previous command.

## Uninstall

**Claude Code plugin.** Run `/plugin uninstall claude-control-bar` in Claude Code. Then run the bundled uninstaller in Terminal to remove the app’s remaining hooks:

```bash
node "$HOME/Applications/Agent Control Bar.app/Contents/Resources/uninstall.js"
```

**Standalone app.** Run the same uninstaller from the copy in Applications:

```bash
node "/Applications/Agent Control Bar.app/Contents/Resources/uninstall.js"
```

Then move the app to the Trash. Adjust the path if you installed it elsewhere or your copy still uses the name `Claude Control Bar.app`. The script preserves other hooks and restores your previous `statusLine` command when possible. It does not delete the app or its data folder, `~/.claude/control-bar/`.

## If the icon is missing

Run `pgrep -x ClaudeControlBar`. A PID means the app is running; check whether other menu bar items leave it enough room. No output means it is not running: start a new session and check `~/.claude/control-bar/problems.log`. For Codex, also check hook approval in General.

More fixes, layout controls and diagnostics: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

## Credits and license

Agent Control Bar grew out of [claude-status-bar](https://github.com/m1ckc3s/claude-status-bar) by Mick Cesanek and [claude-mcp-bar](https://github.com/InfinityScripter/claude-mcp-bar). See [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md) for contributors.

Released under the [MIT license](LICENSE). This is an unofficial project, unaffiliated with Anthropic or OpenAI. "Claude" is a trademark of Anthropic.
