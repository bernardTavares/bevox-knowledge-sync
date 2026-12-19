#!/usr/bin/env bash
# Test: a canonical commit approval is bound to a hash of the staged diff (#3)
#
# If a listed file changes between the approval card and `execute`, the
# commit would include content the approver never saw. The request now
# stores a hash of the exact diff (and shows its short form on the card);
# `execute` recomputes it and refuses with `stale_approval` on mismatch.
#
# Same isolated E2E setup as canonical-files-parser.sh: a throwaway git
# clone, a mock `openclaw` on PATH (no Telegram), state in a tmpdir.

set -euo pipefail

SKILL_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$SKILL_SRC/scripts/canonical.sh"

[[ -x "$SCRIPT" ]] || { echo "FAIL: canonical.sh not found at $SCRIPT" >&2; exit 1; }

TMP="$(mktemp -d -t ks-stale-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

export KS_CLONE_PATH="$TMP/clone"
export KS_STATE_DIR="$TMP/state"
export KS_SNAPSHOTS_DIR="$TMP/snapshots"
export KS_NOTIFY_TARGET="0"
export KS_NOTIFY_CHANNEL="telegram"
export KS_FETCH_MIN_INTERVAL="999999"

mkdir -p "$KS_CLONE_PATH" "$KS_STATE_DIR" "$KS_SNAPSHOTS_DIR/meta" \
         "$KS_SNAPSHOTS_DIR/pre-canonical"

git -C "$KS_CLONE_PATH" init -q -b main
git -C "$KS_CLONE_PATH" config user.email "test@ks.local"
git -C "$KS_CLONE_PATH" config user.name "ks-test"
echo "seed" > "$KS_CLONE_PATH/seed.md"
git -C "$KS_CLONE_PATH" add seed.md
git -C "$KS_CLONE_PATH" commit -q -m "init"

# Mock openclaw: logs every call (so the card text can be checked) and
# answers like a successful send.
MOCK_BIN="$TMP/bin"
MOCK_LOG="$TMP/openclaw.log"
mkdir -p "$MOCK_BIN"
cat > "$MOCK_BIN/openclaw" <<MOCK
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$MOCK_LOG"
echo '{"payload":{"messageId":"42","chatId":"0"}}'
MOCK
chmod +x "$MOCK_BIN/openclaw"
export PATH="$MOCK_BIN:$PATH"

EVENTS="$KS_STATE_DIR/events.jsonl"

head_sha() { git -C "$KS_CLONE_PATH" rev-parse HEAD; }

# Request a commit for the given files; echo the new approval_id.
request_commit() {
  local label="$1"; shift
  timeout 15 bash "$SCRIPT" commit -m "test: $label" --files "$@" >/dev/null 2>&1 || true
  jq -r 'select(.event == "canonical_approval_pending") | .payload.approval_id' "$EVENTS" | tail -1
}

approve() {
  timeout 15 bash "$SCRIPT" approve "$1" >/dev/null 2>&1 \
    || echo "  (approve ${1:0:8} failed; the checks below will show it)"
}

fails=0
pass() { echo "  PASS [$1]"; }
fail() { echo "  FAIL [$1] $2"; fails=$((fails+1)); }

echo "=== canonical.sh stale-approval tests ==="

# --- Case 1: the request stores the diff hash and the card shows it ---
echo "content A v1" > "$KS_CLONE_PATH/fileA.md"
id1="$(request_commit "hash-recorded" fileA.md)"
pending1="$(jq -c --arg id "$id1" 'select(.event == "canonical_approval_pending" and .payload.approval_id == $id)' "$EVENTS")"
hash1="$(echo "$pending1" | jq -r '.payload.context.diff_hash // empty')"
if [[ "$hash1" =~ ^[0-9a-f]{64}$ ]]; then
  pass "context.diff_hash is a sha256"
else
  fail "context.diff_hash is a sha256" "got: '${hash1}'"
fi
card_hash="$(echo "$pending1" | jq -r '.payload.card.evidence.diff_hash // empty')"
if [[ -n "$hash1" && "$card_hash" == "$hash1" ]]; then
  pass "card.evidence.diff_hash matches context"
else
  fail "card.evidence.diff_hash matches context" "got: '${card_hash}'"
fi
if [[ -n "$hash1" ]] && grep -q "Diff hash: ${hash1:0:12}" "$MOCK_LOG" 2>/dev/null; then
  pass "card text shows the short hash"
else
  fail "card text shows the short hash" "no 'Diff hash: <12 chars>' in the sent card"
fi

# --- Case 2: unchanged file -> execute commits (control) ---
approve "$id1"
before="$(head_sha)"
if timeout 15 bash "$SCRIPT" execute "$id1" >/dev/null 2>&1; then
  after="$(head_sha)"
  if [[ "$after" != "$before" ]] && [[ "$(git -C "$KS_CLONE_PATH" show HEAD:fileA.md)" == "content A v1" ]]; then
    pass "unchanged diff -> committed"
  else
    fail "unchanged diff -> committed" "HEAD did not move or wrong content"
  fi
else
  fail "unchanged diff -> committed" "execute exited non-zero"
fi

# --- Case 3: file changed after the request -> refused, nothing committed ---
echo "content B v1 (what the approver saw)" > "$KS_CLONE_PATH/fileB.md"
id2="$(request_commit "stale" fileB.md)"
approve "$id2"
echo "content B v2 (never shown)" > "$KS_CLONE_PATH/fileB.md"
before="$(head_sha)"
set +e
out="$(timeout 15 bash "$SCRIPT" execute "$id2" 2>&1)"
rc=$?
set -e
after="$(head_sha)"
if (( rc == 3 )); then
  pass "stale diff -> exit 3"
else
  fail "stale diff -> exit 3" "rc=$rc"
fi
if [[ "$out" == *stale_approval* ]]; then
  pass "stale diff -> message says stale_approval"
else
  fail "stale diff -> message says stale_approval" "out: $out"
fi
if [[ "$after" == "$before" ]]; then
  pass "stale diff -> nothing committed"
else
  fail "stale diff -> nothing committed" "HEAD moved to $after"
fi
if jq -e --arg id "$id2" 'select(.event == "canonical_approval_stale" and .payload.approval_id == $id)' "$EVENTS" >/dev/null 2>&1; then
  pass "stale diff -> canonical_approval_stale event"
else
  fail "stale diff -> canonical_approval_stale event" "event missing"
fi
if grep -q "DESATUALIZADO" "$MOCK_LOG" 2>/dev/null; then
  pass "stale diff -> card marked"
else
  fail "stale diff -> card marked" "no card edit with DESATUALIZADO"
fi

# --- Case 4: a new request for the changed content goes through ---
id3="$(request_commit "re-approved" fileB.md)"
approve "$id3"
before="$(head_sha)"
if timeout 15 bash "$SCRIPT" execute "$id3" >/dev/null 2>&1 \
   && [[ "$(head_sha)" != "$before" ]] \
   && [[ "$(git -C "$KS_CLONE_PATH" show HEAD:fileB.md)" == "content B v2 (never shown)" ]]; then
  pass "new approval for the new content -> committed"
else
  fail "new approval for the new content -> committed" "not committed"
fi

# --- Case 5: approval recorded without a hash (legacy) -> refused ---
echo "content C" > "$KS_CLONE_PATH/fileC.md"
id4="$(request_commit "legacy" fileC.md)"
# Strip diff_hash from the pending event, as an approval created before #3 would look.
jq -c --arg id "$id4" 'if .event == "canonical_approval_pending" and .payload.approval_id == $id
  then del(.payload.context.diff_hash) else . end' "$EVENTS" > "$EVENTS.tmp" && mv "$EVENTS.tmp" "$EVENTS"
approve "$id4"
before="$(head_sha)"
set +e
timeout 15 bash "$SCRIPT" execute "$id4" >/dev/null 2>&1
rc=$?
set -e
if (( rc == 3 )) && [[ "$(head_sha)" == "$before" ]]; then
  pass "no recorded hash -> refused (fail closed)"
else
  fail "no recorded hash -> refused (fail closed)" "rc=$rc"
fi

echo ""
if (( fails == 0 )); then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $fails check(s) failed"
  exit 1
fi
