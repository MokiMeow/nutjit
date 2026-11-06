# 07: Calling convention (System V AMD64)

Generated functions follow the Linux/WSL2 System V AMD64 ABI.

- Success results return in `RAX`, with zero status in `RDX`.
- The first six integer arguments use `RDI`, `RSI`, `RDX`, `RCX`, `R8`, `R9`.
- `RAX`, `RCX`, `RDX`, `RSI`, `RDI`, and `R8`–`R11` are caller-saved.
- `RBX`, `RBP`, and `R12`–`R15` are callee-saved.
- `RSP` must be 16-byte aligned immediately before a `call`.

nutjit uses `R10` and `R11` for optimized expression temporaries only when no
nested call can clobber the live value.

## Frames and call alignment

Each function establishes an `RBP` frame and reserves a multiple of 16 bytes
for locals:

```
push rbp
mov  rbp, rsp
sub  rsp, N        ; N is a multiple of 16
```

That aligns the local-frame base, but expression spills can still move `RSP` by
eight bytes. The emitter therefore tracks outstanding temporary bytes. Before
a generated call it inserts `sub rsp, 8` when needed and restores it with
`add rsp, 8` afterward. This is why nested calls remain aligned even inside a
binary expression.

Locals occupy negative offsets from `RBP`; `leave; ret` restores the caller.
Codegen asserts that each completed function has a balanced temporary stack.

Windows x64 has different argument registers and shadow-space rules. nutjit
targets System V only.

Reference: [System V AMD64 ABI](https://gitlab.com/x86-psABIs/x86-64-ABI).

## Runtime error ABI

`RuntimeResult` is a trivial pair of 64-bit INTEGER fields. The System V return
classification places them in `RAX` then `RDX`. On an error, `RAX` instead
contains the source byte offset and `RDX` identifies zero division or division
overflow. This is an internal ABI change from the original integer-only entry.

A normal return clears `EDX` before `leave; ret`. Every generated call checks
`RDX` after restoring alignment padding. An error jumps directly to a separate
`leave; ret` epilogue that preserves both registers and discards pending
expression or argument spills. This propagates the first failure through
recursive calls without evaluating later operands or arguments.

Before `idiv`, the emitter rejects a zero divisor and the `INT64_MIN / -1`
case. The overflow guard uses `RDX` as temporary storage because `R10`/`R11`
may hold live expression values. `cqo` then prepares the dividend normally.
The host converts the final status to an exception only after native frames
have returned.

The [primary ABI source, Returning of Values](https://gitlab.com/x86-psABIs/x86-64-ABI/-/raw/master/x86-64-ABI/low-level-sys-info.tex)
defines the two-register return and stack-alignment requirements.
