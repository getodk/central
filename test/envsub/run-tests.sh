#!/bin/bash -eu
set -o pipefail
shopt -s inherit_errexit

log() { echo >&2 "[test/envsub] $*"; }

failCount=0

# Happy Paths

log "should correctly substitute provided values"
if diff <( \
  SIMPLE=sv_simple \
  SUBVAL_1=sub_val_one \
  SUBVAL_2=sub_val_two \
  ../../files/shared/envsub.awk \
< good-example.in
) good-example.expected; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi

log "should correctly substitute provided EMPTY values"
if diff <( \
  SIMPLE="" \
  SUBVAL_1="" \
  SUBVAL_2="" \
  ../../files/shared/envsub.awk \
< good-example.in
) good-example.empty.expected; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi

log "should not substitute values within values"
if diff <( \
  SIMPLE="\${SUBVAL_1}" \
  SUBVAL_1="\${SUBVAL_2}" \
  SUBVAL_2="hi" \
  ../../files/shared/envsub.awk \
< good-example.in
) good-example.subsub.expected; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi

log "should correctly substitute provided SPECIAL values"
if diff <( \
  SIMPLE="p&ssw0r/!$\"'" \
  SUBVAL_1="p&ssw0r/!$\"'" \
  SUBVAL_2="p&ssw0r/!$\"'" \
  ../../files/shared/envsub.awk \
< good-example.in
) good-example.special.expected; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi

log "should correctly escape special chars in JSON"
if diff <( \
  WITH_QUOTE="i have a \" quote" \
  WITH_SLASH="and i a \\ backslash" \
  WITH_MANY="0 \\ 1 \\ 2 \\ 3 \" a \" b \" c \\ 4 \\ 5 \\ 6 \" d \" e \" f" \
  ../../files/shared/envsub.awk \
  -v mode=json \
< good-example.json.in
) good-example.json.expected; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi


# Sad Paths

log "should fail when asked to substitute undefined value"
if ! ../../files/shared/envsub.awk <<<"\${NOT_DEFINED}" >/dev/null 2>/dev/null; then
  log "  OK"
else
  ((++failCount))
  log "  FAILED"
fi

log "should log all issues when asked to substitute multiple undefined values"
out="$(mktemp)"
err="$(mktemp)"
if ../../files/shared/envsub.awk < bad-example.in >"$out" 2>"$err"; then
  ((++failCount))
  log "  FAILED: expected non-zero status code"
elif ! diff "$out" bad-example.stdout.expected; then
  ((++failCount))
  log "  FAILED: generated stdout did not equal expected output"
elif ! diff "$err" bad-example.stderr.expected; then
  echo "err: $err"
  ((++failCount))
  log "  FAILED: generated stderr did not equal expected output"
else
  log "  OK"
fi


# Tests complete.

if [[ "$failCount" = 0 ]]; then
  log "All tests passed OK."
else
  log "$failCount TEST(S) FAILED"
  exit 1
fi
