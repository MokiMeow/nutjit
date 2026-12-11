#!/usr/bin/env bash
# Every value here is computed by executing JIT-compiled machine code.
#
# `check` additionally runs the same program through the reference interpreter
# and requires both back ends to agree — a differential test. That is what
# catches a codegen bug that produces a plausible but wrong number, which is the
# failure mode a plain expected-value test misses.
set -uo pipefail

BIN=${1:-build/nutjit}
pass=0
fail=0

# Disable core files: a signal is a test failure, never an expected rejection.
ulimit -c 0

check() {
    local src="$1" want="$2" mode output status failed=0
    local -a flags
    for mode in jit no-opt interp; do
        flags=()
        [[ "$mode" == no-opt ]] && flags=(--no-opt)
        [[ "$mode" == interp ]] && flags=(--interp)
        output=$("$BIN" "${flags[@]}" "$src" 2>&1)
        status=$?
        if [[ $status -ne 0 || "$output" != "$want" ]]; then
            printf '  FAIL  %s [%s] status=%s output=%s want=%s\n' \
                   "$src" "$mode" "$status" "${output:-<empty>}" "$want"
            failed=1
        fi
    done
    if [[ $failed -eq 0 ]]; then
        printf '  ok    %-46s = %s (all three back ends)\n' "$src" "$want"
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
    fi
}

check_error() {
    local src="$1" want="${2:-}" mode output status baseline='' failed=0
    local -a flags
    for mode in jit no-opt interp; do
        flags=()
        [[ "$mode" == no-opt ]] && flags=(--no-opt)
        [[ "$mode" == interp ]] && flags=(--interp)
        output=$("$BIN" "${flags[@]}" "$src" 2>&1)
        status=$?
        [[ "$mode" == jit ]] && baseline="$output"
        if [[ $status -ne 1 || -z "$output" || "$output" != "$baseline" \
              || ( -n "$want" && "$output" != "nutjit: $want" ) ]]; then
            printf '  FAIL  %s [%s] status=%s diagnostic=%s expected=%s\n' \
                   "$src" "$mode" "$status" "${output:-<empty>}" "${want:-$baseline}"
            failed=1
        fi
    done
    if [[ $failed -eq 0 ]]; then
        printf '  ok    %-46s rejected with exit 1 by all three back ends\n' "$src"
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
    fi
}

# The default expected fault is at the first slash; callers may specify another.
check_division_error() {
    local src="$1" kind="$2" prefix="${1%%/*}"
    local offset="${3:-${#prefix}}"
    check_error "$src" "division $kind at offset $offset"
}

echo "----- arithmetic (milestone 0) -----"
check "0 ? 1 / 0 : 42;" 42
check "1 || 0 ? 6 * 7 : 0;" 42
check "0 ? 1 : 1 ? 42 : 3;" 42
check "let x = 0; x ? x = 9 : x = 7; x;" 7
check "fn abs(x) { return x < 0 ? -x : x; } abs(-42);" 42
check "fn sum(n, a) { return n ? sum(n-1, a+n) : a; } sum(100, 0);" 5050
check_error "1 ? 2;"
check_error "1 ? 2 : missing;"
check "1;"                                   1
check "1 + 2;"                               3
check "7 - 9;"                               -2
check "6 * 7;"                               42
check "84 / 2;"                              42
check "2 + 3 * 4;"                           14
check "(2 + 3) * 4;"                         20
check "100 - 10 - 5;"                        85
check "100 / 10 / 5;"                        2
check "-5 + 8;"                              3
check "-(3 * 4);"                            -12
check "1000000 * 1000000;"                   1000000000000
check "9223372036854775807 + 1;"              -9223372036854775808
check "-9223372036854775807 - 2;"             9223372036854775807

echo "----- variables (milestone 1) -----"
check "let x = 5; x;"                        5
check "let x = 5; x * 2;"                    10
check "let a = 3; let b = 4; a * b + 1;"     13
check "let x = 1; x = 42; x;"                42
check "let x = 2; let y = x * 3; y - x;"     4
check "let x = 1; x = x + 1; x = x + 1; x;"  3

echo "----- conditionals (milestone 2) -----"
check "1 < 2;"                               1
check "2 < 1;"                               0
check "3 > 2;"                               1
check "2 <= 2;"                              1
check "2 >= 3;"                              0
check "5 == 5;"                              1
check "5 != 5;"                              0
check "if (1 < 2) { 10; } else { 20; }"      10
check "if (2 < 1) { 10; } else { 20; }"      20
check "let x = 7; if (x > 5) { x * 2; } else { 0; }"   14
check "if (1) { if (1) { 5; } else { 6; } } else { 7; }" 5
check "if (0) { 1; }"                        0
check "if (1) { let x = 3; } else { let x = 4; } x;" 3

echo "----- loops (milestone 3) -----"
check "let i = 0; while (i < 5) { i = i + 1; } i;"                       5
check "let i = 0; let s = 0; while (i < 5) { s = s + i; i = i + 1; } s;" 10
check "let i = 0; while (i < 0) { i = i + 1; } i;"                       0
check "let n = 0; let i = 0; while (i < 3) { let j = 0; while (j < 3) { n = n + 1; j = j + 1; } i = i + 1; } n;" 9
check "let i = 1; let f = 1; while (i <= 10) { f = f * i; i = i + 1; } f;" 3628800

echo "----- functions (milestone 4) -----"
check "fn add(a, b) { a + b; } add(2, 3);"                          5
check "fn sq(x) { x * x; } sq(9);"                                  81
check "fn id(x) { return x; } id(7);"                               7
check "fn f(a,b,c,d,e,g) { a+b+c+d+e+g; } f(1,2,3,4,5,6);"          21
check "fn fact(n) { if (n < 2) { return 1; } return n * fact(n - 1); } fact(10);" 3628800
check "fn fib(n) { if (n < 2) { return n; } return fib(n-1) + fib(n-2); } fib(20);" 6765
check "fn outer(x) { return inner(x) + 1; } fn inner(x) { return x * 2; } outer(5);" 11
check "fn add(a,b){a+b;} fn mul(a,b){a*b;} mul(add(1,2), add(3,4));"  21
check "fn f(n) { let acc = 0; let i = 0; while (i < n) { acc = acc + i; i = i + 1; } return acc; } f(100);" 4950

echo "----- statement values and evaluation order -----"
check "{}" 0
check "42; {}" 0
check "42; { {} }" 0
check "if (1) {} else { 42; }" 0
check "if (0) { 42; } else {}" 0
check "fn empty() {} empty();" 0
check "fn empty() { 42; {} } empty();" 0
check "42; while (0) { 99; }" 0
check "let i = 0; while (i < 3) { i = i + 1; 17; }" 17
check "let i = 0; while ((i = i + 1) < 3) {}" 0
check "fn f() { let i = 0; while (i < 3) { i = i + 1; i * 10; } } f();" 30
check "fn f() { 42; while (0) { 99; } } f();" 0
check "fn f() { let i = 0; while (i < 2) { i = i + 1; let j = 0; while (j < 3) { j = j + 1; i * 10 + j; } } } f();" 23
check "let i = 0; while (i < 2) { i = i + 1; while (0) { 99; } }" 0
check "fn f() { while (1) { while (1) { return 37; } } 99; } f();" 37
check "fn f() { return 8; 1 / 0; } f();" 8
check "let x = 1; (x = x + 1) * (x = x + 1);" 6
check "let x = 0; (x = 7) - (x = 2);" 5
check "let x = 0; (x = 8) / (x = 2);" 4
check "fn digits(a,b,c) { a*100+b*10+c; } let x = 0; digits(x=x+1,x=x+1,x=x+1);" 123
check "fn pair(a,b) { a*10+b; } let x = 0; pair(x=x+1,pair(x=x+1,x=x+1));" 33
check "fn sum(a,b,c,d,e,f) { a+b+c+d+e+f; } let x = 0; sum(x=x+1,x=x+1,x=x+1,x=x+1,x=x+1,x=x+1);" 21

echo "----- signed remainder -----"
check "17 % 5;" 2
check "-17 % 5;" -2
check "17 % -5;" 2
check "-17 % -5;" -2
check "2 + 21 % 4 * 3;" 5
check "42 / 3 % 5;" 4
check "let n = -17; n % -8;" -1
check "let x = 2; (x = 9) % 1; x;" 9
check "let x = 1; (x = 7) % (x = x - 3);" 3
check "let d = 5; 13 + (-17 % d);" 11
check "fn gcd(a,b) { return b ? gcd(b, a % b) : a; } gcd(1071,462);" 21
check "1 ? 42 : 1 % 0;" 42
check_error "1 % 0;" "division by zero at offset 2"
check_error "(-9223372036854775807 - 1) % -1;" "division overflow at offset 27"
check_error "2 % ;"
echo "----- division faults and untaken paths -----"
check_division_error "1 / 0;" "by zero"
check_division_error "let divisor = 0; 123 / divisor;" "by zero"
check_division_error "(-9223372036854775807 - 1) / -1;" "overflow"
check_division_error "let n = -9223372036854775807 - 1; let d = -1; n / d;" "overflow"
check_division_error "fn bad(n) { 9 / n; } fn outer(n) { 5 + bad(n); } 7 * outer(0);" "by zero"
check_division_error "fn bad(n) { n / -1; } fn outer(n) { bad(n) + 5; } outer(-9223372036854775807 - 1);" "overflow"
check_division_error "fn bad(n) { if (n == 0) { return 1 / 0; } return 2 + bad(n-1); } bad(8);" "by zero"
check_division_error "fn pair(a,b) { a+b; } pair(7, 3 / 0);" "by zero"
check_division_error "fn pair(a,b) { a+b; } pair(3 / 0, (-9223372036854775807 - 1) / -1);" "by zero"
check_division_error "(1 / 0) + ((-9223372036854775807 - 1) / -1);" "by zero"
check_division_error "while (1) { 1 / 0; }" "by zero"
check "if (0) { 1 / 0; } else { 42; }" 42
check "if (1) { 42; } else { (-9223372036854775807 - 1) / -1; }" 42
check "while (0) { 1 / 0; }" 0
check "fn bad() { 1 / 0; } 42;" 42
check "fn bad() { (-9223372036854775807 - 1) / -1; } 42;" 42
check "(-9223372036854775807 - 1) / 1;" -9223372036854775808
check "let x = -9; let y = (x = x + 2) / -4; x * 10 + y;" -69
check "fn signed_quarter(x) { x / 4; } fn caller() { 10 + signed_quarter(-7); } caller();" 9
check "(-9223372036854775807 - 1) / 2;" -4611686018427387904
check "-7 / 2;" -3
check "7 / -2;" -3
check "0 / -1;" 0

echo "----- tail calls -----"
check "fn f(n) { if (n == 0) { 77; } else { { f(n-1); } } } f(11);" 77
check "fn id(x) { x; } fn f() { if (0) { id(9); } } f();" 0
check "fn plus(x) { x + 1; } fn f() { let i = 0; while (i < 3) { i = plus(i); } } f();" 3
check_division_error "fn f() { { g(); } } fn g() { 1 / 0; } f();" "by zero"
check "fn step(n, a, b, c, d, e) { if (n < 1) { return a + 10*b + 100*c + 1000*d + 10000*e; } return step(n-1, b, c, d, e, a); } step(1, 1, 2, 3, 4, 5);" 15432
check "fn a(n) { let x = n; return b(x - 1, id(42)); } fn b(n, x) { if (n < 1) { return x; } return a(n); } fn id(x) { return x; } 1 + a(10);" 43
check_division_error "fn a() { return b(); } fn b() { return 1 / 0; } 1 + a();" "by zero"
check_division_error "fn a() { return b(1 / 0); } fn b(x) { return x; } a();" "by zero"

# The unoptimized native backend retains ordinary calls.
deep_output=$("$BIN" "fn count(n, total) { if (n < 1) { return total; } return count(n-1, total+1); } count(1000000, 0);" 2>&1)
deep_status=$?
if [[ $deep_status -eq 0 && "$deep_output" == 1000000 ]]; then
    echo "  ok    one million native tail calls reuse the stack"
    pass=$((pass + 1))
else
    printf '  FAIL  deep native tail recursion status=%s output=%s\n' "$deep_status" "$deep_output"
    fail=$((fail + 1))
fi

implicit_output=$(timeout 10s "$BIN" "fn count(n, total) { if (n == 0) { total; } else { { count(n-1, total+1); } } } count(1000000, 0);" 2>&1)
implicit_status=$?
if [[ $implicit_status -eq 0 && "$implicit_output" == 1000000 ]]; then
    echo "  ok    one million implicit native tail calls reuse the stack"
    pass=$((pass + 1))
else
    printf '  FAIL  deep native implicit tail recursion status=%s output=%s\n' "$implicit_status" "$implicit_output"
    fail=$((fail + 1))
fi

deep_interp=$(timeout 10s "$BIN" --interp --budget 18001 "fn a(n) { if (n == 0) { return 17; } b(n-1); } fn b(n) { while (1) { return a(n-1); } } a(12000);" 2>&1)
deep_interp_status=$?
if [[ $deep_interp_status -eq 0 && "$deep_interp" == 17 ]]; then
    echo "  ok    interpreted mutual tail calls reuse the frame"
    pass=$((pass + 1))
else
    printf '  FAIL  deep interpreted tail recursion status=%s output=%s\n' "$deep_interp_status" "$deep_interp"
    fail=$((fail + 1))
fi

echo "----- loop control -----"
check "let i = 0; let sum = 0; while (i < 10) { i = i + 1; if (i < 3) { continue; } if (i > 5) { break; } sum = sum + i; } sum;" 12
check "let i = 0; let sum = 0; while (i < 3) { i = i + 1; let j = 0; while (j < 5) { j = j + 1; if (j == 2) { continue; } if (j == 3) { break; } sum = sum + i; } if (i == 2) { continue; } sum = sum + 10; } sum;" 26
check "let i = 0; while (i < 4) { i = i + 1; if (i == 2) { continue; } if (i == 3) { break; } 11; }" 11
check "while (1) { break; 1 / 0; }" 0
check "fn f() { let i = 0; while (1) { i = i + 1; if (i == 1) { continue; } return i; } } f();" 2
check_error "break;" "'break' is only valid inside a while loop at offset 0"
check_error "fn f() { continue; } f();" "'continue' is only valid inside a while loop at offset 9"
check_error "while (0) { continue }"

echo "----- short-circuit logic -----"
check "1 || 0 && (1 / 0);" 1
check "0 && (1 / 0);" 0
check "let x = 0; 0 && (x = 8); 1 || (x = 9); x;" 0
check "let x = 0; 0 || (x = 8); -3 && (x = x + 7); x;" 15
check "fn add(a, b) { a + b; } add(-8 && 7, !0 || !8);" 2
check "let n = 1; while (n < 4 && n != 0) { n = n + 1; } n;" 4
check "!!(-7) + !(-7) + !(4 != 4);" 2
check_division_error "fn fail() { 1 / 0; } 1 && fail();" "by zero"
check_division_error "0 || (1 / 0);" "by zero"
check_error "1 || missing;" "undefined variable 'missing' at offset 5"
check_error "1 & 2;"

echo "----- constant control flow -----"
check "if (0) { 1 / 0; } else { 1; }" 1
check "if (3 - 3) { 1 / 0; }" 0
check "if (1) { let x = 7; } else { let x = 0; } x;" 7
check "let x = 0; if (x = 4) { x = x + 1; } x;" 5
check "let x = 0; while (0) { x = 9; } x;" 0
check "let x = 0; while (-1) { x = x + 1; if (x == 3) { break; } } x;" 3
check "let x = 0; 1 && (x = 5); 0 || (x = x + 1); x;" 6
check_division_error "1 && (1 / 0);" "by zero"
check_error "if (0) { unknown; }" "undefined variable 'unknown' at offset 9"

echo "----- signed comparison branches -----"
check "let x = -9; if (x > 2) { 1; }" 0
check "let x = -9; if (x <= -9) { 31; } else { 4; }" 31
check "let x = 9; let y = 9; if (x != y) { 1; } else { 2; }" 2
check "let x = 9; let y = 9; if (x == y) { 7; } else { 8; }" 7
check "fn rhs() { -7; } let x = -8; if (x >= rhs()) { 6; } else { 5; }" 5
check "let x = 1; if ((x = x + 1) < (x = x * 2)) { x; } else { 0; }" 4
check_division_error "let d = 0; if (1 / d < 2) { 7; }" "by zero"

echo "----- errors -----"
check_error "2 +;"
check_error "(1 + 2;"
check_error "1 \$ 2;"
check_error "undefined_var;"
check_error "no_such_fn(1);"
check_error "let x = 1"
check_error "if (1) { 2; "
check_error "fn f(a) { return a; } f();"
check_error "fn f(a) { return a; } f(1, 2);"
check_error "fn f(a, a) { return a; } f(1, 2);"
check_error "fn f(a) { return a; } fn f(b) { return b; } f(1);"
check_error "return 7;"
check_error "if (0) { let x = 1; } x;"
check_error "while (0) { let x = 1; } x;"
check_error "9223372036854775808;"

echo "----- execution budgets -----"
check_budget() {
    local budget="$1" src="$2" want_status="$3" want="$4" mode output status bad=0
    local -a flags
    for mode in jit no-opt interp; do
        flags=()
        [[ "$mode" == no-opt ]] && flags=(--no-opt)
        [[ "$mode" == interp ]] && flags=(--interp)
        output=$(timeout 10s "$BIN" "${flags[@]}" --budget "$budget" "$src" 2>&1)
        status=$?
        if [[ $status -ne $want_status || "$output" != "$want" ]]; then
            printf '  FAIL  budget=%s [%s] status=%s output=%s want=%s\n' \
                "$budget" "$mode" "$status" "$output" "$want"
            bad=1
        fi
    done
    if [[ $bad -eq 0 ]]; then
        printf '  ok    budget=%s %s\n' "$budget" "$want"
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
    fi
}
check_budget 0 "1 + 2;" 0 3
check_budget 18446744073709551615 "while (0) {}" 0 0
check_budget 0 "while (0) {}" 1 "nutjit: execution budget exhausted at offset 0"
check_budget 4 "let i = 0; while (i < 3) { i = i + 1; } i;" 0 3
check_budget 3 "let i = 0; while (i < 3) { i = i + 1; } i;" 1 "nutjit: execution budget exhausted at offset 11"
check_budget 1 "while (1) { break; }" 0 0
check_budget 20 "while (1) { continue; }" 1 "nutjit: execution budget exhausted at offset 0"
check_budget 4 "fn f(n) { if (n == 0) { return 42; } return f(n-1); } f(3);" 0 42
check_budget 3 "fn f(n) { if (n == 0) { return 42; } return f(n-1); } f(3);" 1 "nutjit: execution budget exhausted at offset 0"
check_budget 3 "fn f(n) { if (n == 0) { 42; } else { f(n-1); } } f(3);" 1 "nutjit: execution budget exhausted at offset 0"
check_budget 1 "fn f() { 9; } let n = 0; while (n < 1) { n = f(); } n;" 1 "nutjit: execution budget exhausted at offset 0"

budget_repl=$(printf 'while (1) { continue; }\n40 + 2;\n' | timeout 10s "$BIN" --repl --budget 3)
budget_repl_status=$?
budget_repl_values=$(printf '%s\n' "$budget_repl" | sed -n 's/^nutjit> //p')
if [[ $budget_repl_status -eq 0 && "$budget_repl_values" == $'error: execution budget exhausted at offset 0\n42' ]]; then
    echo "  ok    REPL recovers after exhausting execution budget"
    pass=$((pass + 1))
else
    printf '  FAIL  execution budget REPL recovery\n%s\n' "$budget_repl"
    fail=$((fail + 1))
fi

echo "----- repl persistence -----"
repl_output=$(printf 'let x = 7;\nx;\nfn twice(n) { return n * 2; }\ntwice(x);\n' \
              | "$BIN" --repl)
repl_status=$?
repl_values=$(printf '%s\n' "$repl_output" | sed -n 's/^nutjit> //p')
if [[ $repl_status -eq 0 && "$repl_values" == $'7\n7\ndefined\n14' ]]; then
    echo "  ok    variables and functions persist across lines"
    pass=$((pass + 1))
else
    echo "  FAIL  REPL state did not persist"
    printf '%s\n' "$repl_output"
    fail=$((fail + 1))
fi

# A failed input must neither poison replay nor retain its partial assignment.
repl_output=$(printf 'let x = 7;\nx = 99; 1 / 0;\nx;\nfn bad() { 1 / 0; }\nbad();\nx + 1;\n' \
              | "$BIN" --repl 2>&1)
repl_status=$?
repl_values=$(printf '%s\n' "$repl_output" | sed -n 's/^nutjit> //p')
# Offsets include the successfully accumulated source, but not failed inputs.
if [[ $repl_status -eq 0 && "$repl_values" == $'7\nerror: division by zero at offset 21\n7\ndefined\nerror: division by zero at offset 27\n8' ]]; then
    echo "  ok    REPL recovers from runtime errors without retaining failed input"
    pass=$((pass + 1))
else
    echo "  FAIL  REPL runtime error recovery"
    printf '%s\n' "$repl_output"
    fail=$((fail + 1))
fi

# A definition on the same failed line must not become part of the session.
repl_output=$(printf 'fn lost() { 13; } 1 / 0;\nlost();\n42;\n' | "$BIN" --repl 2>&1)
repl_status=$?
repl_values=$(printf '%s\n' "$repl_output" | sed -n 's/^nutjit> //p')
if [[ $repl_status -eq 0 && "$repl_values" == $'error: division by zero at offset 20\nerror: call to undefined function \'lost\' at offset 0\n42' ]]; then
    echo "  ok    REPL rolls back definitions from failed input"
    pass=$((pass + 1))
else
    echo "  FAIL  REPL retained a failed definition"
    printf '%s\n' "$repl_output"
    fail=$((fail + 1))
fi

echo "-------------------------------------"
echo "passed: $pass   failed: $fail"
[[ $fail -eq 0 ]]
