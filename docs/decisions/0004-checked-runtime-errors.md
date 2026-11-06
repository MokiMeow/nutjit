# ADR 0004: Return runtime errors as native values

- Status: accepted
- Scope: division failures, statement values and executable-memory boundaries

## Evidence and references

The pre-change JIT terminated with a hardware divide exception for `1 / 0;`
and `(-9223372036854775807 - 1) / -1;`. The interpreter already rejected both
with ordinary errors. Existing error tests accepted any nonzero process status,
which could hide a crash. The audit also reproduced `7; {}` returning 7 instead
of 0 and a loop returning its final condition rather than its last body value.

The design was checked against these primary sources:

- [Intel Software Developer Manuals, Volume 2](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html):
  `IDIV` raises a divide error for a zero divisor or an unrepresentable quotient.
  The instruction reference also specifies the guard and compact `MOV` encodings.
- [System V AMD64 ABI](https://gitlab.com/x86-psABIs/x86-64-ABI/-/raw/master/x86-64-ABI/low-level-sys-info.tex):
  INTEGER-class return eightbytes use RAX and RDX; calls require stack alignment
  and preservation of the callee-saved registers.
- [Linux mmap](https://man7.org/linux/man-pages/man2/mmap.2.html) and
  [mprotect](https://man7.org/linux/man-pages/man2/mprotect.2.html):
  mappings and protection changes operate on pages; executable padding is not
  part of the emitted program.
- [GCC instrumentation options](https://gcc.gnu.org/onlinedocs/gcc/Instrumentation-Options.html):
  host sanitizer instrumentation complements, rather than replaces, tests that
  execute the hand-emitted code.

## Decision

Generated functions return `RuntimeResult` in RAX/RDX. Success carries the
language value and zero status. Failure carries a source byte offset and an
error code. The emitter guards both division failure cases before `idiv`,
checks status after calls, and returns through a separate error epilogue.
The host raises an exception after all generated frames have returned.

This avoids process-wide signal handlers and exceptions traversing JIT frames
without registered unwind metadata. There is no global or thread-local error
state to reset. Early failure must preserve its original offset and skip later
operands and arguments. `leave` discards outstanding spills on every error path.

Empty blocks explicitly produce zero. A loop stores its result in a unique
unnamed frame slot, separate from the condition register. These changes adopt
the interpreter's existing semantics rather than redefining the language.

JIT memory tracks logical code length as well as page-rounded allocation size.
Entry bounds and rounding overflow are checked. Valid instruction boundaries
remain the caller's responsibility.

## Consequences and verification

The native entry ABI changes from `int64_t (*)()` to `RuntimeResult (*)()`.
Consumers using `JitBuffer::run` retain the integer result and gain exceptions;
raw-byte producers must set both result registers.

Checked calls and divisions cost additional instructions. Compact loads reduce
literal code size for unsigned 32-bit and negative signed 32-bit values, but no
universal runtime speedup is claimed. `make bench` reports current host results
and verifies all three backends agree before reporting times.

Regression coverage compares interpreter, naive JIT and optimized JIT, checks
exact diagnostics and exit status, exercises repeated errors in one process,
checks effective RX permissions and boundary offsets, and includes a fixed-seed
500-program expression corpus. Byte checks and disassembly inspect the emitted
instructions separately. `make sanitize` checks host undefined behavior.

This is not a sandbox. Parser depth, recursion, execution time and memory use
remain unbounded; untrusted source needs process isolation and resource limits.
