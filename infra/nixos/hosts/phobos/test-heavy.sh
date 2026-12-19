#!/usr/bin/env bash
# The sh -c scripts expand their own positional parameters.
# shellcheck disable=SC2016
# Run under timeout with the candidate heavy on PATH and an idle user manager.
set -euo pipefail

expect_exit() {
  local expected=$1 result=0
  shift
  "$@" || result=$?
  if [[ $result != "$expected" ]]; then
    echo "expected $expected, got $result from $*" >&2
    exit 1
  fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unset CARGO_BUILD_JOBS RAYON_NUM_THREADS RUST_TEST_THREADS XDG_RUNTIME_DIR
expect_exit 42 heavy -- sh -ec '
  grep -q /heavy.slice/heavy-job.scope /proc/self/cgroup
  group=$(cut -d: -f3 /proc/self/cgroup)
  test "$(cat "/sys/fs/cgroup$group/memory.high")" = 4294967296
  test "$CARGO_BUILD_JOBS:$RAYON_NUM_THREADS:$RUST_TEST_THREADS" = 4:4:2
  target=release
  test "${target}" = release
  heavy --try test "$1" = "two words"
  exit 42
' sh "two words"

heavy --runtime 15 --label holder sh -c 'touch "$1"; exec sleep 12' sh "$tmp/ready" 2>"$tmp/holder.log" &
holder=$!
until [[ -f $tmp/ready ]]; do sleep 0.05; done
status=$(heavy status)
grep -q 'Description=holder' <<<"$status"
grep -qx 'MemoryHigh=4294967296' <<<"$status"
grep -q 'Scope memory: peak=' <<<"$status"
expect_exit 75 heavy --try true
expect_exit 75 heavy --wait 1 true
heavy touch "$tmp/cancelled" &
waiter=$!
sleep 0.3
kill -TERM "$waiter"
expect_exit 143 wait "$waiter"
expect_exit 75 heavy --try true
kill -HUP "$holder"
expect_exit 129 wait "$holder"
grep -q 'last sample: peak=' "$tmp/holder.log"
heavy --wait 25 true
test ! -e "$tmp/cancelled"

# Losing the supervisor releases its fd, but the live scope still excludes us.
heavy --runtime 10 sh -c 'touch "$1"; sleep 2; touch "$2"' sh "$tmp/start" "$tmp/end" &
holder=$!
until [[ -f $tmp/start ]]; do sleep 0.05; done
kill -KILL "$holder"
expect_exit 137 wait "$holder"
expect_exit 75 heavy --try true
heavy --wait 25 test -f "$tmp/end"

# A child left behind by a successful command must not occupy the next slot.
heavy sh -c 'sleep 10 &'
heavy --try true
expect_exit 143 heavy --runtime 1 sleep 10
heavy --try true
