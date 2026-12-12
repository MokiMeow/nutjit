#!/usr/bin/env bash
# Assert exit codes as well as the exact line/column and visible caret.
set -euo pipefail
bin=${1:-build/nutjit}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
checks=0

expect() {
    local status=$1 expected=$2 actual rc=0
    shift 2
    actual=$(timeout 5s "$bin" "$@" 2>&1) || rc=$?
    if [[ $rc != "$status" || "$actual" != "$expected" ]]; then
        printf 'FAIL %s\nexpected (%s): %s\nactual (%s): %s\n' "$*" "$status" "$expected" "$rc" "$actual"
        exit 1
    fi
    checks=$((checks + 1))
}

# An infinite loop, a runtime fault and a forward reference are all valid.
expect 0 '' --check 'while (1) { continue; }'
expect 0 '' --check '1 / 0;'
expect 0 '' --check 'later(); fn later() { 42; }'
expect 2 'nutjit: --check takes a single program' --check 'missing;' '1;'
for mode in --dump --interp --repl --bench --no-opt; do
    expect 2 'nutjit: --check cannot be combined with execution options' --check "$mode" '42;'
done
expect 2 'nutjit: --check cannot be combined with execution options' --check --budget 0 '42;'
expect 1 "nutjit: cannot read '$work'" --check --file "$work"
expect 1 "nutjit: cannot open '$work/missing'" --check --file "$work/missing"
: > "$work/empty"
expect 0 '' --check --file "$work/empty" <<< 'missing;'

printf 'let rate = 5;\r\n\tprice * rate;\r\n' > "$work/total.nut"
message="nutjit: undefined variable 'price' at offset 16"
excerpt=$'  2 |     price * rate;\n    |     ^'
expect 1 "$message
  --> $work/total.nut:2:2
$excerpt" --check --file "$work/total.nut"
expect 1 "$message
  --> <stdin>:2:2
$excerpt" --check < "$work/total.nut"
expect 1 "nutjit: syntax error: expected ';' at offset 9
  --> <input>:1:10
  1 | let x = 5
    |          ^" --check 'let x = 5'
expect 1 "nutjit: syntax error: unclosed '{' at offset 7
  --> <input>:1:8
  1 | if (1) {
    |        ^" --check 'if (1) {'
expect 1 'nutjit: unexpected non-printing byte at offset 2
  --> <input>:1:3
  1 | 2 ?;
    |   ^' --check $'2 \033;'

# The clipped window keeps the error visible without printing a huge line.
printf -v pad '%1000s' ''
printf -v left '%36s' ''
printf -v right '%34s' ''
expect 1 "nutjit: undefined variable 'x' at offset 1000
  --> <input>:1:1001
  1 | ...${left}x;${right}...
    |    ${left}^" --check "${pad}x;${pad}"

for mode in jit --no-opt --interp; do
    args=()
    [[ $mode == jit ]] || args=("$mode")
    expect 1 'nutjit: division by zero at offset 28
  --> <input>:2:13
  2 |   return 42 / qty;
    |             ^' --context "${args[@]}" $'fn price(qty) {\n  return 42 / qty;\n}\nprice(0);'
    expect 1 'nutjit: execution budget exhausted at offset 0
  --> <input>:1:1
  1 | while (1) {}
    | ^' --context "${args[@]}" --budget 0 'while (1) {}'
done

# The actual error is in a saved function. Failed input must be discarded.
session=$(printf 'let n = 1;\nfn bad(x) { 1 / x; }\nbad(0);\nn + 41;\n' | "$bin" --repl --context)
[[ $session == *$'  --> <repl>:2:15\n  2 | fn bad(x) { 1 / x; }\n    |               ^\nnutjit> 42'* ]] ||
    { printf 'FAIL REPL diagnostic\n%s\n' "$session"; exit 1; }
echo "[ok] $((checks + 1)) source diagnostics and validation checks"
