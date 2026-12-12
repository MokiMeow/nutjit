# 03: Lexer, parser, and validation

## Lexer

`src/lexer.cpp` is a hand-written scanner. Every token carries a byte offset.
Integer accumulation is checked before every digit is added, so literals above
`INT64_MAX` fail at their source position instead of overflowing C++.

Identifiers are scanned once and classified through the keyword table (`let`,
`if`, `else`, `while`, `fn`, and `return`).

## Recursive-descent parser

One function implements each precedence level:

```
comparison := sum (('<' | '>' | '<=' | '>=' | '==' | '!=') sum)*
sum        := product (('+' | '-') product)*
product    := unary (('*' | '/' | '%') unary)*
unary      := '-' unary | primary
primary    := NUMBER | IDENT | call | '(' comparison ')'
```

Programs add blocks, `let`, assignment, conditionals, loops, functions, and
returns. Looping within a precedence level gives left associativity; calling
the next tighter level gives precedence without a table.

## Semantic validation

The CLI's `--check` path stops immediately after `parse` returns. That call
includes semantic validation. Checking a program never enters the optimizer,
the code generator or the interpreter. For example, `while (1) {}` passes
validation immediately.

The validator collects function signatures and checks the following conditions.

- duplicate function names and duplicate parameters,
- unknown functions and wrong call arity,
- unknown variables and assignments,
- `return` outside a function,
- use of a variable only when it is definitely declared.

An `if` declaration survives after the conditional only when both branches
declare it. A declaration made only inside a `while` does not survive because
the loop may execute zero times. These rules prevent the JIT from loading an
uninitialized frame slot and ensure the interpreter and JIT reject the same
invalid program.

### Choose a value

`let larger = a > b ? a : b;` evaluates the condition once. A nonzero
value selects the first arm. Only the selected expression runs, but both
are checked for undefined names. The operator binds below `||` and above
assignment. Choices nest to the right, so `x ? a : y ? b : c` falls back
to the choice on y. Both arms reuse the existing If node's tail-call rules.
