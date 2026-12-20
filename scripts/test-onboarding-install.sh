#!/bin/bash
# Install and update an actual npm archive in a new home. Leave the user's app,
# agents, login items and simulators alone.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" SHELL=/bin/zsh
export CLAUDE_CONFIG_DIR="$HOME/.claude"
data="$HOME/Library/Application Support/Redline"
agent="$HOME/Library/LaunchAgents/com.agentredline.hub.plist"
app="$HOME/Applications/Redline.app"
demo="$app/Contents/Resources/Demo"
mkdir -p "$HOME/.codex" "$CLAUDE_CONFIG_DIR" "$work/bin"
printf '{"hooks":{}}\n' >"$work/settings.json"
cp "$work/settings.json" "$HOME/.codex/hooks.json"
cp "$work/settings.json" "$CLAUDE_CONFIG_DIR/settings.json"
printf '#!/bin/sh\ntouch "$HOME/claude-called"\nexit 1\n' >"$work/bin/claude"
chmod +x "$work/bin/claude"
export PATH="$work/bin:$PATH"

check_settings() {
    cmp "$work/settings.json" "$HOME/.codex/hooks.json"
    cmp "$work/settings.json" "$CLAUDE_CONFIG_DIR/settings.json"
    test ! -e "$HOME/claude-called"
}

npm pack --offline --silent --pack-destination "$work"
cd "$work"
tar -xzf agent-redline-ios-*.tgz
installer=package/bin/agent-redline-ios.js
if node "$installer" --no-start --goal invalid 2>/dev/null ||
    node "$installer" --no-start --project missing 2>/dev/null; then
    echo "An invalid setup request ran the installer." >&2
    exit 1
fi
test ! -e "$data"
node "$installer" --no-input --no-start
check_settings
test ! -e "$agent"
test ! -e "$data/onboarding.json"
test -f "$data/local-only"
test ! -s "$data/local-only"
test -x "$HOME/.local/bin/redline"
grep -q '^Redline install checklist' "$data/install-report.txt"
codesign --verify --strict "$app"
cmp package/Package.swift "$demo/Package.swift"
cmp package/Sources/Redline/Redline.swift "$demo/Sources/Redline/Redline.swift"
project=Examples/RedlineDemo/RedlineDemo.xcodeproj
test -f "$demo/$project/project.pbxproj"
test -f "$demo/$project/xcshareddata/xcschemes/RedlineDemo.xcscheme"
test -f "$demo/Examples/RedlineDemo/RedlineDemo/RedlineDemoApp.swift"
test -f "$demo/Examples/RedlineDemo/RedlineDemo/fr.lproj/LayoutFixtures.strings"
test ! -d "$demo/$project/xcuserdata"

# Exercise start_redline without registering or starting an app in this login session.
(
    sed '/^main "\$@"/,$d' package/install.sh > installer-functions.sh
    # shellcheck disable=SC1091
    source ./installer-functions.sh
    set_paths
    open() { printf '%s\n' "$@" > "$work/open"; }
    pgrep() { test -s "$work/open"; }
    launchctl() { exit 1; }
    start_redline true
    test "$(cat "$work/open")" = "$app"
    : > "$work/open"
    start_redline false
    test "$(cat "$work/open")" = "$(printf '%s\n' -g "$app" --args app --background)"
    : > "$work/open"
    GOAL=demo start_redline false
    test "$(cat "$work/open")" = "$app"
    test "$(plutil -extract goal raw "$data/onboarding.json")" = "demo"
    test ! -e "$agent"
)

# The caller's relative project path survives npm, spaces and JSON punctuation.
folder='My "sample" & app.xcodeproj'
mkdir -p "$folder" "$HOME/Library/LaunchAgents"
echo "Existing login item" >"$agent"
node "$installer" --no-input --no-start --project "$folder" --goal report
check_settings
test -f "$data/local-only"
grep -qx "Existing login item" "$agent"
test "$(plutil -extract goal raw "$data/onboarding.json")" = "report"
test "$(plutil -extract project raw "$data/onboarding.json")" = "$(pwd -P)/$folder"

# Opting into agent setup adds the delivery hook in this home only. An
# ordinary update must keep that choice without rewriting the user's hooks.
node "$installer" --no-input --no-start --setup-agents
test ! -e "$data/local-only"
test -f "$HOME/claude-called"
grep -q 'Report delivery' "$HOME/.codex/hooks.json"
if grep -q 'session-hook' "$HOME/.codex/hooks.json"; then exit 1; fi
cp "$HOME/.codex/hooks.json" "$work/opted-in.json"
node "$installer" --no-input --no-start
test ! -e "$data/local-only"
cmp "$work/opted-in.json" "$HOME/.codex/hooks.json"
grep -qx "Existing login item" "$agent"
