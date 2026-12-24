<p align="center">
  <img src="assets/AppIcon.png" alt="" width="68" height="68">
</p>
<h1 align="center">Agent Control Bar</h1>
<p align="center">
  <strong>See which coding agent needs you. Jump back from the Mac menu bar.</strong><br>
  Claude Code · Codex · Cursor · Antigravity
</p>
<p align="center">
  <a href="https://github.com/InfinityScripter/agent-control-bar/releases/latest/download/claude-control-bar.dmg"><strong>Download for macOS ↓</strong></a> ·
  <a href="#install">Install</a> ·
  <a href="#connect-an-agent">Connect an agent</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="README.ru.md">Русский</a>
</p>
<p align="center">macOS 13+ · Apple silicon and Intel · <a href="LICENSE">MITNC-1.0, upstream code MIT</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/overview-dark.png">
    <img src="docs/screenshots/overview.png" width="700" alt="Two views of the menu. Claude needs an answer on Release notes, Codex is running tests and Cursor is working. Codex has 19% of its five-hour allowance left.">
  </picture>
</p>

Claude is waiting for permission. Codex is running tests. Cursor is still working. Click **Release notes** to get back to the request, or check [your remaining allowance](#usage-limits) before starting another job.

The screenshots use sample data. [See Live search in action](#find-a-live-session) or [read the release notes](https://github.com/InfinityScripter/agent-control-bar/releases/latest).

## Install

You need **Node.js**, **Python 3** at `/usr/bin/python3` and one supported agent. If the Mac needs Command Line Tools for Python, run `xcode-select --install` in Terminal. Claude Code is optional for the standalone app.

1. [Download the DMG](https://github.com/InfinityScripter/agent-control-bar/releases/latest/download/claude-control-bar.dmg). Drag **Agent Control Bar** to **Applications**.
2. Open it **from Applications** so it can set up session hooks. The panel opens once by itself under its icon by the clock. The app usually has no Dock icon.
3. [Connect your agent](#connect-an-agent), start a new chat and send a prompt. Click the menu bar icon and open **Sessions › Live**.

### Gatekeeper

The current release does not have Apple notarization. If macOS blocks it, check the source and compare `shasum -a 256 ~/Downloads/claude-control-bar.dmg` with the digest on the [release page](https://github.com/InfinityScripter/agent-control-bar/releases/latest). If you trust the file, open the app once and let macOS refuse it. Then go to **System Settings › Privacy & Security**, scroll down to **Security** and click **Open Anyway**. See also [Apple’s instructions for opening a downloaded app](https://support.apple.com/en-us/102445).

<details>
<summary>Install as a Claude Code plugin</summary>

The plugin builds the app on your Mac. Install the Xcode Command Line Tools, then run each command separately in Claude Code.

```text
/plugin marketplace add InfinityScripter/agent-control-bar
/plugin install claude-control-bar
```

Open a new Claude Code session. The first build can take a few minutes. Pick one install method. If both are present the plugin manages Claude Code hooks. The plugin identifier and DMG filename still use `claude-control-bar`.

</details>

## Connect an agent

Open **Settings › Agents** from the panel. **Agents** connects the apps on your Mac. **Services** controls which subscriptions appear. An agent the app doesn’t find on this Mac, Claude Code included, stays out until the app finds it or you turn it on there. For example, to see a Claude Code session running on Z.ai, select Z.ai in **Services**.

| Agent | How to get the first row in Live |
| --- | --- |
| **Claude Code** | Start a new session and send a prompt. An existing session can also appear on its next prompt or tool call. |
| **Codex** | Under **Codex**, use **Show file** to inspect this app’s commands in `~/.codex/hooks.json`. If you trust them, click **Approve** and send a prompt in a new session. |
| **Cursor** | Under **Cursor**, turn on **Editor and terminal sessions**. Send a prompt. For T3 Code, enable **Sessions in local T3 Code** separately. A Cursor API key is only needed for [subscription limits](#usage-limits). |
| **Antigravity** | Under **Antigravity**, enable **Sessions in local T3 Code** or the experimental **Terminal sessions (agy)**. For the terminal, restart `agy` and send a prompt. This adds one named hook to `~/.gemini/config/hooks.json` and keeps the others. |
| **OpenCode** | Copy one plugin file into OpenCode 2: see [OpenCode](docs/integrations/opencode.md). For T3 Code, enable **OpenCode › Sessions in local T3 Code**. |

**Any other agent** can report its sessions through the same hooks: see [Connect your own agent](docs/integrations.md). Its rows follow **Other services**, and all such agents share one menu bar icon while they work or wait.

If the app hasn’t detected Codex, start it once and reopen Settings. **Agents › Repair session hooks** also asks Codex to approve this app’s hooks. Review the commands first. [Missing icon or empty panel?](#if-the-icon-is-missing)

<details>
<summary>What the Codex hooks do</summary>

Two local scripts, `~/.claude/control-bar/update.js` and `lifecycle.js`, run on session start and end, prompts, tool calls, permission requests, stops and interrupts. They read hook events and parts of that session’s rollout file, count changed files with `git status --porcelain` and save small status files under `~/.claude/control-bar/codex/`. They use `pgrep` to check for the app and `open -g` to start it. The scripts use Node’s built-in modules and make no network requests.

[See all local files, permissions and network requests](PRIVACY.md).

</details>

## Read and open sessions

**Needs you** puts questions and permission requests first, the longest wait at the top, and shows how long a permission request has waited. **Working** shows the current task and its timer, the oldest turn first. **Idle** holds the remaining sessions: a finished turn reads **Done** with its age. Sessions idle for 15 minutes fold into one line under the list, and **Show** lists them until you close the panel. A row is named after the chat’s title when T3 Code or Claude Code has one, with the project and branch below; without a title, as for most terminal sessions, it is named after the project. Expand a row to see the model, branch and context usage when available.

Click a row to bring its app forward. Supported T3 Code and Codex desktop sessions open their conversation directly. Local Cursor sessions raise the editor. For Terminal and iTerm, enable **Settings › Agents › Open the exact terminal tab** to select the original tab. macOS will ask for Automation permission.

**Remove from list** hides a row and its attention signal until the next hook event, even across app restarts. The chat keeps running.

### Find a live session


- In **Live**, press **⌘F** and type `codex checkout`. The words can match different fields, such as the agent and branch. **Return** opens the only match if the app knows its destination.
- To open the panel from any app, pick a shortcut in **Settings › Panel › Keyboard shortcut**. It is off by default. The first session is already picked, so **Return** takes you to the one that has waited longest for you.
- Or skip the mouse: **↑** and **↓** pick a session, **Return** opens it, **→** and **←** show and hide its details. **⌘1** and **⌘2** switch the tabs.
- **Right-click** a session to copy its folder path, show the folder in Finder or remove the session from the list.
- If a question is outside your results, click **Show all**. Opening the panel again also clears the Live search.
- With the panel closed, **Option-click** the menu bar icon to jump to the only session waiting for you. If there are several, none or no known destination, you get the Live list. The Sessions tab must be enabled.

<details>
<summary>Watch a search and return to the waiting session</summary>

<img src="docs/screenshots/live-search.gif" width="338" alt="Typing codex checkout filters three live sessions to one. The panel still reports a waiting request. Show all restores the full list.">

</details>

<details>
<summary>Find a recent Claude Code or Codex chat</summary>

Choose **Claude** or **Codex** beside **Live** to search up to 50 recent local chats by title, project, branch, client, or ID. Chats already shown in Live are omitted. Use the terminal button to copy a resume command with the original directory. For supported chats, the open button takes you straight to the conversation.

Claude history comes from local transcripts and excludes SDK automation and subagents. Codex history requires Codex 0.168 or later. Opening a saved Codex chat in ChatGPT requires the desktop app and the default local Codex profile.

</details>

## Find a setting

Press **⌘F** in Settings. Try `cursor key`, `timer` or `sound`. You can change the setting right in the results. **Esc** clears the search and takes you back to the section you were reading. Search uses the names of settings and services, never your keys.

- **Agents** connects sessions. **Services** picks what you see. **Limits & Keys** manages account checks.
- **Menu Bar** controls the area by the clock. **Panel** controls what opens on click. Choose the artwork in **Icons & Pets**.
- **Sounds & Alerts** lets you preview a sound. **Privacy** explains what leaves your Mac. **About & Updates** shows the installed version.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.png">
    <img src="docs/screenshots/settings.png" width="680" alt="Menu Bar settings with a preview of agent icons, a working count and a single icon. The timer and the option to keep the app open when idle are below.">
  </picture>
</p>

## Working count in the menu bar

Choose **Settings › Menu Bar › Working count**. The dashed ring counts sessions thinking or running tools across the services you show. When nothing is working, the ring becomes solid and shows 0. While any session needs you, the ring turns amber and the number counts the waiting sessions, the same ones the panel lists under **Needs you**.

<img src="docs/screenshots/menu-bar.png" alt="A dashed ring with the number 2 for the working Cursor and Codex sessions." width="40">

**Agent icons** shows each selected agent separately, with an optional turn timer. From two waiting sessions of one agent on, its label counts them: **Needs you 2**. **Icon only** leaves a single button in the menu bar. Click it to see the same selection in the panel.

## Usage limits

Open **Usage › Limits** or look at the top of the panel. Both show the same readings for Claude, Codex, Cursor, Antigravity, Grok and OpenCode Go when available.

**Read the bar from the left.** The solid part is what you have left. The striped part comes back at reset. The tick shows where your balance would be at a steady pace. If the solid part stops before the tick, you’re using the allowance faster than that pace. Amber means 20% or less remains, red means 10% or less.

[Open the example at full size](docs/screenshots/limits.png). Codex has **19%** of its five-hour allowance left with **2 h 10 min** to go. The weekly allowance still has **87%**. Cursor reports two separate balances.

<details>
<summary>Connect an account, choose providers and check data sources</summary>

**Claude and Codex** show up to four rows each. The app can show a model’s weekly limit and monthly spend for Claude, monthly credits for Codex and separate standard and reserve pools. Hover over a row for its exact reset time. The header tells you how old the reading is.

**Cursor** needs a personal API key for subscription figures. Choose **Settings › Limits & Keys › Cursor subscription › Set key…**. The app keeps it in macOS Keychain. When Cursor reports both **Cursor models** and **Other models**, they replace the combined **Overall** row. The time marker appears when Cursor supplies both billing dates.

**Claude** uses Claude Code’s sign-in to ask Anthropic about limits. Turn off **Check limits with Anthropic** in **Limits & Keys** to stop this check. Hiding Anthropic in **Services** pauses it too. If signed out, choose **Sign in to Claude Code** in the panel.

**Codex** uses its own sign-in. If the account check fails, the panel uses the latest usable reading from local session files and shows its age. The menu bar prefers the standard pool and identifies a reserve fallback in its tooltip. Turn off **Check limits with Codex** in **Limits & Keys** to stop both reads.

**Check limits with agy** is off by default. When enabled in **Settings › Limits & Keys › Antigravity limits**, it runs `agy usage` every 15 minutes using agy’s sign-in.

**Grok** uses `grok usage --json`. For a Cursor sign-in, the app requests a breakdown from Cursor using that sign-in’s token. **OpenCode Go** uses the API key stored by OpenCode to request session, weekly and monthly limits from `opencode.ai`. Both checks are on by default when the corresponding tools or data are present. You can turn them off separately in **Limits & Keys**. [Full request details and intervals](PRIVACY.md).

Use **Settings › Panel › Limits layout** to show all providers together or switch between them. The optional **Reset odds** card uses whenreset.app's estimates. Turn off **Fetch predictions from whenreset.app** in **Limits & Keys** to hide the card and stop those requests.

**Limits & Keys** also supports [DeepSeek balances](https://api-docs.deepseek.com/api/get-user-balance/) and [Z.ai plan quotas](https://docs.z.ai/devpack/extension/usage-query-plugin). To hide a service and pause its account checks, turn it off in **Services**. Use **Remove key** to disconnect it.

</details>

## Token usage and cost

Click **Usage** in the footer or press ⌘U. Under **Cost** or **Tokens**, choose a model and a period of 24 hours, 7, 30, or 90 days. The cost estimate uses public API prices and can differ from your bill. Choose **Model prices** to supply your own rates.

The app counts Claude Code and Codex tokens from session files on your Mac. To include older compressed Codex sessions, use Node.js 22.15 or later, or install zstd with `brew install zstd`. The window tells you if it had to skip those files.

In **Limits**, click a bar to see its reset time. If your account has banked reset credits, **Use reset** spends one after confirmation. Redemption is irreversible and has only been tested against test servers. The Usage window is based on [T3 Code](https://github.com/pingdotgg/t3code).

## Switch MCP servers and tools

The **MCP** tab groups servers by Claude Code and Codex. Expand a server to switch individual tools on or off. Start a new agent session to pick up the changed tool list.

**Check MCP now** (⌘R) checks the configured servers and refreshes the tool counts. This can contact remote servers. Turn off **Include Codex servers** in **Settings › Panel** if discovery is slow. With macOS notifications enabled, the app tells you when a server goes down or comes back.

## Icons, pets and sounds

Choose Claude’s menu bar icon in **Settings › Icons & Pets › Claude menu bar icon**. Pick Crab Walking, Claude Spark, the Claude Code spinner or a pet. **Color** offers Orange or System. Pets keep their own colors. **Claude session rows** controls Claude’s row icons. **Codex icon and session rows** selects the companion for both Codex’s menu bar icon and its rows. Choose **Default** to use the agent’s logo.

The default crab counts working sessions: it sleeps at zero, has a cigar at one, walks at two or three, sweats at four or five, and catches fire at six or more. Idle sessions do not count. When a session needs you, it holds up a question-mark sign. Pets show three states: resting, working and waiting.

Clawd comes with the app. It also finds pets in `~/.codex/pets` and the Codex or ChatGPT desktop app. Reopen Settings after adding a pet. If a pet is unavailable, the app remembers your choice and shows a fallback.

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

**Settings › Panel › Motion** controls panel transitions and session-row pets. Off stops those animations, Subtle (default) animates controls, and Expressive adds row entrances. macOS Reduce Motion limits movement and leaves panel pets still. Menu-bar status animations keep running; panel pets animate only while the panel is open.

In **Sounds & Alerts › When a turn finishes**, choose a chime for every turn or only for turns that took at least 1, 5 or 15 minutes. It’s off by default. **When a session needs you** plays a sound when a selected agent needs your input. It stays quiet if that session’s app or terminal is in front, unless the terminal has agents in more than one tab. Pick a sound to hear it once.

At the same moment a banner says which chat or project is waiting and in which branch. Click it to go straight to the session. The banner disappears when the session gets its answer. macOS asks for permission the first time. To turn banners off, clear **Show a banner**. Sessions inside T3 Code get no banner here, because T3 Code shows its own.

**Settings › Agents › Answer permission prompts in the panel** is off by default. With it on, a Bash command that a Claude Code session in a terminal asks about appears whole in its row, with **Allow once** and **Deny**. The prompt stays in the terminal, and the first answer counts. Commands longer than 600 characters or ten lines, or with tabs or hidden characters, other tools, auto and plan mode, a session opened in your home folder, and sessions in the desktop app, T3 Code and other agents are answered where they run. If you have just allowed a long command in the terminal, its row keeps the buttons until it ends; they do nothing by then. In a session with subagents the buttons may go early; answer in the terminal.

When a weekly limit is being spent faster than the week passes, the app sends a notification: at 30% used, at 50% used and with 10% left, once each per week and per agent. It says how much of the week is still ahead and when the limit resets. Figures more than an hour old are ignored, and so are Antigravity's per-model quotas. To stop these, turn off **Settings › Sounds & Alerts › Warn when a week is spent too fast**.

If a 5-hour limit gets down to 10% left, one more notification arrives when it resets. The app has to be running then, so turn on **Settings › Menu Bar › Keep in menu bar when idle** if you close your agents while you wait. It stays quiet when the weekly limit is used up, or when the reset passed more than an hour before the app could tell you. To stop it, turn off **Say when the 5-hour limit is back** on the same page.

## Privacy

Session history, project paths, and token calculations stay on your Mac. The app contacts GitHub for updates and reads LiteLLM's public model prices. Depending on the checks you enable, it can also contact your subscription providers, whenreset.app, and your MCP servers.

By default, the app sends its version, macOS major version, CPU architecture, and installation method to the developer. The first ping runs after 24 hours and subsequent pings run at most once a day. They contain no device identifier. Turn off **Settings › Privacy › Send an anonymous daily report** or set the `CONTROL_BAR_NO_ANALYTICS` environment variable to disable them. [Network requests, local files, and permissions](PRIVACY.md).

## Updates and Claude Code commands

Plugin installs update through Claude Code. For a DMG install, click the panel's **Update available** card, read the release notes, then choose **Download and install**. The app verifies the download's GitHub SHA-256 digest before replacing itself and restarting. **Settings › About & Updates › Check now** checks manually. Release history is in [CHANGELOG.md](CHANGELOG.md).

The plugin adds these commands inside Claude Code:

- `/mcp-health` prints server health, tool counts, disabled tools, session context and limits.
- `/limits-capture install|uninstall|status` optionally wraps your `statusLine` command to read the limits Claude Code supplies. `uninstall` restores the previous command.

## If the icon is missing

Run `pgrep -x ClaudeControlBar` in Terminal.

- **A number appears.** The app is running. Open it once more, from Finder or Spotlight, and the panel appears even when a full menu bar hides the icon. Then check your menu bar manager and make room near the clock.
- **No output.** Open the installed app again. It can quit when there are no active sessions or accounts to monitor. A new session hook can start it again.
- **The panel opens but a project is missing.** Check [the agent’s setup](#connect-an-agent), then send a new prompt. Check the message in Live and **Settings › Agents**.

On first launch, the app stays open for at least five minutes so you can find the icon. A copy opened outside Applications treats every launch as the first one until a copy in Applications has run. To keep it running between sessions, turn on **Settings › Menu Bar › Keep in menu bar when idle**.

The app can check account limits without an active session, even during those first five minutes. Claude and Codex limit checks are on by default. Turn them off in **Settings › Limits & Keys**. MCP checks can start configured servers; the regular one, every ten minutes, pauses while there is no session and the panel is closed. Choose **Quit** in the panel to stop checks until the next launch.

[More fixes, logs and diagnostics](TROUBLESHOOTING.md)

Still stuck? [Report a problem](https://github.com/InfinityScripter/agent-control-bar/issues/new?template=bug_report.yml), or choose **Settings › About & Updates › Report a problem**. To ask for another agent, [open a feature request](https://github.com/InfinityScripter/agent-control-bar/issues/new?template=feature_request.yml).

## Uninstall

Choose **Settings › About & Updates › Uninstall…**. It removes the app’s hooks, restores your previous `statusLine` command and moves the app to the Trash. Your own hooks stay. If something cannot be undone, the app says what and stays. With the Claude Code plugin, also run `/plugin uninstall claude-control-bar`, or it installs the app again.

To do the same by hand, follow the steps below.

**Claude Code plugin.** Run `/plugin uninstall claude-control-bar` in Claude Code. Then run the bundled uninstaller in Terminal to remove the app’s remaining hooks:

```bash
node "$HOME/Applications/Agent Control Bar.app/Contents/Resources/uninstall.js"
```

**Standalone app.** Run the same uninstaller from the copy in Applications:

```bash
node "/Applications/Agent Control Bar.app/Contents/Resources/uninstall.js"
```

Then move the app to the Trash. Adjust the path if you installed it elsewhere or your copy still uses the name `Claude Control Bar.app`. The script preserves other hooks and restores your previous `statusLine` command when possible. It does not delete the app or its data folder, `~/.claude/control-bar/`.

## Credits and license

Agent Control Bar grew out of [claude-status-bar](https://github.com/m1ckc3s/claude-status-bar) by Mick Cesanek and [claude-mcp-bar](https://github.com/InfinityScripter/claude-mcp-bar). See [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md) for contributors.

Modifications by InfinityScripter are under [MITNC-1.0](LICENSE); upstream remains under the [MIT license](LICENSE). This is an unofficial project, unaffiliated with Anthropic or OpenAI. "Claude" is a trademark of Anthropic.
