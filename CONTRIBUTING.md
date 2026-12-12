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

## Won't be merged

- Telemetry, analytics, or anything that sends user data to anyone other than the services
  already named in PRIVACY.md.
- Anything that costs money or needs an API key beyond what Claude Code itself has.
- Heavy work in the per-event hooks — they run on every Claude event and must write one small
  file and exit. (The slow-timer backend is where expensive work lives.)
- Undisclosed state changes: if it edits a file the user owns or opens a network connection,
  PRIVACY.md and the README must say so in the same PR.
- Support for additional platforms or agents beyond the [current integrations](README.md#connect-an-agent).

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

The Release workflow uploads the verified DMG before publishing. Check **Releases** for
the tag first. A normal push skips an existing tag.

- **Tag only or incomplete draft.** Discard only the incomplete draft from the failed run.
  Keep the tag. Re-run the failed jobs, or start **Actions → Release** with that tag to
  rebuild after the artifact expires. The workflow uses the tagged commit even if `main` moved.
- **Public release missing its installer.** Older runs published before uploading. If both
  the DMG and its signature are absent and the original `release-dmg` artifact is still
  available, re-run the failed `attach` job in that original run. A new Release run
  cannot create a second release for the same tag.
- **Expired artifact, partial upload or broken public DMG.** Fix the cause on `main`,
  describe the repair under `## [Unreleased]` and run **Actions → Release bump → patch**.
  Merge the resulting PR once CI passes. Keep published files intact. The app caches the
  SHA-256 digest and only offers a newer version to people who already installed that release.

For the latest release, download the DMG from the README and compare its SHA-256 digest
with the one on the release page. Then check **Settings → About & Updates → Check now**
on an older DMG install.

## License

MIT, same as upstream. Copyright for the original work remains with Mick Cesanek.
