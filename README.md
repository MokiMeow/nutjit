<h1 align="center">nutjit</h1>

<p align="center">
  <em>A small language with a JIT compiler that emits real x86-64 machine code
  into executable memory and jumps to it: no LLVM and no interpreter in the
  execution path.</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/arch-x86__64-blue" alt="x86_64">
  <img src="https://img.shields.io/badge/lang-C%2B%2B17-orange" alt="C++17">
  <img src="https://img.shields.io/badge/backend-hand--rolled%20codegen-red" alt="hand-rolled codegen">
  <img src="https://img.shields.io/badge/release-v1.1.0-brightgreen" alt="v1.1.0">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT">
</p>

<p align="center">
  <img src="docs/assets/repl-demo.svg" width="900" alt="nutjit REPL demo showing persistent variables and functions">
</p>

## What this is

Source passes through a hand-written lexer, a recursive-descent parser with
semantic validation, and nutjit's own x86-64 code generator. The emitted bytes
are copied into writable pages, those pages become read/execute-only, and the
host calls the generated function. The result really was computed by machine
code written at runtime.

```
source → lexer → parser + validation → AST → optimise → x86-64 bytes → W^X memory → CALL
```

## Architecture

The front end produces a validated AST shared by two backends. The interpreter
is the semantic oracle; the JIT lowers the same tree into System V AMD64
instructions, resolves branches and calls, copies the bytes into writable
pages, changes those pages to read/execute, and invokes the generated entry
point. Differential tests compare both paths while byte-level tests pin the
important encodings.

## Measuring the backends

`make bench` measures `fib(30)` with three interpreter runs, 21 compile samples,
and 21 executions of each JIT backend. All three must return **832040** before
any timing is reported. Compile time, execution time and emitted code size are
reported separately. Results depend on the host and workload; the optimized
backend is not guaranteed to win on every program.

The optimized backend combines constant folding, compact immediate encodings,
and a small `R10`/`R11` scratch-register allocator. It spills when an expression
exhausts the pool or must preserve a value across a call. A positive 32-bit
literal needs five bytes rather than a ten-byte `movabs`; a negative signed
32-bit literal needs seven. Checked division and call-error propagation add
instructions to both backends in exchange for recoverable runtime errors.

```bash
./build/nutjit --dump "2 + 3 * 4 - 1;"  # arithmetic folds to mov eax, 13
./build/nutjit --no-opt --dump "2 + 3 * 4 - 1;"  # inspect the baseline
make bench
```

## The language

```text
fn fib(n) {
  if (n < 2) { return n; }
  return fib(n - 1) + fib(n - 2);
}

let total = 0;
let i = 0;
while (i < 10) {
  total = total + fib(i);
  i = i + 1;
}
total;
```

The language has signed 64-bit integers, `let`, assignment, arithmetic,
comparisons, short-circuit logic, `if`/`else`, `while`, and functions with up to six parameters and
recursion. The validator rejects unknown names, duplicate functions or
parameters, wrong call arity, top-level `return`, and variables that are not
definitely declared on every control-flow path. Addition, subtraction and
multiplication wrap modulo 2^64. Division truncates toward zero and reports
zero divisors or the unrepresentable `INT64_MIN / -1` quotient. Remainder
(`%`) has the same precedence and error checks as division. A nonzero
remainder takes the sign of the dividend, so `-7 % 3` is `-1`.

Use Euclid's algorithm to find the greatest common divisor of two numbers.

```sh
./build/nutjit 'fn gcd(a,b) { return b ? gcd(b, a % b) : a; } gcd(1071,462);'  # 21
```

`!` tests for zero, `&&` evaluates its right operand only when the left
is nonzero, and `||` evaluates its right operand only when the left is zero.
Each returns 0 or 1. Comparisons bind tighter than `&&`, which binds tighter
than `||`. Unary `!` binds as tightly as unary minus.

```text
fn safe_ratio(n, d) { return d != 0 && n / d > 3; }
safe_ratio(12, 0) || safe_ratio(12, 2);
```

This program returns 1. The first call skips division by zero.

### Execution budget

```sh
./build/nutjit --budget 1000 'while (1) { continue; }'
```

The command exits with a source-positioned budget error. A budget spends
one unit before each while condition and each function entry, including tail
calls. Both JIT modes and `--interp` use the same rule. In the REPL the budget
applies to the full replay of each input. Failed input is discarded.

The optimized JIT and interpreter both return `1` for this mutual recursion.
The 12,001-unit budget covers every entry, including the initial call and
the base case. With `--budget 12000` the same program stops at the last
function entry.

```sh
make all
program='fn even(n) { if (n == 0) { 1; } else { odd(n-1); } }
fn odd(n) { if (n == 0) { 0; } else { even(n-1); } }
even(12000);'
./build/nutjit --budget 12001 "$program"
./build/nutjit --interp --budget 12001 "$program"
```

Blocks evaluate to their last statement, or zero when empty. A `while`
statement evaluates to its last executed body, or zero if it never runs.
Functions without an explicit return use their body value.
The optimized JIT can reuse a frame for a direct call that supplies that
value, including a call in the final branch of an `if` or a trailing block.

`break;` exits the innermost `while` loop. `continue;` starts that loop's next
condition check. Both keep any effects already performed in the iteration.
The loop result comes from the last iteration that reached the end of its body,
or zero if no iteration completed.

## Why it is interesting

- The complete compiler pipeline is small enough to read.
- The backend hand-encodes REX prefixes, ModR/M bytes, signed division,
  comparisons, relative calls, and backpatched jumps.
- Generated functions follow the System V AMD64 ABI. Temporary expression
  spills are tracked so every generated `call` is correctly 16-byte aligned.
- JIT pages obey W^X: writable while filled, read/execute while called.
- A tree-walking interpreter provides an independent oracle. Behavioral tests compare
  the interpreter and both JIT modes. The interpreter reuses its function frame
  for explicit and implicit tail calls, so it can check deep recursion with
  `--interp` and the same optional execution budget.
- Byte-exact golden tests also lock down important instruction encodings and
  call-alignment sequences.

See [the architecture guide](docs/02-architecture.md), [the code generator](docs/05-x86-codegen.md),
and [the calling-convention notes](docs/07-calling-convention.md).

## Quick start

```bash
sudo apt-get install -y g++ make

make run
make test                  # three-backend cases, encoding goldens, API tests
make sanitize              # host undefined-behavior checks
make bench

./build/nutjit "let x = 5; x * 2;"
./build/nutjit --dump "1 + 2;"
./build/nutjit --interp "1 + 2;"
./build/nutjit --file program.nut
./build/nutjit --repl      # successful variables/functions persist
```

## Check a program without running it

Use `--check` to catch syntax errors, missing variables and incorrect function
calls before execution. Try a program with a missing quantity.

```sh
./build/nutjit --check 'let price = 20; price * quantity;'
```

```text
nutjit: undefined variable 'quantity' at offset 24
  --> <input>:1:25
  1 | let price = 20; price * quantity;
    |                         ^
```

A valid program passes silently. Use `--check --file program.nut` for a file,
or pipe a complete program into `--check`. A runtime failure such as division
by zero can still occur when you run a valid program. The terminal and REPL
also show source lines for positioned runtime errors. Use `--context` to keep
them in redirected logs. [Diagnostic details](docs/09-testing-and-debugging.md#source-diagnostics)

## Status

| # | Milestone | State |
|---|-----------|-------|
| 0 | Arithmetic JIT | ✅ done |
| 1 | Variables and stack frames | ✅ done |
| 2 | Comparisons and conditionals | ✅ done |
| 3 | Loops | ✅ done |
| 4 | Functions and recursion | ✅ done |
| 5 | Optimisation and interpreter oracle | ✅ done |
| 6 | REPL, benchmark, tests, CI, and releases | ✅ done |

The release build is warning-free. `make test` checks the interpreter, naive
JIT and optimized JIT, including runtime failures and persistent REPL recovery.
It also checks instruction encodings and executable-memory API boundaries.

## Inspect the output

```bash
./build/nutjit --dump "1 + 2;" 2>&1 |
  grep -E '^[0-9a-f ]+$' | xxd -r -p > /tmp/nutjit-code.bin
objdump -D -b binary -m i386:x86-64 /tmp/nutjit-code.bin
```

[Compare optimized and baseline division](docs/08-optimisation.md#inspect-constant-division).

## Requirements

Linux or WSL2 on x86-64 with `g++` (C++17) and `make`. The JIT deliberately
targets the System V x86-64 ABI and uses `mmap`/`mprotect`.

## Limitations

The language uses signed 64-bit integers and targets only the System V x86-64
ABI. It has no floating-point values, aggregates, garbage collector, native
object-file output, debugger integration, or cross-platform backend. Benchmark
claims cover the documented recursive integer workload, not general compiler
performance.

This is not a sandbox for untrusted code. W^X prevents writes to executable
pages. The optional budget limits loop and call checks. External limits
still govern compilation, stack depth, time and memory.
Use process isolation and external resource limits for untrusted inputs.
Division by zero and signed division overflow are diagnosed with a source byte
offset, without terminating the REPL. Other resource exhaustion remains outside
that guarantee.

## Documentation

Read the [architecture](docs/02-architecture.md), then the
[lexer and parser](docs/03-lexer-and-parser.md),
[x86-64 code generator](docs/05-x86-codegen.md),
[JIT memory policy](docs/06-jit-memory.md),
[calling convention](docs/07-calling-convention.md), and
[optimization notes](docs/08-optimisation.md). Testing and disassembly
workflows are in [docs/09](docs/09-testing-and-debugging.md).

## License

MIT: see [LICENSE](LICENSE).
