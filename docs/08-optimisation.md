# 08: Optimisation

The naive backend is retained as the benchmark baseline. The optimized backend
applies three small, inspectable improvements.

## Constant folding

Pure binary expressions with literal children become one literal AST node.
Addition, subtraction, and multiplication use explicitly defined
two's-complement wrapping. Division by zero and `INT64_MIN / -1` remain runtime
operations so the optimizer never invokes C++ undefined behavior. Both JIT
modes guard them before `idiv` and return the same diagnostic as the interpreter.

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

`tests/check-encodings.sh` locks down representative byte sequences. Behavioral
tests independently require both JIT modes and the interpreter to agree.
Use `--no-opt` to inspect or run the naive backend outside the benchmark.

## Measurement

`make bench` uses three interpreter runs, 21 compile samples, and 21 JIT runs,
then reports the median. It also verifies every backend returns the same value
and prints naive versus optimized code size. Compile and run time are shown
separately because compilation is part of the JIT tradeoff.
