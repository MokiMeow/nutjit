#pragma once
#include <cstddef>
#include <cstdint>
#include <vector>

#include "runtime.hpp"

/* Stage 4: turn a byte vector into something the CPU will execute.
 *
 * Machine code cannot run from ordinary heap memory — the pages must be marked
 * executable. JitBuffer maps pages writable, copies the code in, then flips
 * them to read+execute (W^X: never writable and executable at once). */
class JitBuffer {
public:
    using Fn = RuntimeResult (*)();

    explicit JitBuffer(const std::vector<uint8_t> &code);
    ~JitBuffer();

    JitBuffer(const JitBuffer &) = delete;
    JitBuffer &operator=(const JitBuffer &) = delete;

    /* Call the compiled code, entering at `entry_offset` bytes into the buffer.
     * Several functions share one buffer so their `call rel32` displacements
     * are valid, so the entry point is not necessarily offset 0. */
    // Code must implement the RuntimeResult ABI; only compiler-produced entry
    // offsets are valid. Bounds checking cannot validate instruction boundaries.
    int64_t run(size_t entry_offset = 0) const;

    const uint8_t *bytes() const { return static_cast<const uint8_t *>(memory_); }
    size_t size() const { return size_; }
    size_t code_size() const { return code_size_; }

private:
    void  *memory_ = nullptr;
    size_t size_ = 0;
    size_t code_size_ = 0;
};
