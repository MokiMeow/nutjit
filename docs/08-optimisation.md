# 08: Optimisation

The naive backend is retained as the benchmark baseline. The optimized backend
applies several small, inspectable improvements.

## Constant folding

Pure binary expressions with literal children become one literal AST node.
Addition, subtraction, and multiplication use explicitly defined
two's-complement wrapping. Division by zero and `INT64_MIN / -1` remain runtime
operations so the optimizer never invokes C++ undefined behavior. Both JIT
modes guard them before `idiv` and return the same diagnostic as the interpreter.

After validation and folding, the emitter selects the live arm of an `if`
with a literal condition. A constant-false `while` keeps its single budget
charge and returns zero. A constant-true `while` keeps every budget charge
and its loop exits. Literal left operands in `&&` and `||` skip the
unreachable operand or evaluate and normalize the operand the language needs.
[LLVM CFG simplification](https://llvm.org/docs/Passes.html#simplifycfg-simplify-the-cfg)

## Scratch-register allocation

The optimized emitter uses caller-saved `R10` and `R11` for intermediate
values. A live scratch value is never kept across a subtree containing a call.
When both registers are busy, the emitter falls back to a tracked stack spill.
This bounded pool is simpler than a full IR/liveness allocator, but removes the
common `push`/`pop` pair and has a safe spill path.

## Instruction selection

- The full unsigned 32-bit literal range uses five-byte `mov eax, imm32`.
- Negative signed 32-bit literals use seven-byte `mov rax, imm32` with sign
  extension (`48 C7 C0`); values outside these ranges keep ten-byte `movabs`.
- Signed 8-bit right operands use compact immediate forms for arithmetic and
  comparisons.
- Comparisons normalize results with `setcc` and `movzx`.
- Division by a constant power of two uses shifts and a bias for negative
  inputs to preserve rounding toward zero. Negative divisors negate the
  quotient. Divisors of zero or minus one keep the runtime checks and
  source offsets. [LLVM signed division expansion](https://llvm.org/doxygen/ExpandIRInsts_8cpp_source.html)
- Remainder normally reads RDX after checked `idiv`. For a constant divisor
  of magnitude 2^k (k > 0), add the same bias used for division, keep the
  low k bits, then subtract the bias. For example, `-7 % 4` becomes
  `((-7 + 3) & 3) - 3`, or -3. Masks wider than 31 bits use a left shift
  followed by a logical right shift because x86-64 sign-extends the
  immediate in `and rax, imm32`. A divisor of 1 still evaluates the dividend.
- If a comparison feeds an `if` or `while` directly, the emitter branches
  on the signed comparison flags. A false `if` without an else still returns
  zero. [Intel instruction reference](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html)

`tests/check-encodings.sh` locks down representative byte sequences. Behavioral
tests independently require both JIT modes and the interpreter to agree.
Use `--no-opt` to inspect or run the naive backend outside the benchmark.

### Inspect constant division

```bash
make all
program='let x = -9; let y = (x = x + 2) / -4; x * 10 + y;'
./build/nutjit --dump "$program"
./build/nutjit --no-opt --dump "$program"
./build/nutjit --interp "$program"
```

All three commands print `-69` because `x` becomes `-7` and `y` is `1`. Use the
[disassembly command](09-testing-and-debugging.md#disassemble-generated-code)
with this program to see the optimized `sar`, `shr`, and `neg` sequence and the
baseline guarded `idiv`. `make test` checks the emitted bytes and signed
boundary cases. [Test contract](09-testing-and-debugging.md#test-contract)

## Tail calls

The optimized emitter turns an explicit `return function(args);` into a
direct jump after evaluating the arguments from left to right and restoring
the caller's frame with `leave`. The target returns directly to the original
caller, preserving successful values and division errors through the same
System V result registers. Self-recursive and mutually recursive direct tail
calls use constant native stack space. Calls inside arithmetic or argument
expressions retain ordinary call semantics. The last statement in a function body
and the last statement of a block or branch in that position also inherit
tail position. Loop bodies still have a pending next iteration.

See GCC's [sibling-call optimization](https://gcc.gnu.org/onlinedocs/gcc/Optimize-Options.html)
and Intel's [instruction reference](https://cdrdv2-public.intel.com/868140/253666-089-sdm-vol-2a.pdf).
[Scheme's tail context rules](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-5.html)
describe the same distinction between a final expression and work that
must run after a call.

## Measurement

`make bench` uses three interpreter runs, 21 compile samples, and 21 JIT runs,
then reports the median. It also verifies every backend returns the same value
and prints naive versus optimized code size. Compile and run time are shown
separately because compilation is part of the JIT tradeoff.
