#pragma once
#include <cstdint>

// Two INTEGER eightbytes return in RAX and RDX under the System V AMD64 ABI.
// On failure, value carries the source byte offset instead of a language value.
enum class RuntimeError : uint64_t {
    None = 0, DivisionByZero = 1, DivisionOverflow = 2, BudgetExhausted = 3,
};

struct RuntimeResult {
    int64_t value;
    RuntimeError error;
};

static_assert(sizeof(RuntimeResult) == 16, "JIT result must occupy two eightbytes");
