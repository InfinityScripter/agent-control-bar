# Contributing

Agent Control Bar grew out of [claude-status-bar](https://github.com/m1ckc3s/claude-status-bar)
and [claude-mcp-bar](https://github.com/InfinityScripter/claude-mcp-bar). It shows live coding
sessions, checks usage limits and lets users manage MCP tools from the macOS menu bar.

## What this app is

- **Sessions** come from local hooks and supported T3 Code integrations. See the [setup guide](README.md#connect-an-agent)
  for Claude Code, Codex, Cursor and Antigravity.
- **MCP** health checks can start configured servers. Switching servers or tools changes
  the corresponding agent's configuration.
- **Limits** come from provider-specific checks. For example, the app requests current
  Codex limits through `codex app-server` and falls back to local session files.

Document network requests and changes to user files in [PRIVACY.md](PRIVACY.md). Keep
configuration changes reversible and provide a way to turn integrations off or remove them.

## What's welcome

Bug fixes, performance wins (measure before and after — `sample` and `ps -o time=` beat
adjectives), honest-UX improvements, compatibility fixes, tests that reproduce a real defect.
Visual polish and new animations too.

Support for another coding agent is welcome on one condition: you have checked its setup
instructions on the live agent.

## Won't be merged

- Telemetry, analytics, or anything that sends user data to anyone other than the services
  already named in PRIVACY.md.
- Anything that costs money or needs an API key beyond what Claude Code itself has.
- Heavy work in the per-event hooks — they run on every Claude event and must write one small
  file and exit. (The slow-timer backend is where expensive work lives.) The one exception is
  `hooks/answer.js`: with its setting on it waits for a click, while the terminal's own prompt stays.
- Undisclosed state changes: if it edits a file the user owns or opens a network connection,
  PRIVACY.md and the README must say so in the same PR.
- Support for platforms other than macOS.

## Building

Use macOS 13 or later, the Swift toolchain (Xcode Command Line Tools), Node.js and the system
`/usr/bin/python3`. Run these commands from the repository root.

```bash
./build.sh          # -> "build/Agent Control Bar.app"
./build.sh --dmg    # also builds a .dmg
```

The default output stays in `build/`. Running that copy can show existing session data,
but it skips automatic hook installation. To connect new sessions, move the app to
`/Applications` or `~/Applications`, open the installed copy and follow the
[agent setup steps](README.md#connect-an-agent). The build uses a temporary bundle and
swaps it in only after a successful compile.

The DMG uses a checked-in Finder layout. Ordinary builds need no GUI or extra packages.
After changing `APP_NAME` in `identity.env` or the icon positions, regenerate the layout
from the repository root and include both `layout.dsstore` and `layout.sha256` in the change.

```bash
. ./identity.env
uv run --no-project --with ds-store==1.3.1 python tools/dmg-layout/layout.py "$APP_NAME" --generate
```

## Testing

CI runs the Python, Node and Swift suites plus a build and identity checks — `git push` tells
you most of it. But before a PR, run the app: both surfaces (desktop app and terminal CLI)
behave differently, and say which terminal you used. For visual changes attach a screenshot;
`CONTROL_BAR_DUMP_MENU=1` prints the panel as text.

To run the suites yourself, keep this order: the Swift checks read files the first two write.

```sh
/usr/bin/python3 -m unittest discover -s tests
node --test tests/*.test.js
swiftc -Onone -j "$(sysctl -n hw.ncpu)" Sources/Model/*.swift tests/model/main.swift -o /tmp/model -framework Cocoa && /tmp/model
```

`tests/first-run.sh` shows the first launch without your own data: it builds a bare executable,
runs it on a temporary home in a sandbox that keeps it off your files, and prints the panel.

The panel's layout is drawn out at full size in `docs/panel-design.html`, and the two directions
it was chosen over are in `docs/panel-directions.html` — open either in a browser. Motion has its
own spec in `docs/motion.md`.

## Commits

[Conventional Commits](https://www.conventionalcommits.org/): `feat`, `fix`, `chore`,
`refactor`, `docs`, `perf`. Explain *why* in the body — most fixes here exist because something
was measured, and the measurement belongs in the message.

## Releasing

A user-facing change adds a line under `## [Unreleased]` in `CHANGELOG.md`: that section becomes
the release notes and the app's "What's new" window. To cut a release, run **Actions → Release
bump** and pick patch, minor or major. It opens a `release: x.y.z` pull request with the new
version in both manifests and the Unreleased section named for it; merging that pull request is
the release (`release.yml` tags it, builds the DMG and publishes it). The same bump runs locally
as `node tools/release/bump.js <patch|minor|major>`.

### Recover a failed release

Check the failed step, **Tags** and **Releases** separately. A tag can exist without a release.
Keep existing tags and public files. Discard only an incomplete draft left by the failed upload.

- **Temporary failure in `prepare`.** If the tag is missing, re-run the failed job. If it
  exists and points to a valid commit on `main`, start a new **Actions → Release** run
  from `main` with that exact tag. Re-running the original push skips an existing tag,
  even if the first run failed just after pushing it.
- **Temporary failure after `prepare`.** Re-run the failed jobs. If the artifact expired,
  start **Actions → Release** with the existing tag to rebuild it.
- **Error in the tagged source.** A retry checks out the same commit, even after a fix on
  `main`. For empty notes, a version mismatch, a build error or a tag outside the history
  of `main`, cut a corrected patch as described below.
- **Public release missing its installer.** Older runs published before uploading. If both
  the DMG and its signature are absent and the original `release-dmg` artifact is still
  available, re-run the failed `attach` job in that original run. Otherwise cut a new patch.
- **Broken public installer.** Cut a new patch. The app caches the SHA-256 digest and
  only offers a newer version to people who already installed that release.

**To cut a corrected patch**, fix the cause on `main` and add a nonempty `## [Unreleased]`
section to `CHANGELOG.md`. Include all changes since the last public version, including
any skipped release. Check the next patch number against **Tags**.

- If it is free, run **Actions → Release bump → patch**.
- If an earlier run took that number, prepare a branch from `main` and run
  `node tools/release/bump.js patch` once. Before committing, change the generated version
  in `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` and the new changelog
  heading to the next unused patch above the skipped tags. For example, with `1.2.0` on
  `main` and `v1.2.1` taken, use `1.2.2` if free. Open a PR with those three files.

Merge the PR once CI passes.

For the latest release, download the DMG from the README and compare its SHA-256 digest
with the one on the release page. Then check **Settings → About & Updates → Check now**
on an older DMG install.

## License

Modifications by InfinityScripter are under [MITNC-1.0](LICENSE); upstream code remains under the
MIT license in the same file. Copyright for the original work remains with Mick Cesanek.
