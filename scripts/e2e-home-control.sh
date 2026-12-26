#!/usr/bin/env bash
# Runs the real Home Control against mmc-sim on this machine: pairing and the control connection (checked on both
# sides), pings both ways over that connection (the server's WebSocket pings and Home Control's own ping), a key and a
# link (sent from Home Control, checked on the Mac), the state the Mac reports (checked on Home Control) and unpairing
# on the Mac (checked on both sides). Each side's own tests only meet a fake written by the same author; this run is
# what proves that TLS, framing and JSON agree between Home Control (Java) and the Mac side (Swift), and that Home
# Control's WebSocket answers the server's pings. Both listen on loopback only, and Home Control's LAN discovery and
# every other device module that reaches the LAN are switched off, so the run never touches other devices on the
# network.
#
# What Home Control knows of the Mac is read from GET /events, the stream its pages follow, and not from a page: the
# stream names a status as Home Control's code does (CONNECTED), while a page shows words made for people, which change
# (Home Control v0.26.0 turned CONNECTED into Connected).
#
# Usage: scripts/e2e-home-control.sh <home-control-checkout>
#   The checkout must be Home Control v0.23.0 or later, which includes its pull request #288 with fixtures that step 1
#     checks (v0.22.0 fails step 1), and needs Java 25; this one needs Swift.
#   MMC_SIM_ARGS: extra mmc-sim options, split on spaces, for trying a failure path (for example "--pairing decline").
#     They come after the script's own, so they override them. mmc-sim refuses an --idle-timeout that is not longer
#     than --ping-interval, so overriding one may need the other too ("--ping-interval 30 --idle-timeout 90").
# Prints "e2e ok" and exits 0 when every step passed. Otherwise prints what failed and the last 50 lines of both
# processes' output, and exits non-zero. Both processes and the temporary directory are removed on every exit.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 1) )); then
    echo "$0 needs bash 4.1 or later (coproc and {fd} redirections)" >&2
    exit 2
fi
if [[ $# -ne 1 ]]; then
    echo "usage: $0 <home-control-checkout>" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LINK='https://www.youtube.com/watch?v=aqz-KE-bpKQ'

TMP=""
SIM_PID=""
SIM_IN=""
SIM_OUT=""
HC_PID=""
CURL_PID=""
EVENTS_PID=""
BUILD_PID=""
SIM_LOG=""
HC_LOG=""
HC_EVENTS=""

log() {
    printf '%s\n' "$*"
}

# Whether process $1 is still running.
alive() {
    kill -0 "$1" 2>/dev/null
}

# Waits up to $2 seconds for process $1 to end; false if it is still running then.
await_exit() {
    local pid=$1 deadline=$((SECONDS + $2))
    while alive "$pid"; do
        (( SECONDS < deadline )) || return 1
        sleep 0.1
    done
}

# Appends the simulator's events that are already waiting in the pipe to its log, so the log is complete.
drain_sim() {
    local line count=0
    [[ -n $SIM_OUT ]] || return 0
    while (( count < 1000 )) && IFS= read -r -t 0.2 -u "$SIM_OUT" line; do
        printf '%s\n' "$line" >>"$SIM_LOG"
        count=$((count + 1))
    done
}

dump_logs() {
    drain_sim
    local name file shown=""
    for name in mmc-sim "Home Control"; do
        if [[ $name == mmc-sim ]]; then file=$SIM_LOG; else file=$HC_LOG; fi
        [[ -n $file && -s $file ]] || continue
        printf -- '----- last 50 lines of %s output -----\n' "$name" >&2
        tail -n 50 "$file" >&2
        shown=yes
    done
    [[ -z $shown ]] || printf -- '-----\n' >&2
}

fail() {
    printf 'e2e FAILED: %s\n' "$*" >&2
    dump_logs
    exit 1
}

# Stops whatever runs (a request, the event stream, the simulator, Home Control), then removes the temporary directory.
# Every step is bounded, and a second signal cannot cut it short.
cleanup() {
    local rc=$?
    set +e
    trap - EXIT
    trap '' INT TERM
    [[ -n $BUILD_PID ]] && kill -TERM "$BUILD_PID" 2>/dev/null
    [[ -n $CURL_PID ]] && kill -TERM "$CURL_PID" 2>/dev/null
    [[ -n $EVENTS_PID ]] && kill -TERM "$EVENTS_PID" 2>/dev/null
    [[ -n $SIM_PID && -n $SIM_IN ]] && printf '%s\n' '{"command":"quit"}' 2>/dev/null 1>&"$SIM_IN"
    [[ -n $HC_PID ]] && kill -TERM "$HC_PID" 2>/dev/null
    if [[ -n $SIM_PID ]]; then
        # quit closes every connection; the TLS close waits at most 1 s for a peer that does not answer it.
        if ! await_exit "$SIM_PID" 10; then
            kill -TERM "$SIM_PID" 2>/dev/null
            await_exit "$SIM_PID" 5 || kill -KILL "$SIM_PID" 2>/dev/null
        fi
        wait "$SIM_PID" 2>/dev/null
    fi
    if [[ -n $HC_PID ]]; then
        await_exit "$HC_PID" 30 || kill -KILL "$HC_PID" 2>/dev/null
        wait "$HC_PID" 2>/dev/null
    fi
    [[ -n $CURL_PID ]] && wait "$CURL_PID" 2>/dev/null
    [[ -n $EVENTS_PID ]] && wait "$EVENTS_PID" 2>/dev/null
    if [[ -n $BUILD_PID ]]; then
        await_exit "$BUILD_PID" 30 || kill -KILL "$BUILD_PID" 2>/dev/null
        wait "$BUILD_PID" 2>/dev/null
    fi
    [[ -n $TMP ]] && rm -rf "$TMP"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# A write to a simulator that has died then fails like any other command instead of killing this script.
trap '' PIPE

TMP="$(mktemp -d "${TMPDIR:-/tmp}/mmc-e2e.XXXXXX")"
SIM_LOG="$TMP/sim.log"
HC_LOG="$TMP/hc.log"
HC_EVENTS="$TMP/hc-events.log"

[[ -d $1 ]] || fail "no Home Control checkout at $1"
HC="$(cd "$1" && pwd)"
[[ -x $HC/gradlew ]] || fail "$HC has no gradlew: not a Home Control checkout"

# Waits up to $1 seconds for an mmc-sim event that has every field of the JSON object $2, skipping other events; the
# event's line is left in EVENT. Fails at once on an error event, when the control connection is lost or opened again
# though that is not what $2 waits for, or when the simulator's output ends.
EVENT=""
await_event() {
    local timeout=$1 want=$2 line status remaining deadline=$((SECONDS + $1))
    while :; do
        remaining=$((deadline - SECONDS))
        (( remaining > 0 )) || fail "no mmc-sim event $want within ${timeout}s"
        if IFS= read -r -t "$remaining" -u "$SIM_OUT" line; then
            printf '%s\n' "$line" >>"$SIM_LOG"
            log "  mmc-sim: $line"
        else
            status=$?
            (( status > 128 )) && fail "no mmc-sim event $want within ${timeout}s"
            fail "mmc-sim's output ended while waiting for $want"
        fi
        status=0
        printf '%s' "$line" | python3 -c 'import json, sys
want = json.loads(sys.argv[1])
try:
    got = json.loads(sys.stdin.buffer.read())
except ValueError:
    sys.exit(1)
if not isinstance(got, dict):
    sys.exit(1)
if all(got.get(key) == value for key, value in want.items()):
    sys.exit(0)
sys.exit(3 if got.get("event") in ("disconnected", "connected", "error") else 1)' "$want" || status=$?
        case $status in
            0) EVENT=$line; return 0 ;;
            3) fail "mmc-sim reported $line while waiting for $want" ;;
        esac
    done
}

# Runs "$@" in the background and waits for it, so that a signal stops this script at once instead of when a build
# ends; cleanup stops the build. Returns the command's exit status.
waited() {
    local status=0
    "$@" &
    BUILD_PID=$!
    wait "$BUILD_PID" || status=$?
    BUILD_PID=""
    return "$status"
}

# Runs curl with "$@" and leaves what it prints (its -w output) in HTTP_OUT; the body goes where -o says. curl runs
# in the background and is waited for, so that a signal stops this script at once instead of when the request ends.
HTTP_OUT=""
http() {
    curl -s --noproxy '*' "$@" >"$TMP/curl.out" &
    CURL_PID=$!
    wait "$CURL_PID" || true
    CURL_PID=""
    HTTP_OUT="$(<"$TMP/curl.out")"
}

# The start of the last response body saved to response.txt, on one line. Each request that saves one removes the
# one before, so a failed request never shows an older body.
response() {
    [[ -f $TMP/response.txt ]] && head -c 300 "$TMP/response.txt" | tr '\n' ' '
}

send_sim() {
    printf '%s\n' "$1" >&"$SIM_IN" || fail "could not write to mmc-sim: $1"
}

# Follows Home Control's event stream into HC_EVENTS until cleanup, as an open page does: it begins with the state of
# every device, and each change comes after it.
follow_events() {
    curl -sSfN --noproxy '*' "$BASE/events" >"$HC_EVENTS" {SIM_IN}>&- {SIM_OUT}<&- &
    EVENTS_PID=$!
}

# Leaves in STATE the field $1 (status, currentApp) of the paired device's last state on the event stream, or nothing
# when no state has come yet or it lacks the field.
STATE=""
read_state() {
    alive "$EVENTS_PID" || fail "Home Control's event stream ended"
    STATE="$(python3 -c 'import json, sys
field, device, path = sys.argv[1:]
state = {}
# A blank line ends an event, so what follows the last one is still arriving.
for event in open(path, encoding="utf-8", errors="replace").read().split("\n\n")[:-1]:
    lines = [line.partition(":") for line in event.split("\n")]
    if not any(key == "event" and value.strip() == "state" for key, _, value in lines):
        continue
    got = json.loads("\n".join(value for key, _, value in lines if key == "data"))
    if got["deviceId"] == device:
        state = got["state"]
print(state.get(field) or "", end="")' "$1" "$DEVICE" "$HC_EVENTS")" ||
        fail "Home Control's event stream has a state this script cannot read"
}

# For $1 seconds, fails as soon as mmc-sim reports the control connection lost or opened again (any other event is
# logged and skipped), or the paired device's $2 is no longer $3 in Home Control. Paced by the timed reads of the
# simulator's output.
await_steady() {
    local duration=$1 field=$2 want=$3 line status deadline=$((SECONDS + $1))
    while (( SECONDS < deadline )); do
        if IFS= read -r -t 0.25 -u "$SIM_OUT" line; then
            printf '%s\n' "$line" >>"$SIM_LOG"
            log "  mmc-sim: $line"
            status=0
            printf '%s' "$line" | python3 -c 'import json, sys
try:
    got = json.loads(sys.stdin.buffer.read())
except ValueError:
    sys.exit(0)
sys.exit(3 if isinstance(got, dict) and got.get("event") in ("disconnected", "connected", "error") else 0)' || status=$?
            (( status == 0 )) || fail "mmc-sim reported $line while the connection should have stayed up"
        else
            status=$?
            (( status > 128 )) || fail "mmc-sim's output ended while the connection should have stayed up"
        fi
        read_state "$field"
        [[ $STATE == "$want" ]] ||
            fail "Home Control's $field was '$STATE' instead of '$want' while the connection should have stayed up"
    done
    log "  Home Control: $field was $want for ${duration}s, and mmc-sim saw no disconnect"
}

# Waits up to $1 seconds until the paired device's $2 is exactly $3 in Home Control.
await_state() {
    local timeout=$1 field=$2 want=$3 deadline=$((SECONDS + $1))
    while :; do
        read_state "$field"
        if [[ $STATE == "$want" ]]; then
            log "  Home Control: $field is $STATE"
            return 0
        fi
        (( SECONDS < deadline )) || fail "Home Control's $field was not '$want' within ${timeout}s (it is '$STATE')"
        sleep 0.25
    done
}

# 1. The fixtures both sides test against are the same.
log "== fixtures"
status=0
"$ROOT/scripts/check-fixtures.sh" "$HC" || status=$?
case $status in
    0) ;;
    1) fail "the protocol fixtures differ between the two repositories" ;;
    *) fail "could not compare the protocol fixtures (check-fixtures.sh exited $status)" ;;
esac

# 2. Build both sides first, so compiling never counts against a wait.
log "== building Home Control"
waited "$HC/gradlew" -p "$HC" --no-daemon -q bootJar || fail "Home Control's boot jar did not build"
JAR=""
for candidate in "$HC"/build/libs/home-control-*.jar; do
    [[ -f $candidate && $candidate != *-plain.jar ]] || continue
    if [[ -z $JAR || $candidate -nt $JAR ]]; then JAR=$candidate; fi
done
[[ -n $JAR ]] || fail "no boot jar in $HC/build/libs"
log "  $JAR"

log "== building mmc-sim"
swiftly_env="${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
if [[ -f $swiftly_env ]]; then
    set +u
    # shellcheck disable=SC1090
    . "$swiftly_env"
    set -u
fi
mkdir "$TMP/swift-tmp"
waited env TMPDIR="$TMP/swift-tmp" swift build --package-path "$ROOT" --quiet --product mmc-sim ||
    fail "mmc-sim did not build"
SIM="$(TMPDIR="$TMP/swift-tmp" swift build --package-path "$ROOT" --show-bin-path)/mmc-sim"
[[ -x $SIM ]] || fail "no mmc-sim at $SIM"
log "  $SIM"

# 3. Start the simulator and take its port from the listening event. It pings every SERVER_PING_INTERVAL seconds and
# closes a connection that sent nothing for SERVER_IDLE_TIMEOUT seconds (step 6).
log "== starting mmc-sim"
SERVER_PING_INTERVAL=1
SERVER_IDLE_TIMEOUT=2.5
read -r -a sim_args <<<"${MMC_SIM_ARGS:-}"
: >"$SIM_LOG"
coproc MMCSIM {
    exec "$SIM" --port 0 --data-dir "$TMP/mac" --name "E2E Mac" \
        --ping-interval "$SERVER_PING_INTERVAL" --idle-timeout "$SERVER_IDLE_TIMEOUT" \
        ${sim_args[@]+"${sim_args[@]}"} 2>>"$SIM_LOG"
}
# Bash removes MMCSIM and MMCSIM_PID when the coprocess ends; these copies stay valid.
SIM_PID=${MMCSIM_PID:-}
[[ -n $SIM_PID ]] || fail "mmc-sim exited at once"
[[ -n ${MMCSIM[0]:-} && -n ${MMCSIM[1]:-} ]] || fail "mmc-sim exited at once"
exec {SIM_OUT}<&"${MMCSIM[0]}" {SIM_IN}>&"${MMCSIM[1]}"
await_event 30 '{"event":"listening"}'
SIM_PORT="$(printf '%s' "$EVENT" | python3 -c 'import json, sys; print(int(json.loads(sys.stdin.read())["port"]))')" ||
    fail "no port in $EVENT"

# 4. Start Home Control against the simulator's port, on loopback only, with a fresh data directory. Discovery and
# every other device module that reaches the LAN are off (names from Home Control's application.yaml). The Mac adapter
# pings every LIVENESS_INTERVAL seconds and waits LIVENESS_TIMEOUT seconds for each pong. Its pings are rarer than the
# simulator's idle timeout, so they cannot keep the connection open on their own.
log "== starting Home Control"
LIVENESS_INTERVAL=4
LIVENESS_TIMEOUT=2
HC_PORT="$(python3 -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()')"
BASE="http://127.0.0.1:$HC_PORT"
mkdir "$TMP/java-tmp" "$TMP/hc-cwd"
# From an empty directory: Spring Boot also reads application.yaml and config/ from the working directory.
cd "$TMP/hc-cwd"
java -Djava.io.tmpdir="$TMP/java-tmp" -jar "$JAR" \
    --server.address=127.0.0.1 --server.port="$HC_PORT" \
    --home-control.data-dir="$TMP/hc" \
    --home-control.mac.enabled=true --home-control.mac.port="$SIM_PORT" \
    --home-control.mac.liveness-interval="${LIVENESS_INTERVAL}s" \
    --home-control.mac.request-timeout="${LIVENESS_TIMEOUT}s" \
    --home-control.discovery.enabled=false --home-control.ssdp.enabled=false \
    --home-control.upnp.enabled=false --home-control.sonos.enabled=false \
    --home-control.webos.enabled=false --home-control.tizen.enabled=false \
    --home-control.androidtv.enabled=false --home-control.cast.enabled=false \
    >"$HC_LOG" 2>&1 {SIM_IN}>&- {SIM_OUT}<&- &
HC_PID=$!
cd - >/dev/null
deadline=$((SECONDS + 90))
while :; do
    http --max-time 2 -o /dev/null -w '%{http_code}' "$BASE/setup"
    [[ $HTTP_OUT == 200 ]] && break
    alive "$HC_PID" || fail "Home Control exited while starting"
    (( SECONDS < deadline )) || fail "Home Control's /setup did not answer 200 within 90s"
    sleep 0.5
done
log "  $BASE (Mac port $SIM_PORT)"

# 5. Pair from Setup: Home Control dials the simulator, which accepts the prompt; then Home Control connects.
log "== pairing"
# Home Control waits up to its pairing timeout (60 s) for the Mac's answer, then redirects to the new device's
# dashboard. When it did not pair, Setup's page says why: the answer itself before v0.26.0, and since then the page a
# redirect leads to, which says it once, to the browser session that asked. So the redirect is followed with its cookie.
http -S --max-time 75 -L -b '' -o "$TMP/prompt-pair.html" -w '%{http_code} %{url_effective}' \
    --data-urlencode adapter=mac --data-urlencode host=127.0.0.1 --data-urlencode 'name=E2E Mac' \
    "$BASE/setup/prompt-pair"
code=${HTTP_OUT%% *}
location=${HTTP_OUT#* }
DEVICE="$(python3 -c 'import sys, urllib.parse
url = urllib.parse.urlsplit(sys.argv[1])
ids = urllib.parse.parse_qs(url.query).get("device", [])
if url.path != "/" or len(ids) != 1 or not ids[0]:
    sys.exit(1)
print(ids[0])' "$location")" || {
    reason="$(python3 -c 'import html, re, sys
match = re.search(r"<p class=\"error\"[^>]*>([^<]*)</p>", open(sys.argv[1], encoding="utf-8", errors="replace").read())
print(html.unescape(match.group(1)) if match else "", end="")' "$TMP/prompt-pair.html" 2>/dev/null || true)"
    fail "POST /setup/prompt-pair led to $location ($code), not to /?device=<id>${reason:+ (Setup says: $reason)}"
}
[[ $code == 200 ]] || fail "the paired device's dashboard answered $code, not 200"
# The id as it goes into a path segment.
DEVICE_URL="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$DEVICE")"
log "  paired as $DEVICE"
await_event 10 '{"event":"promptShown"}'
await_event 10 '{"event":"paired"}'
await_event 10 '{"event":"connected"}'
follow_events
await_state 10 status CONNECTED

# 6. Pings cross the wire both ways. The simulator closes a connection that sends nothing for SERVER_IDLE_TIMEOUT
# seconds, so staying connected across about ten of its pings means Home Control's WebSocket answered them. Home Control
# drops a connection whose ping goes unanswered for LIVENESS_TIMEOUT seconds, so the two of its pings in the window
# show that the Mac side answers those.
log "== liveness"
await_steady 10 status CONNECTED

# 7. A key from the remote reaches the Mac.
log "== key"
rm -f "$TMP/response.txt"
http -S --max-time 10 -o "$TMP/response.txt" -w '%{http_code}' --data '' "$BASE/devices/$DEVICE_URL/key/DPAD_UP"
[[ $HTTP_OUT == 204 ]] || fail "POST /devices/$DEVICE_URL/key/DPAD_UP answered $HTTP_OUT, not 204: $(response)"
await_event 10 '{"event":"key","key":"DPAD_UP","press":"short"}'

# 8. A link reaches the Mac; mmc-sim prints it without its query.
log "== link"
rm -f "$TMP/response.txt"
http -S --max-time 10 -o "$TMP/response.txt" -w '%{http_code}' --data-urlencode "uri=$LINK" \
    "$BASE/devices/$DEVICE_URL/play"
[[ $HTTP_OUT == 200 ]] || fail "POST /devices/$DEVICE_URL/play answered $HTTP_OUT, not 200: $(response)"
log "  Home Control: $(response)"
await_event 10 '{"event":"openLink","uri":"https://www.youtube.com/watch?\u2026"}'

# 9. The state the Mac reports reaches Home Control.
log "== state"
send_sim '{"command":"state","currentApp":"youtube","power":"on"}'
await_state 10 currentApp youtube

# 10. Forgetting Home Control on the Mac closes the connection, and Home Control knows that it has to pair again.
log "== unpair"
send_sim '{"command":"unpair"}'
await_event 10 '{"event":"unpaired"}'
await_event 10 '{"event":"disconnected"}'
await_state 15 status UNPAIRED

log "e2e ok"
