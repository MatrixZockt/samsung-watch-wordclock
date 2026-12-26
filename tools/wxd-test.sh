#!/bin/sh
# Tests for wxd (tools/wxd.c), the file-change weather trigger.
#
#   sh tools/wxd-test.sh
#
# Builds the PC copy (tmp/wxd-pc) and checks that it runs the update once at
# start, wakes at once when the weather file is written or replaced (also by
# rename, which is how Samsung writes it), ignores other files in the same
# folder, stays quiet when idle (no polling), runs its slow safety pass, takes
# only one copy, and removes its PID file on TERM.
set -u
cd "$(dirname "$0")/.."

[ -x tmp/wxd-pc ] || sh tools/wxd-build.sh pc >/dev/null || exit 1
[ tools/wxd.c -nt tmp/wxd-pc ] && { sh tools/wxd-build.sh pc >/dev/null || exit 1; }

pass=0
fail=0
check() { # name expected actual
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s: expected [%s] got [%s]\n' "$1" "$2" "$3"
  fi
}

W="$PWD/tmp/wxd-pc"
L="$PWD/tmp/wxd-test.$$"
rm -rf "$L"
mkdir -p "$L"
DB="$L/.json.txt"
printf 'a\n' > "$DB"
printf 'echo run >> "%s/runs"\n' "$L" > "$L/run.sh"
: > "$L/runs"

# start: one immediate pass, then quiet (SAFETY=0 = no safety pass)
ART="$L" SAFETY=0 WX_CMD="sh '$L/run.sh'" "$W" "$DB" >/dev/null 2>&1 &
P=$!
sleep 0.6
check "starts with one pass" 1 "$(wc -l < "$L/runs" | tr -d ' ')"
check "pid file written" "$P" "$(cat "$L/.wxswapd.pid" 2>/dev/null)"

# idle for 2 s: no extra runs (no polling)
sleep 2
check "idle: no extra runs" 1 "$(wc -l < "$L/runs" | tr -d ' ')"

# direct write to the weather file wakes it at once
printf 'b\n' > "$DB"
sleep 1.2
check "wakes on file write" 2 "$(wc -l < "$L/runs" | tr -d ' ')"

# replace by rename (Samsung's pattern) wakes it too
printf 'c\n' > "$L/.tmp"
mv "$L/.tmp" "$DB"
sleep 1.2
check "wakes on rename over the file" 3 "$(wc -l < "$L/runs" | tr -d ' ')"

# another file in the same folder must not wake it
printf 'x\n' > "$L/unrelated"
sleep 1.2
check "ignores other files" 3 "$(wc -l < "$L/runs" | tr -d ' ')"

# a second copy exits and changes nothing
ART="$L" SAFETY=0 WX_CMD="sh '$L/run.sh'" "$W" "$DB" >/dev/null 2>&1
check "second copy runs nothing" 3 "$(wc -l < "$L/runs" | tr -d ' ')"

# TERM: removes its PID file and leaves a log line
kill -TERM "$P" 2>/dev/null
sleep 0.5
check "pid file removed on TERM" "no" "$([ -e "$L/.wxswapd.pid" ] && echo yes || echo no)"
check "logs stopped" "yes" "$(grep -q 'stopped' "$L/.wxswapd.log" && echo yes || echo no)"

# safety pass: with SAFETY=2 one extra pass after ~2 s while idle
: > "$L/runs"
rm -f "$L/.wxswapd.log" "$L/.wxswapd.pid"
ART="$L" SAFETY=2 WX_CMD="sh '$L/run.sh'" "$W" "$DB" >/dev/null 2>&1 &
P=$!
sleep 0.6
check "safety: starts with one pass" 1 "$(wc -l < "$L/runs" | tr -d ' ')"
sleep 2.6
N="$(wc -l < "$L/runs" | tr -d ' ')"
check "safety: slow pass ran" "yes" "$([ "$N" -ge 2 ] && echo yes || echo no)"
check "safety: not a fast loop" "yes" "$([ "$N" -le 3 ] && echo yes || echo no)"
kill -TERM "$P" 2>/dev/null
sleep 0.4

# no parent folder: exits with an error, writes nothing to a PID file
ART="$L" SAFETY=0 "$W" "$L/nope/.json.txt" >/dev/null 2>&1
RC=$?
check "missing folder fails" "yes" "$([ "$RC" -ne 0 ] && echo yes || echo no)"

rm -rf "$L"
printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
