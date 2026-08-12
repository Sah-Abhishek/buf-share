#!/usr/bin/env bash
# End-to-end tests. Each scenario spawns real headless Neovim processes that
# talk to each other over loopback TCP.
#
#   ./tests/run.sh
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SHARE_PLUGIN_DIR="$DIR"
PEER="$DIR/tests/peer.lua"
fail=0

pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=1; }

# Headless nvim writes CRLF when stdout is not a tty, so strip CR before
# matching the line-anchored markers.
extract() { tr -d '\r' < "$1" | sed -n "/^$2_BEGIN$/,/^$2_END$/p" | sed '1d;$d'; }

# --------------------------------------------------------------------------
echo "1. bidirectional sync between two peers"
export SHARE_TEST_PORT=7801 SHARE_TEST_SECRET=s3cr3t
SHARE_ROLE=host SHARE_LABEL=HOST SHARE_EDIT_AT=1500 SHARE_EDIT_TEXT="from HOST" \
  SHARE_TOTAL=5000 nvim -l "$PEER" >/tmp/t1h.out 2>&1 &
h=$!
SHARE_ROLE=client SHARE_LABEL=CLIENT SHARE_START_AT=500 SHARE_EDIT_AT=2800 \
  SHARE_EDIT_TEXT="from CLIENT" SHARE_TOTAL=4200 nvim -l "$PEER" >/tmp/t1c.out 2>&1
wait $h
a=$(extract /tmp/t1h.out HOST); b=$(extract /tmp/t1c.out CLIENT)
[[ "$a" == "$b" ]] && pass "buffers converged" || fail "diverged:\n$a\n--\n$b"
grep -q "from CLIENT" <<<"$a" && pass "client edit reached host" || fail "client edit lost"
grep -q "from HOST" <<<"$b" && pass "host edit reached client" || fail "host edit lost"

# --------------------------------------------------------------------------
echo "2. wrong secret is rejected"
export SHARE_TEST_PORT=7802
SHARE_TEST_SECRET=correct-horse SHARE_ROLE=host SHARE_LABEL=HOST SHARE_TOTAL=3000 \
  nvim -l "$PEER" >/tmp/t2h.out 2>&1 &
h=$!
SHARE_TEST_SECRET=wrong-password SHARE_ROLE=client SHARE_LABEL=BAD SHARE_START_AT=500 \
  SHARE_EDIT_AT=1500 SHARE_EDIT_TEXT="intruder was here" SHARE_TOTAL=2500 \
  nvim -l "$PEER" >/tmp/t2c.out 2>&1
wait $h
grep -q "wrong secret" /tmp/t2h.out && pass "host rejected the peer" || fail "no rejection logged"
extract /tmp/t2h.out HOST | grep -q "intruder" \
  && fail "intruder text leaked into host buffer" || pass "host buffer unpolluted"

# --------------------------------------------------------------------------
echo "3. host relays between peers that never connect to each other"
export SHARE_TEST_PORT=7803 SHARE_TEST_SECRET=team-secret
SHARE_ROLE=host SHARE_LABEL=HOST SHARE_EDIT_AT=1500 SHARE_EDIT_TEXT="from HOST" \
  SHARE_TOTAL=6000 nvim -l "$PEER" >/tmp/t3h.out 2>&1 &
h=$!
SHARE_ROLE=client SHARE_LABEL=CLIENTA SHARE_START_AT=500 SHARE_EDIT_AT=2500 \
  SHARE_EDIT_TEXT="from CLIENT-A" SHARE_TOTAL=5500 nvim -l "$PEER" >/tmp/t3a.out 2>&1 &
a=$!
SHARE_ROLE=client SHARE_LABEL=CLIENTB SHARE_START_AT=800 SHARE_TOTAL=5500 \
  nvim -l "$PEER" >/tmp/t3b.out 2>&1
wait $h $a
extract /tmp/t3b.out CLIENTB | grep -q "from CLIENT-A" \
  && pass "peer A's edit relayed to peer B" || fail "relay failed"
[[ "$(extract /tmp/t3h.out HOST)" == "$(extract /tmp/t3b.out CLIENTB)" ]] \
  && pass "all three converged" || fail "three-way divergence"

# --------------------------------------------------------------------------
echo "4. syncing a real file buffer (:ShareHostBuf / :ShareJoinBuf)"
export SHARE_TEST_PORT=7804 SHARE_TEST_SECRET=filetest
tmp=$(mktemp -d)
printf 'package main\n\nfunc main() {\n}\n' > "$tmp/host_copy.go"
printf 'package main\n\nfunc main() {\n}\n' > "$tmp/client_copy.go"
SHARE_ROLE=host SHARE_LABEL=HOST SHARE_FILE="$tmp/host_copy.go" SHARE_EDIT_AT=1500 \
  SHARE_EDIT_TEXT="// added by HOST" SHARE_TOTAL=6000 nvim -l "$DIR/tests/filepeer.lua" >/tmp/t4h.out 2>&1 &
h=$!
SHARE_ROLE=client SHARE_LABEL=CLIENT SHARE_FILE="$tmp/client_copy.go" SHARE_START_AT=600 \
  SHARE_EDIT_AT=3000 SHARE_EDIT_TEXT="// added by CLIENT" SHARE_TOTAL=5200 \
  nvim -l "$DIR/tests/filepeer.lua" >/tmp/t4c.out 2>&1
wait $h
a=$(extract /tmp/t4h.out HOST); b=$(extract /tmp/t4c.out CLIENT)
[[ "$a" == "$b" ]] && pass "file buffers converged" || fail "diverged:\n$a\n--\n$b"
grep -q "HOST_BUFNAME: host_copy.go" <(tr -d '\r' </tmp/t4h.out) \
  && pass "host synced the real file, not a scratch buffer" || fail "host was not on the file buffer"
grep -q "CLIENT_BUFNAME: client_copy.go" <(tr -d '\r' </tmp/t4c.out) \
  && pass "client synced the real file, not a scratch buffer" || fail "client was not on the file buffer"
grep -q "host is sharing host_copy.go but you attached client_copy.go" /tmp/t4c.out \
  && pass "filename mismatch warned about" || fail "no mismatch warning"
rm -rf "$tmp"

# --------------------------------------------------------------------------
echo "5. special buffers are refused"
out=$(nvim --headless -u NORC --cmd "set rtp+=$DIR" \
  -c 'help' \
  -c 'lua local ok = require("share").host({ secret = "x", buf = vim.api.nvim_get_current_buf() }) print("HELP_ACCEPTED: "..tostring(ok))' \
  -c 'qa!' 2>&1 | tr -d '\r')
grep -q "HELP_ACCEPTED: false" <<<"$out" && pass "refused a help buffer" || fail "accepted a help buffer!"
grep -q "refusing to sync a 'help' buffer" <<<"$out" \
  && pass "explained why" || fail "no explanation given"

echo
[[ $fail -eq 0 ]] && echo "all tests passed" || echo "FAILURES"
exit $fail
