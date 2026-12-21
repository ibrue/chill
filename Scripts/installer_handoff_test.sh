#!/bin/bash
# Replays an update with the installer's own functions and a stand-in helper
# in the user's launchd domain. Never touches the real helper. Needs no root.
set -eu
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
DOMAIN="gui/$(id -u)"
trap 'for ms in 0 1000 3000; do launchctl bootout "$DOMAIN/com.chill.handofftest.$ms" 2>/dev/null || true; done; rm -rf "$WORK"' EXIT

cat > "$WORK/helper.c" <<'C'
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>
static volatile sig_atomic_t stopping;
static void stop(int signal) { (void)signal; stopping = 1; }
int main(int count, char **arguments) {
    signal(SIGTERM, stop);
    while (!stopping) usleep(20000);
    usleep((count > 1 ? atoi(arguments[1]) : 0) * 1000);
}
C
cc "$WORK/helper.c" -o "$WORK/helper"
sed -n -e '/^unload_helper()/,/^}/p' -e '/^load_helper()/,/^}/p' Scripts/installer-scripts/postinstall > "$WORK/functions.sh"
. "$WORK/functions.sh"

pid_of() { launchctl print "$DOMAIN/$HELPER_LABEL" 2>/dev/null | awk '$1 == "pid" { print $3; exit }'; }

replay() {
    HELPER_LABEL="com.chill.handofftest.$1"
    HELPER_PLIST="$WORK/$HELPER_LABEL.plist"
    plutil -create xml1 "$HELPER_PLIST"
    plutil -insert Label -string "$HELPER_LABEL" "$HELPER_PLIST"
    plutil -insert ProgramArguments -json "[\"$WORK/helper\", \"$1\"]" "$HELPER_PLIST"
    plutil -insert RunAtLoad -bool true "$HELPER_PLIST"
    launchctl bootstrap "$DOMAIN" "$HELPER_PLIST"
    sleep 1
    local old new
    old="$(pid_of)"
    launchctl bootout "$DOMAIN/$HELPER_LABEL" 2>/dev/null || true # preinstall
    unload_helper "$DOMAIN" && load_helper "$DOMAIN" || { echo "FAILED: not loaded after a ${1} ms exit"; return 1; }
    sleep 1
    new="$(pid_of)"
    [ -n "$old" ] && [ -n "$new" ] && [ "$old" != "$new" ] || { echo "FAILED: not running after a ${1} ms exit"; return 1; }
}

jobs=()
for ms in 0 1000 3000; do replay "$ms" & jobs+=($!); done
for job in "${jobs[@]}"; do wait "$job"; done
echo "Installer restarts the helper after a quick or slow exit"
