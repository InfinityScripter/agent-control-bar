#!/bin/bash
# The first launch on a throwaway home: builds a bare executable, gives it prepared state files
# and prints the panel as text. It quits by itself after 1.5 s, before the panel would open.
# The bare file is not an installed copy, so hook installation is not covered here.
set -euo pipefail
cd "$(dirname "$0")/.."

# The real path: the sandbox rules below compare against it, and /tmp is a link.
tmp="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ccb-first-run.XXXXXX")" && pwd -P)"
home="$tmp/home"
state="$home/.claude/control-bar"
bin="$tmp/ccb-first-run"
swiftc -suppress-warnings -Onone -j "$(sysctl -n hw.ncpu)" Sources/*.swift Sources/Model/*.swift -o "$bin" \
  -framework Cocoa -framework SwiftUI

mkdir -p "$state/state.d"
now="$(date +%s)"
# Prepared, because the app quits long before a real MCP check would answer.
cat > "$state/mcp.json" <<JSON
{"checked_at": $now, "auth": [], "servers": [
  {"name": "demo", "state": "ok", "source": "user", "tools": 1, "toolNames": ["read"], "deniedTools": []}]}
JSON
cat > "$state/limits-status.json" <<JSON
{"state": "no-login", "ts": $now, "detail": "no token"}
JSON

# HOME and CFFIXED_USER_HOME redirect files, but not preferences: cfprefsd writes those into the
# real home whatever either says. So the kernel forbids every write outside $tmp and cuts off
# cfprefsd (preferences then live in memory, so every run is a first one), the Keychain and the
# network.
cat > "$tmp/sandbox.sb" <<SB
(version 1)
(allow default)
(deny network*)
(deny file-write*)
(allow file-write* (subpath "$tmp") (subpath "/dev"))
(deny user-preference-write)
(deny mach-lookup (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon")
  (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc"))
SB

# The arguments are settings: no reset-odds request and no account keys to look up.
# The alarm stops a copy that failed to quit by itself.
print_panel() {
  env -i HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$tmp" PATH=/usr/bin:/bin \
    CONTROL_BAR_NO_ANALYTICS=1 CONTROL_BAR_DUMP_MENU=1 \
    /usr/bin/sandbox-exec -f "$tmp/sandbox.sb" /usr/bin/perl -e 'alarm 30; exec @ARGV' \
    "$bin" -resetOdds NO -hiddenSubscriptions '("cursor", "deepseek", "zai")'
}

echo "--- no session yet"
empty="$(print_panel)"
echo "$empty"

# This script's pid: a session whose process is gone is removed.
cat > "$state/state.d/first-run-demo.json" <<JSON
{"state": "idle", "project": "first-run-demo", "cwd": "$home/first-run-demo",
 "started": true, "pid": $$, "startedAt": $now, "ts": $now}
JSON
echo "--- with a session"
panel="$(print_panel)"
echo "$panel"

echo "home: $home"
grep -q 'to Applications' <<< "$empty" || { echo "FAIL: the empty list does not ask to move the app" >&2; exit 1; }
grep -q first-run-demo <<< "$panel" || { echo "FAIL: the demo session is not in the panel" >&2; exit 1; }
