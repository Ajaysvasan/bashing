#!/usr/bin/env bash
# Integration tests for tmx.
#
# Everything runs against a private tmux server and private config/state/Claude/Codex
# directories under a temp dir, with fake `claude`, `codex`, editor and `htop` programs.
# Your real tmux sessions, history and conversations are never touched.
#
# Usage: tests/test_tmx.sh            (needs: bash, tmux, jq, flock, python3)

set -uo pipefail

TMX="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/tmx"
T="$(mktemp -d "${TMPDIR:-/tmp}/tmx-test.XXXXXX")"
FAKEBIN="$T/bin"
LOG="$T/launch.log"

export TMUX_TMPDIR="$T/sock" XDG_CONFIG_HOME="$T/config" XDG_STATE_HOME="$T/state"
export CLAUDE_CONFIG_DIR="$T/claude" CODEX_HOME="$T/codex" TMX_EDITOR=fakevim
export TERM=xterm-256color LOG
export PATH="$FAKEBIN:/usr/bin:/bin"
unset TMUX TMUX_PANE
STATE="$XDG_STATE_HOME/tmx"
mkdir -p "$TMUX_TMPDIR" "$FAKEBIN" "$T/ws"
: > "$LOG"

cleanup() { tmux kill-server >/dev/null 2>&1; rm -rf -- "$T"; }
trap cleanup EXIT

# ------------------------------------------------------------------ fakes ---
cat > "$FAKEBIN/claude" <<'EOF'
#!/bin/bash
echo "claude $*" >> "$LOG"
if [[ "${1:-}" == --resume && -n "${2:-}" ]]; then id="$2"; else id="$(cat /proc/sys/kernel/random/uuid)"; fi
mkdir -p "$CLAUDE_CONFIG_DIR/sessions" "$CLAUDE_CONFIG_DIR/projects/p"
printf '{"pid":%s,"sessionId":"%s"}' "$$" "$id" > "$CLAUDE_CONFIG_DIR/sessions/$$.json"
: >> "$CLAUDE_CONFIG_DIR/projects/p/$id.jsonl"
exec -a claude sleep 100000
EOF
cat > "$FAKEBIN/codex" <<'EOF'
#!/bin/bash
echo "codex $*" >> "$LOG"
if [[ "${1:-}" == resume && -n "${2:-}" ]]; then id="$2"; else id="$(cat /proc/sys/kernel/random/uuid)"; fi
d="$CODEX_HOME/sessions/2026/12/11"; mkdir -p "$d"
exec 7>>"$d/rollout-2026-12-11T00-00-00-$id.jsonl"
exec -a codex sleep 100000
EOF
cat > "$FAKEBIN/fakevim" <<'EOF'
#!/bin/bash
echo "fakevim $*" >> "$LOG"
exec -a fakevim sleep 100000
EOF
cat > "$FAKEBIN/fakebrowser" <<'EOF'
#!/bin/bash
echo "fakebrowser $*" >> "$LOG"
EOF
chmod +x "$FAKEBIN"/*
ln -s "$(command -v sleep)" "$FAKEBIN/htop"    # a "restorable" program whose argv we can see
ln -s "$(command -v sleep)" "$FAKEBIN/mysrv"   # a program that is not in restorable_commands

# A real pseudo-terminal, for tests that need an attached tmux client.
cat > "$T/ptyrun.py" <<'EOF'
import fcntl, os, pty, select, struct, sys, termios
pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 200, 0, 0))
    os.execvp(sys.argv[1], sys.argv[1:])
while True:
    try:
        r, _, _ = select.select([fd], [], [], 1)
        if r and not os.read(fd, 65536):
            break
    except OSError:
        break
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
EOF

# Private tmux server: clean shells (no rc files) with the fakes first in PATH.
cat > "$T/tmux.conf" <<EOF
set -g exit-empty off
set -g default-command "env PATH='$FAKEBIN:/usr/bin:/bin' bash --norc --noprofile"
EOF
tmux -f "$T/tmux.conf" start-server

# ---------------------------------------------------------------- helpers ---
PASS=0 FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  \e[32mok\e[0m    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \e[31mFAIL\e[0m  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/        /'; }
section() { printf '\n\e[1m%s\e[0m\n' "$1"; }

# t <args...>: run tmx detached from any terminal; sets OUT and RC
t()    { OUT="$("$TMX" "$@" 2>&1 </dev/null)"; RC=$?; }
# t_in <stdin> <args...>
t_in() { local input="$1"; shift; OUT="$(printf '%s\n' "$input" | "$TMX" "$@" 2>&1)"; RC=$?; }

expect() { # expect <description> <rc> [substring]
  if [[ "$RC" != "$2" ]]; then bad "$1" "expected exit $2, got $RC. Output:"$'\n'"$OUT"; return; fi
  if [[ -n "${3:-}" && "$OUT" != *"$3"* ]]; then bad "$1" "output lacks '$3'. Output:"$'\n'"$OUT"; return; fi
  ok "$1"
}
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
wait_for() { # wait_for <seconds> <command...>
  local end=$((SECONDS + $1)); shift
  until "$@"; do (( SECONDS >= end )) && return 1; sleep 0.1; done
}
exists()     { tmux list-sessions -F '#{session_name}' 2>/dev/null | grep -qxF -- "$1"; }
not_exists() { ! exists "$1"; }
n_sessions() { tmux list-sessions 2>/dev/null | wc -l; }
hist_lines() { local n; n="$(grep -c . "$STATE/history.jsonl" 2>/dev/null)"; echo "${n:-0}"; }
sid_of()     { tmux list-sessions -F '#{session_id} #{session_name}' | awk -v n="$1" '$2 == n {print $1}'; }
pane_cmds()  { tmux list-panes -s -t "$(sid_of "$1")" -F '#{pane_current_command}' | tr '\n' ' '; }
client_session() { tmux list-clients -F '#{client_session}' 2>/dev/null | head -n 1; }
start_client() { python3 "$T/ptyrun.py" tmux attach-session -t "$1" >/dev/null 2>&1 & CLIENT_PID=$!; wait_for 5 test -n "$(tmux list-clients 2>/dev/null)"; }
stop_client()  { tmux detach-client -a >/dev/null 2>&1; tmux list-clients -F '#{client_tty}' 2>/dev/null | xargs -r -n1 tmux detach-client -t >/dev/null 2>&1; wait "$CLIENT_PID" 2>/dev/null; }
type_in() { tmux send-keys -t "$1" -l -- "$2"; tmux send-keys -t "$1" Enter; }
export TMX_NO_ATTACH=1   # most tests create sessions without attaching

# ============================================================== tests ===

section "help"
t help;               expect "tmx help prints the overview" 0 "Create sessions:"
t -h;                 expect "tmx -h is an alias" 0 "Manage sessions:"
t --help;             expect "tmx --help is an alias" 0 "History:"
for c in start save restore history make-session browser list attach kill last; do
  t help "$c";        expect "tmx help $c" 0 "Usage:"
done
t start --help;       expect "tmx start --help shows start help" 0 "--dashboard"
t help bogus;         expect "help for an unknown command fails with usage code" 2 "unknown command"
OUT="$("$TMX" 2>&1)"; RC=$?; expect "no arguments shows help and exits 2" 2 "Usage:"

section "storage (XDG, permissions)"
t list
check "config.json created under XDG_CONFIG_HOME" test -f "$XDG_CONFIG_HOME/tmx/config.json"
check "config.json is valid JSON" jq -e .restorable_commands "$XDG_CONFIG_HOME/tmx/config.json" >/dev/null
check "history.jsonl created under XDG_STATE_HOME" test -f "$STATE/history.jsonl"
check "state dir is private (700)"   test "$(stat -c %a "$STATE")" = 700
check "sessions dir is private (700)" test "$(stat -c %a "$STATE/sessions")" = 700
check "history file is private (600)" test "$(stat -c %a "$STATE/history.jsonl")" = 600

section "empty state and nonexistent sessions"
t list;               expect "list with no sessions is friendly" 0 "No active tmux sessions"
check "list does not leak raw tmux errors" bash -c '[[ "$1" != *"no server running"* && "$1" != *"error connecting"* ]]' _ "$OUT"
t history;            expect "history when empty" 0 "History is empty"
t last;               expect "last with empty history fails clearly" 1 "No history yet"
t last~3;             expect "last~3 with empty history fails clearly" 1 "No history yet"
t attach ghost;       expect "attach to nonexistent session" 1 "tmx list"
t kill ghost --force; expect "kill nonexistent session" 1 "No running session named 'ghost'"
t save ghost;         expect "save nonexistent session" 1 "No running session"
t restore ghost;      expect "restore with no saved config" 1 "No saved configuration for 'ghost'"

section "invalid arguments"
mkdir -p "$T/ws/plain"
t start;                                   expect "start without arguments" 2 "needs a session name"
t start a.b "$T/ws/plain";                 expect "start rejects '.' in names" 2 "does not allow"
t start x "$T/ws/plain" --bogus;           expect "start rejects unknown flags" 2 "Unknown option '--bogus'"
t start x "$T/ws/plain" --claude --claude-resume; expect "--claude with --claude-resume" 2 "not both"
t start x "$T/ws/plain" --code;            expect "--code without a value" 2 "--code needs"
t start x "$T/ws/nope";                    expect "start with a missing root" 1 "does not exist"
t kill;                                    expect "kill without a name" 2 "needs a session name"
t kill x --bogus;                          expect "kill with an unknown flag" 2 "Unknown option"
t kill x y;                                expect "kill with two names" 2 "Unexpected argument"
t restore x --force;                       expect "restore rejects --force" 2 "Unknown option"
t history abc;                             expect "history with a bad count" 2 "Invalid history count"
t history 0;                               expect "history 0" 2 "Invalid history count"
t last~0;                                  expect "last~0" 2 "Invalid count"
t last~x;                                  expect "last~x" 2 "Invalid count"
t frobnicate;                              expect "unknown command" 2 "Unknown command"
check "failed commands were not recorded" test "$(hist_lines)" = 0

section "start (paths with spaces, all flags)"
ROOT="$T/ws/atlas root"; mkdir -p "$ROOT/src dir" "$ROOT/docs"
t start session atlas "$ROOT" --code "src dir" --editor --dashboard --claude --codex
expect "start session atlas with every flag" 0 "Created session 'atlas'"
check "session atlas exists" exists atlas
check "one window per tool, then the dashboard" test "$(tmux list-windows -t "$(sid_of atlas)" -F '#{window_name}' | tr '\n' ' ')" = "editor claude codex dashboard "
check "tool windows are not split" test "$(tmux list-windows -t "$(sid_of atlas)" -F '#{window_name}=#{window_panes}' | tr '\n' ' ')" = "editor=1 claude=1 codex=1 dashboard=3 "
check "dashboard: left pane is full height" test "$(tmux list-panes -t "$(sid_of atlas):dashboard" -F '#{pane_left} #{pane_top} #{pane_height} #{window_height}' | awk '$1==0 && $2==0 && $3==$4' | wc -l)" = 1
check "dashboard: right side split into top and bottom" test "$(tmux list-panes -t "$(sid_of atlas):dashboard" -F '#{pane_left}' | awk '$1>0' | wc -l)" = 2
check "session opens on the first (editor) window" test "$(tmux display -p -t "$(sid_of atlas)" '#{window_name}')" = editor
check "panes start in the --code dir (with spaces)" test "$(tmux list-panes -t "$(sid_of atlas)" -F '#{pane_current_path}' | sort -u)" = "$ROOT/src dir"
wait_for 5 bash -c '[[ "$(tmux list-windows -t "$1" -F "#{window_name}=#{pane_current_command}" | tr "\n" " ")" == "editor=fakevim claude=claude codex=codex dashboard=bash " ]]' _ "$(sid_of atlas)"
check "editor, claude and codex run in their windows" test "$(tmux list-windows -t "$(sid_of atlas)" -F '#{window_name}=#{pane_current_command}' | tr '\n' ' ')" = "editor=fakevim claude=claude codex=codex dashboard=bash "
check "history recorded the start command" test "$(hist_lines)" = 1
check "history keeps the command as typed (with 'session')" test "$(tail -n1 "$STATE/history.jsonl" | jq -r '.argv[0:2] | join(" ")')" = "start session"
check "history replay form has absolute --code path" test "$(tail -n1 "$STATE/history.jsonl" | jq -r '.replay[4]')" = "$ROOT/src dir"

N="$(n_sessions)"
t start atlas "$ROOT";                     expect "starting a running session does not duplicate it" 0 "already running"
check "no extra session was created" test "$(n_sessions)" = "$N"

t start forge "$T/ws/plain" --claude;      expect "start forge --claude" 0 "Created session 'forge'"
check "forge is a single unsplit claude window" test "$(tmux list-panes -s -t "$(sid_of forge)" -F '#{window_name}' | tr '\n' ' ')" = "claude "
t start bare "$T/ws/plain";                expect "start with no flags" 0 "Created session 'bare'"
check "no flags: one shell window, one pane" test "$(tmux list-panes -s -t "$(sid_of bare)" | wc -l)" = 1
t kill bare --force
PATH=/usr/bin:/bin t start noclaude "$T/ws/plain" --claude
expect "start with a missing claude binary fails clearly" 1 "'claude' is required"
check "no session was created for it" not_exists noclaude

section "make-session collisions"
t make-session newproj "$T/ws" --editor;   expect "make-session creates the project" 0 "Created project directory"
check "directory created" test -d "$T/ws/newproj"
t make-session newproj "$T/ws";            expect "existing directory is a collision" 1 "name collision"
check "collision message names the directory" bash -c '[[ "$1" == *"A directory already exists"* ]]' _ "$OUT"
t make-session atlas "$T/ws/plain";        expect "running session name is a collision" 1 "tmux session named 'atlas' is already running"
check "nothing was created on collision" test ! -e "$T/ws/plain/atlas"
t make-session bad "$T/ws" --bogus;        expect "make-session validates flags first" 2 "Unknown option"
check "no directory created for invalid flags" test ! -e "$T/ws/bad"

section "list"
t list;                                    expect "list shows sessions" 0 "NAME"
check "list has the root column" bash -c '[[ "$1" == *"atlas root"* ]]' _ "$OUT"
check "list shows atlas with 4 windows and 6 panes" bash -c 'grep -E "^atlas .* 4 +6 +detached +no$" <<<"$1" >/dev/null' _ "$OUT"

section "history"
t history;                                 expect "history lists entries" 0 "WHEN"
check "newest entry is first (index 1 = make-session)" bash -c 'grep -E "^ *1 .*make-session newproj" <<<"$1" >/dev/null' _ "$OUT"
t history 1;                               expect "history 1 shows only one entry" 0 "make-session"
check "history 1 hides older entries" bash -c '[[ "$1" != *"start session atlas"* ]]' _ "$OUT"
t history 99;                              expect "history N larger than history" 0 "only 5 entries recorded"
check "viewing history is not recorded" test "$(hist_lines)" = 5

section "save"
SID="$(sid_of atlas)"
tmux new-window -d -t "$SID:" -n logs -c "$ROOT/docs"
W2="$(tmux list-windows -t "$SID" -F '#{window_id} #{window_name}' | awk '$2=="logs"{print $1}')"
P1="$(tmux split-window -d -t "$W2" -c "$ROOT/docs" -P -F '#{pane_id}')"
P2="$(tmux split-window -d -h -t "$P1" -c "$ROOT" -P -F '#{pane_id}')"
tmux select-layout -t "$W2" main-vertical >/dev/null; tmux resize-pane -t "$P2" -x 20
type_in "$P1" "htop 99999"; type_in "$P2" "mysrv 77777"
tmux select-window -t "$W2"; tmux select-pane -t "$P1"
wait_for 5 bash -c '[[ "$(tmux display -p -t "$1" "#{pane_current_command}")" == htop && "$(tmux display -p -t "$2" "#{pane_current_command}")" == mysrv ]]' _ "$P1" "$P2"
CLAUDE_ID="$(jq -r .sessionId "$CLAUDE_CONFIG_DIR"/sessions/*.json | head -n1)"
t save atlas;                              expect "save atlas" 0 "Saved 'atlas' (5 windows, 9 panes)"
check "save notes the program it will not relaunch" bash -c '[[ "$1" == *"mysrv"* ]]' _ "$OUT"
F="$STATE/sessions/atlas.json"
check "saved file exists and is private (600)" test "$(stat -c %a "$F")" = 600
check "saved: name, root, 5 windows" jq -e --arg r "$ROOT" '.name == "atlas" and .root == $r and (.windows | length) == 5' "$F" >/dev/null
check "saved: original creation command" jq -e '.creation_command.argv[0:3] == ["start","session","atlas"]' "$F" >/dev/null
check "saved: window name 'logs' is fixed (not auto)" jq -e '(.windows[] | select(.name == "logs")).auto_name == false' "$F" >/dev/null
check "saved: layouts and pane geometry" jq -e 'all(.windows[]; (.layout | length) > 0) and all(.windows[].panes[]; .width > 0 and .height > 0)' "$F" >/dev/null
check "saved: editor pane" jq -e '.features.editor and .windows[0].panes[0].launch == {kind: "editor", command: "fakevim ."}' "$F" >/dev/null
check "saved: claude conversation id" jq -e --arg id "$CLAUDE_ID" '.features.claude == [{mode: "fresh", conversation_id: $id}]' "$F" >/dev/null
check "saved: codex conversation id (from its open rollout file)" jq -e '.features.codex[0].conversation_id | test("^[0-9a-f-]{36}$")' "$F" >/dev/null
check "saved: manually started htop with its arguments" jq -e '[(.windows[] | select(.name == "logs")).panes[].launch | select(. != null)] == [{kind: "command", argv: ["htop", "99999"]}]' "$F" >/dev/null
check "saved: unknown program is not relaunched" jq -e '[(.windows[] | select(.name == "logs")).panes[] | select(.running == "mysrv") | .launch] == [null]' "$F" >/dev/null
check "saved: selected window and pane" jq -e '.selected.window_index == (.windows[] | select(.name == "logs")).index and .selected.pane_index == ([(.windows[] | select(.name == "logs")).panes[] | select(.current_command == "htop") | .index][0])' "$F" >/dev/null
check "saved: timestamps" jq -e '(.created_at | length) > 0 and (.modified_at | length) > 0' "$F" >/dev/null
CREATED="$(jq -r .created_at "$F")"; BEFORE="$(cat "$F")"

t_in "n" save atlas;                       expect "save asks before overwriting; 'n' aborts" 1 "Aborted"
check "file unchanged after declining" test "$(cat "$F")" = "$BEFORE"
sleep 1
t_in "y" save atlas;                       expect "answering 'y' overwrites" 0 "Saved 'atlas'"
check "created_at kept, modified_at updated" jq -e --arg c "$CREATED" '.created_at == $c and .modified_at != $c' "$F" >/dev/null
t save atlas --force;                      expect "save --force skips the question" 0 "Saved 'atlas'"
check "saving is not recorded in history" test "$(hist_lines)" = 5
t list;                                    check "list shows atlas as saved" bash -c 'grep -E "^atlas .*yes$" <<<"$1" >/dev/null' _ "$OUT"

section "kill"
t_in "n" kill atlas;                       expect "kill asks first; 'n' aborts" 1 "Aborted"
check "atlas still running" exists atlas
N="$(n_sessions)"
t_in "y" kill atlas;                       expect "kill with 'y'" 0 "Killed session 'atlas'"
check "only atlas was killed" test "$(n_sessions)" = $((N - 1))
check "atlas is gone" not_exists atlas
check "saved configuration kept" test -f "$F"
check "project directory kept" test -d "$ROOT/src dir"
t kill forge --force;                      expect "kill --force" 0 "Killed session 'forge'"
t list;                                    expect "list mentions saved, stopped sessions" 0 "Saved but not running: atlas"

section "restore"
: > "$LOG"
t restore atlas --detach;                  expect "restore atlas --detach" 0 "Restored 'atlas' (5 windows, 9 panes)"
SID="$(sid_of atlas)"
check "5 windows, named as saved" test "$(tmux list-windows -t "$SID" -F '#{window_name}' | tr '\n' ' ')" = "editor claude codex dashboard logs "
check "window 'logs' restored by name" bash -c 'tmux list-windows -t "$1" -F "#{window_name}" | grep -qx logs' _ "$SID"
check "pane directories restored" test "$(tmux list-panes -s -t "$SID" -F '#{pane_current_path}' | tr '\n' '|')" = "$(jq -r '[.windows[].panes[].cwd] | join("|")' "$F")|"
check "pane geometry restored exactly" test "$(tmux list-panes -s -t "$SID" -F '#{pane_left},#{pane_top},#{pane_width},#{pane_height}' | tr '\n' ' ')" = "$(jq -r '[.windows[].panes[] | "\(.left),\(.top),\(.width),\(.height)"] | join(" ")' "$F") "
wait_for 5 bash -c 'grep -q "^claude" "$1" && grep -q "^codex" "$1" && grep -q "^fakevim" "$1"' _ "$LOG"
check "claude resumed the saved conversation" grep -qx "claude --resume $CLAUDE_ID" "$LOG"
check "codex resumed the saved conversation" grep -qE '^codex resume [0-9a-f-]{36}$' "$LOG"
check "editor relaunched" grep -qx "fakevim ." "$LOG"
wait_for 5 bash -c '[[ "$(tmux list-panes -s -t "$1" -F "#{pane_current_command}" | grep -c htop)" == 1 ]]' _ "$SID"
check "htop relaunched; mysrv pane is a shell" test "$(tmux list-panes -t "$SID:logs" -F '#{pane_current_command}' | sort | tr '\n' ' ')" = "bash bash htop "
check "selected window restored" test "$(tmux display -p -t "$SID" '#{window_name}')" = logs
check "selected pane restored" test "$(tmux display -p -t "$SID" '#{pane_current_command}')" = htop
check "restore was recorded in history" test "$(tail -n1 "$STATE/history.jsonl" | jq -c .replay)" = '["restore","atlas","--detach"]'
N="$(n_sessions)"
t restore atlas --detach;                  expect "restoring a running session does not duplicate" 0 "already running"
check "session count unchanged" test "$(n_sessions)" = "$N"
t save atlas --force >/dev/null;           check "a restored session can be saved again (tags kept)" jq -e --arg id "$CLAUDE_ID" '.features.claude[0].conversation_id == $id and .creation_command.argv[0] == "start"' "$F" >/dev/null

section "restore: broken and degraded configurations"
SDIR="$STATE/sessions"
printf '{ this is not json' > "$SDIR/broken.json"
N="$(n_sessions)"
t restore broken;                          expect "corrupted JSON is reported" 1 "corrupted (not valid JSON)"
check "no session created for corrupted config" test "$(n_sessions)" = "$N"
echo '{"schema":1,"name":"shape","root":"/tmp","windows":[]}' > "$SDIR/shape.json"
t restore shape;                           expect "invalid structure is reported" 1 "unexpected structure"
jq '.name = "other"' "$F" > "$SDIR/renamed.json"
t restore renamed;                         expect "name mismatch inside the file is rejected" 1 "unexpected structure"

jq '.name = "badlayout" | (.windows[] | select(.name == "logs")).layout = "garbage"' "$F" > "$SDIR/badlayout.json"
t restore badlayout --detach;              expect "invalid layout falls back to tiled" 0 "using a tiled layout"
check "badlayout still has 9 panes" test "$(tmux list-panes -s -t "$(sid_of badlayout)" | wc -l)" = 9

jq --arg gone "$T/ws/vanished" '.name = "gonedir" | (.windows[] | select(.name == "logs")).panes[0].cwd = $gone' "$F" > "$SDIR/gonedir.json"
t restore gonedir --detach;                expect "missing pane directory falls back to root" 0 "no longer exists"
jq --arg gone "$T/ws/vanished" '.name = "goneroot" | .root = $gone' "$F" > "$SDIR/goneroot.json"
t restore goneroot;                        expect "missing project root is an error" 1 "no longer exists"
check "no session for missing root" not_exists goneroot

jq '.name = "noapps"' "$F" > "$SDIR/noapps.json"
PATH=/usr/bin:/bin t restore noapps --detach
expect "missing claude/codex degrade to shells" 0 "'claude' is not installed"
check "missing codex reported too" bash -c '[[ "$1" == *"'"'"'codex'"'"' is not installed"* ]]' _ "$OUT"

jq '.name = "toosmall" | .windows = [.windows[0] | .width = 4 | .height = 3 | .panes = [range(40) as $i | .panes[0] | .index = $i | .active = false]]' "$F" > "$SDIR/toosmall.json"
N="$(n_sessions)"
t restore toosmall;                        expect "failure while building is reported" 1 "partially created session was removed"
check "partial session cleaned up" not_exists toosmall
check "other sessions untouched" test "$(n_sessions)" = "$N"

tmux new-session -d -s 'a/b c' -c "$T/ws/plain"
t save 'a/b c';                            expect "save a name with '/' and a space" 0 "Saved 'a/b c'"
check "stored inside sessions dir, encoded" test -f "$SDIR/a%2Fb%20c.json"
check "nothing written outside the sessions dir" test ! -e "$STATE/a" -a ! -e "$SDIR/a"
tmux kill-session -t "$(sid_of 'a/b c')"
t restore 'a/b c' --detach;                expect "restore that name" 0 "Restored 'a/b c'"

section "history: special characters, replay, concurrency"
WEIRD="$T/ws/we'ird \"dir\" \$HOME *"
mkdir -p "$WEIRD"
t start weird "$WEIRD" --editor;           expect "start with quotes, \$ and * in the path" 0 "Created session 'weird'"
check "history stores the path byte-for-byte" test "$(tail -n1 "$STATE/history.jsonl" | jq -r '.replay[2]')" = "$WEIRD"
t history 1;                               check "history display quotes the path" bash -c '[[ "$1" == *"'"'"'"* ]]' _ "$OUT"
t kill weird --force
H="$(hist_lines)"
t last;                                    expect "tmx last replays it" 0 "Created session 'weird'"
check "replayed in the right directory" test "$(tmux display -p -t "$(sid_of weird)" '#{pane_current_path}')" = "$WEIRD"
check "replay did not add history" test "$(hist_lines)" = "$H"

for s in r1 r2 r3; do mkdir -p "$T/ws/$s dir"; t start "$s" "$T/ws/$s dir"; done
for s in r1 r2 r3; do t kill "$s" --force; done
H="$(hist_lines)"
t last~3;                                  expect "last~3 replays three commands" 0 "Created session 'r3'"
check "all three sessions exist" bash -c 'for s in r1 r2 r3; do tmux has-session -t "=$s" || exit 1; done'
check "replayed oldest first" bash -c '[[ "$1" == *r1*r2*r3* ]]' _ "$(grep -o "Created session '[^']*'" <<<"$OUT" | tr '\n' ' ')"
check "last~3 did not add history" test "$(hist_lines)" = "$H"
t last~999;                                expect "last~N beyond history fails clearly" 1 "only"

rm -rf "$T/ws/r2 dir"; for s in r1 r2 r3; do t kill "$s" --force; done
t last~3;                                  expect "one failing replay does not stop the others" 1 "1 of 3 replayed command(s) failed"
check "r1 and r3 still replayed" bash -c 'tmux has-session -t =r1 && tmux has-session -t =r3'
mkdir -p "$T/ws/r2 dir"

H="$(hist_lines)"
mkdir -p "$T/ws/conc"
for i in $(seq 1 15); do "$TMX" start "c$i" "$T/ws/conc" >/dev/null 2>&1 & done; wait
check "15 concurrent starts -> 15 new history lines" test "$(hist_lines)" = $((H + 15))
check "every history line is valid JSON" bash -c 'jq -c . "$1" >/dev/null' _ "$STATE/history.jsonl"
jq '.history_limit = 5' "$XDG_CONFIG_HOME/tmx/config.json" > "$T/cfg" && mv "$T/cfg" "$XDG_CONFIG_HOME/tmx/config.json"
for i in $(seq 16 25); do "$TMX" start "c$i" "$T/ws/conc" >/dev/null 2>&1 & done; wait
check "history_limit trims under concurrency" test "$(hist_lines)" = 5
check "trimmed history is still valid JSON" bash -c 'jq -c . "$1" >/dev/null' _ "$STATE/history.jsonl"
check "history file still private after rewrite" test "$(stat -c %a "$STATE/history.jsonl")" = 600
echo 'garbage line' >> "$STATE/history.jsonl"
t history;                                 expect "corrupted history lines are skipped with a warning" 0 "Skipped 1 corrupted line"

t_in "n" history clear;                    expect "history clear asks; 'n' aborts" 1 "Aborted"
check "history kept" test "$(hist_lines)" -gt 0
t_in "y" history clear;                    expect "history clear with 'y'" 0 "History cleared"
check "history is empty" test "$(hist_lines)" = 0
t history clear --force;                   expect "clear on empty history" 0 "already empty"
for i in $(seq 16 25); do tmux kill-session -t "=c$i" 2>/dev/null; done
for i in $(seq 1 15); do tmux kill-session -t "=c$i" 2>/dev/null; done

section "terminal attach and inside-tmux behaviour"
unset TMX_NO_ATTACH
tmux new-session -d -s keeper -c "$T/ws/plain"
start_client keeper
check "test client attached to keeper" test "$(client_session)" = keeper
KP="$(tmux display -p -t "$(sid_of keeper)" '#{pane_id}')"
type_in "$KP" "$(printf '%q' "$TMX") attach forge 2>&1; echo rc=\$?"
wait_for 3 bash -c 'tmux capture-pane -p -t "$1" | grep -qE "^rc=[0-9]"' _ "$KP"
check "attach to missing session from inside tmux fails cleanly" bash -c 'out="$(tmux capture-pane -p -t "$1")"; [[ "$out" == *"No running session named '"'"'forge'"'"'"* ]] && grep -qx "rc=1" <<<"$out"' _ "$KP"
type_in "$KP" "clear; $(printf '%q' "$TMX") attach atlas"
wait_for 5 test "$(client_session)" = atlas
check "inside tmux, attach switches the client (switch-client)" test "$(client_session)" = atlas
check "no nested tmux client in the pane" test "$(tmux display -p -t "$KP" '#{pane_current_command}')" = bash
type_in "$KP" "clear; $(printf '%q' "$TMX") attach keeper 2>&1"
wait_for 5 test "$(client_session)" = keeper
type_in "$KP" "$(printf '%q' "$TMX") attach keeper 2>&1"
wait_for 3 bash -c '[[ "$(tmux capture-pane -p -t "$1")" == *"already in session"* ]]' _ "$KP"
check "attach to the current session says so" bash -c '[[ "$(tmux capture-pane -p -t "$1")" == *"already in session"* ]]' _ "$KP"
mkdir -p "$T/ws/inside"
type_in "$KP" "clear; $(printf '%q' "$TMX") start inside $(printf '%q' "$T/ws/inside") --claude"
wait_for 5 test "$(client_session)" = inside
check "start from inside tmux switches to the new session" test "$(client_session)" = inside
check "start from inside tmux did not nest" test "$(tmux display -p -t "$KP" '#{pane_current_command}')" = bash
stop_client

export TMX_NO_ATTACH=1
t start r1 "$T/ws/r1 dir"; t start r3 "$T/ws/r3 dir"; t kill r1 --force; t kill r3 --force
unset TMX_NO_ATTACH
python3 "$T/ptyrun.py" "$TMX" last~2 >/dev/null 2>&1 &
RPID=$!
wait_for 8 test "$(client_session)" = r3
check "outside tmux, last~2 replays without blocking, then attaches to the final session" bash -c 'tmux has-session -t =r1 && [[ "$(tmux list-clients -F "#{client_session}")" == r3 ]]'
tmux detach-client -a >/dev/null 2>&1; tmux list-clients -F '#{client_tty}' | xargs -r -n1 tmux detach-client -t >/dev/null 2>&1; wait "$RPID" 2>/dev/null
export TMX_NO_ATTACH=1

section "browser"
t browser nosuchbrowser;                   expect "unknown browser fails clearly" 1 "was not found"
t browser fakebrowser "https://example.com/a b"; expect "custom browser command" 0 "Opened fakebrowser"
wait_for 3 grep -qx "fakebrowser https://example.com/a b" "$LOG"
check "browser received the URL argument intact" grep -qx "fakebrowser https://example.com/a b" "$LOG"

# ---------------------------------------------------------------- summary ---
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
