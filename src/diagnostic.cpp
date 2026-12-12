#include <algorithm>

#include "diagnostic.hpp"

namespace {

char printable(char c) {
    return c >= ' ' && c <= '~' ? c : '?';
}

} // namespace

std::string source_context(const std::string &source, size_t offset,
                           const std::string &label) {
    if (offset > source.size())
        return {};
    const size_t newline = offset ? source.rfind('\n', offset - 1) : std::string::npos;
    const size_t start = newline == std::string::npos ? 0 : newline + 1;
    const size_t line = 1 + std::count(source.begin(), source.begin() + start, '\n');
    const size_t column = offset - start + 1;
    const size_t end = std::min(source.size(), source.find('\n', offset));

    // Find the visual cursor column first, then keep a bounded window around
    // it. Tabs stop every four cells, even when the window starts mid-tab.
    constexpr size_t width = 72;
    const auto advance = [](size_t cell, char c) {
        return cell + (c == '\t' ? 4 - cell % 4 : 1);
    };
    size_t caret = 0;
    for (size_t i = start; i < offset; ++i)
        caret = advance(caret, source[i]);
    const size_t left = caret < width ? 0 : caret - width / 2;
    std::string excerpt;
    if (left)
        excerpt = "...";
    size_t cell = 0;
    for (size_t i = start; i < end; ++i) {
        if (source[i] == '\r' && i + 1 == end)
            break;
        if (cell >= left + width) {
            excerpt += "...";
            break;
        }
        const size_t next = advance(cell, source[i]);
        const char glyph = source[i] == '\t' ? ' ' : printable(source[i]);
        for (; cell < next; ++cell)
            if (cell >= left && cell < left + width)
                excerpt += glyph;
    }

    std::string name = label;
    std::transform(name.begin(), name.end(), name.begin(), printable);
    const std::string number = std::to_string(line);
    const std::string padding(number.size(), ' ');
    return "  --> " + name + ":" + number + ":" + std::to_string(column) + "\n"
         + "  " + number + " | " + excerpt + "\n"
         + "  " + padding + " | " + std::string(caret - left + (left ? 3 : 0), ' ') + "^\n";
}
