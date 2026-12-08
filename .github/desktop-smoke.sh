#!/usr/bin/env bash
# The installed desktop app, opened on the runner's screen (CI's desktop job; Linux runs it inside xvfb-run):
# with the made-up demo servers it starts, stays up and draws; for real, a second copy is turned away while the
# first runs. Pictures and what each wrote go to the folder given, for the job's artifact.
#   desktop-smoke.sh <the app's program> <folder>
set -u
app=$1; out=$2
mkdir -p "$out"
failed=0
fail() { echo "::error::$*"; failed=1; }

shot() {
    if [ "$RUNNER_OS" = Windows ]; then
        powershell -NoProfile -ExecutionPolicy Bypass -File "$(dirname "$0")/screenshot.ps1" "$(cygpath -w "$out/$1.png")"
    else
        import -window root "$out/$1.png"
    fi
}
started=()
stop_all() {
    # (by what was started here: a name to match would match this script's own command line too)
    if [ "$RUNNER_OS" = Windows ]; then taskkill //F //IM "VPN Sync.exe" > /dev/null 2>&1; fi
    for p in "${started[@]}"; do kill "$p" 2> /dev/null; done
    started=()
    sleep 3
}
alive() { kill -0 "$1" 2> /dev/null; }

echo "--- the demo"
"$app" --demo > "$out/demo.log" 2>&1 &
demo=$!
started+=("$demo")
sleep 40
alive "$demo" || fail "the app with the demo servers ended by itself: see demo.log"
shot demo
stop_all

echo "--- one copy at a time"
"$app" > "$out/first.log" 2>&1 &
first=$!
started+=("$first")
sleep 30
alive "$first" || fail "the app ended by itself: see first.log"
"$app" > "$out/second.log" 2>&1 &
started+=("$!")
sleep 20
shot second-copy
grep -q "VPN Sync is already open." "$out/second.log" || fail "a second copy wasn't turned away: see second.log"
alive "$first" || fail "the first copy ended when the second started"
stop_all

for f in "$out"/*.log; do
    if grep -qE "Exception|Error:" "$f"; then echo "--- $(basename "$f")"; cat "$f"; fi
done
grep -lE "^Exception|Exception in thread" "$out"/*.log && fail "an exception was thrown: see the logs above"
exit $failed
