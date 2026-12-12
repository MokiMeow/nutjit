#pragma once
#include <cstddef>
#include <stdexcept>
#include <string>

// Keep the byte offset available to the CLI without parsing what().
class SourceError : public std::runtime_error {
public:
    SourceError(size_t offset, const std::string &message)
        : std::runtime_error(message + " at offset " + std::to_string(offset)),
          offset_(offset) {}

    size_t offset() const { return offset_; }

private:
    size_t offset_;
};

std::string source_context(const std::string &source, size_t offset,
                           const std::string &label);
