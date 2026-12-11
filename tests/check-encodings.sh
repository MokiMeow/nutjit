#!/usr/bin/env bash
# Byte-exact checks for the emitter. Behavioural differential tests catch wrong
# answers; these checks catch accidental changes to the actual x86-64 encoding.
set -euo pipefail

bin=${1:-build/nutjit}
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT

dump_hex() {
    local source=$1
    "$bin" --dump "$source" >"$test_dir/stdout" 2>"$test_dir/stderr"
    awk '/^[0-9a-f][0-9a-f]( |$)/ {
             gsub(/ /, "");
             printf "%s", $0
         }
         END { print "" }' "$test_dir/stderr"
}

expect_exact() {
    local name=$1 source=$2 expected=$3 actual
    actual=$(dump_hex "$source")
    if [[ "$actual" != "$expected" ]]; then
        echo "[FAIL] $name encoding" >&2
        echo "want: $expected" >&2
        echo " got: $actual" >&2
        exit 1
    fi
    echo "[ok] $name encoding"
}

expect_contains() {
    local name=$1 source=$2 expected=$3 actual
    actual=$(dump_hex "$source")
    if [[ "$actual" != *"$expected"* ]]; then
        echo "[FAIL] $name missing bytes $expected" >&2
        echo " got: $actual" >&2
        exit 1
    fi
    echo "[ok] $name encoding"
}

expect_exact \
    constant-fold \
    "2 + 3 * 4 - 1;" \
    "554889e54881ec00000000b800000000b80d00000031d2c9c3"

expect_exact \
    scratch-register \
    "let x = 2; let y = 3; x + y;" \
    "554889e54881ec10000000b800000000b802000000488985f8ffffffb803000000488985f0ffffff488b85f8ffffff4989c2488b85f0ffffff4903c231d2c9c3"

expect_contains \
    immediate-subtract \
    "let x = 10; x - 1;" \
    "4883e801"

alignment_source="fn id(x) { return x; } let y = 3; y + id(4);"
expect_contains nested-call-align-down "$alignment_source" "4883ec08e8"
expect_contains nested-call-align-up "$alignment_source" "4883c408"

expect_contains call-error-check "$alignment_source" "4885d20f85"
expect_contains direct-tail-jump "fn from() { return to(); } fn to() { return 42; } from();" "c9e9"
expect_contains implicit-tail-jump "fn from() { if (1) { to(); } } fn to() { 42; } 1 + from();" "c9e9"
expect_contains short-circuit-and "let x = 0; x && 42;" "4885c00f95c0480fb6c00f84"
expect_contains short-circuit-or "let x = 1; x || 42;" "4885c00f95c0480fb6c00f85"
expect_exact constant-if "if (2 > 1) { 7; } else { 1 / 0; }" "$(dump_hex '7;')"
expect_exact constant-false-loop "while (0) { 1 / 0; }" "$(dump_hex '0;')"
expect_exact constant-short-circuit "0 && (1 / 0);" "$(dump_hex '0;')"
expect_contains signed-flags-branch \
    "let x = 9; if (x < 4) { 1; } else { 2; }" \
    "4883f8040f8d"
expect_contains division-zero-check "let x = 7; let d = 2; x / d;" "4885c90f84"
expect_contains division-overflow-check "let x = 7; x / -1;" "4883f9ff0f85"
expect_contains signed-remainder "let x = -17; x % 5;" "489948f7f94889d0"
expect_contains masked-remainder "let x = -17; x % 8;" "4825070000004829d0"
expect_contains signed-division "let x = 7; x / 3;" "489948f7f9"
expect_contains signed-power-of-two-division "let x = -7; x / -4;" \
    "4889c248c1fa3f48c1ea3e4801d048c1f80248f7d8"
expect_exact division-by-one "let x = 7; x / 1;" "$(dump_hex 'let x = 7; x;')"

expect_exact unsigned-32-max "4294967295;" \
    "554889e54881ec00000000b800000000b8ffffffff31d2c9c3"
expect_exact signed-32-min "-2147483648;" \
    "554889e54881ec00000000b80000000048c7c00000008031d2c9c3"
expect_contains wider-than-32 "4294967296;" "48b80000000001000000"
expect_contains below-signed-32 "-2147483649;" "48b8ffffff7fffffffff"

echo "[ok] encodings"
