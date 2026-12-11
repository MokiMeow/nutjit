// Native API regressions: exercise executable memory and fault unwinding in one
// host process, so leaked state or a broken native stack cannot hide behind CLI
// process isolation. Every executed byte comes from the actual compiler.
#include <cstddef>
#include <cstdint>
#include <exception>
#include <fstream>
#include <iostream>
#include <limits>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "codegen.hpp"
#include "jitmem.hpp"
#include "interp.hpp"
#include "lexer.hpp"
#include "parser.hpp"

namespace {

int passed = 0;
int failed = 0;

void check(bool condition, const std::string &name) {
    if (condition) {
        ++passed;
    } else {
        ++failed;
        std::cerr << "FAIL: " << name << '\n';
    }
}

template <typename Action>
void check_rejected(Action action, const std::string &name) {
    try {
        action();
        check(false, name + " was accepted");
    } catch (const std::exception &) {
        check(true, name);
    }
}

CompiledProgram compile(const std::string &source, bool optimise) {
    const auto ast = parse(tokenize(source));
    return codegen(*ast, optimise);
}

bool read_execute_only(const void *address) {
    // Linux exposes effective permissions, not just the flags requested from
    // mmap/mprotect. A missing maps entry must fail rather than skip the check.
    std::ifstream maps("/proc/self/maps");
    std::string line;
    const auto target = reinterpret_cast<uintptr_t>(address);
    while (std::getline(maps, line)) {
        std::istringstream fields(line);
        uintptr_t start = 0, end = 0;
        char separator = 0;
        std::string permissions;
        if (fields >> std::hex >> start >> separator >> end >> permissions) {
            if (separator == '-' && target >= start && target < end)
                return permissions.size() >= 3 && permissions.substr(0, 3) == "r-x";
        }
    }
    return false;
}

void check_fault(const JitBuffer &buffer, size_t entry_offset,
                 const std::string &expected) {
    try {
        (void)buffer.run(entry_offset);
        check(false, "runtime fault was not reported: " + expected);
    } catch (const std::runtime_error &error) {
        check(error.what() == expected,
              "runtime fault diagnostic: " + std::string(error.what()));
    } catch (const std::exception &error) {
        check(false, "wrong runtime fault exception: " + std::string(error.what()));
    }
}

void test_budget(bool optimise) {
    const std::string source =
        "fn id(x) { x; } let i = 0; while (i < 3) { i = id(i+1); } i;";
    const auto ast = parse(tokenize(source));
    const auto good = codegen(*ast, optimise, 7);
    const JitBuffer good_buffer(good.code);
    const auto short_run = codegen(*ast, optimise, 6);
    const JitBuffer short_buffer(short_run.code);
    const std::string exhausted =
        "execution budget exhausted at offset " + std::to_string(source.find("while"));
    for (int i = 0; i < 20; i++) {
        check(good_buffer.run(good.entry_offset) == 3,
              "fresh budget on repeated execution in one mapping");
        check_fault(short_buffer, short_run.entry_offset, exhausted);
    }
}

void test_mode(bool optimise) {
    const CompiledProgram good = compile(
        "fn f(n) { if (n < 2) { return n; } return f(n-1)+f(n-2); } f(10);",
        optimise);
    const JitBuffer good_buffer(good.code);
    check(good_buffer.code_size() == good.code.size(), "logical code size");
    check(good_buffer.size() >= good.code.size(), "mapping covers emitted code");
    check(read_execute_only(good_buffer.bytes()), "code mapping is read/execute, not writable");
    for (int i = 0; i < 20; ++i)
        check(good_buffer.run(good.entry_offset) == 55, "repeated successful execution");

    const std::vector<size_t> invalid_offsets = {
        good.code.size(), good.code.size() + 1,
        std::numeric_limits<size_t>::max()
    };
    for (size_t offset : invalid_offsets) {
        check_rejected([&] { (void)good_buffer.run(offset); },
                       "entry outside emitted code: " + std::to_string(offset));
    }
    // The code is far smaller than a memory page. Its first byte after the
    // vector lies inside mmap's executable padding and still must be rejected.
    const CompiledProgram tiny = compile("42;", optimise);
    const JitBuffer tiny_buffer(tiny.code);
    check_rejected([&] { (void)tiny_buffer.run(tiny.code.size()); },
                   "entry into executable page padding");
    check(tiny_buffer.run(tiny.entry_offset) == 42, "valid entry after rejected offsets");

    const std::vector<std::string> faults = {
        "fn safe() { 42; } fn bad(n) { 7 / n; } fn outer(n) { 9 + bad(n); } outer(0);",
        "fn safe() { 42; } fn bad(n) { n / -1; } fn outer(n) { 9 + bad(n); } outer(-9223372036854775807-1);"
    };
    for (size_t i = 0; i < faults.size(); ++i) {
        const auto program = compile(faults[i], optimise);
        const JitBuffer buffer(program.code);
        const std::string message = std::string(i == 0 ? "division by zero" : "division overflow")
            + " at offset " + std::to_string(faults[i].find('/'));
        for (int repeat = 0; repeat < 20; ++repeat) {
            check_fault(buffer, program.entry_offset, message);
            // Functions are emitted in declaration order. Offset 0 is safe(),
            // a valid zero-argument entry in the very same faulting buffer.
            check(buffer.run(0) == 42, "same buffer can succeed after a fault");
            check(good_buffer.run(good.entry_offset) == 55,
                  "independent buffer can succeed after a fault");
        }
    }
}

// Use an explicitly specified unsigned LCG rather than implementation-dependent
// standard-library distributions. The high bits avoid the LCG's short low-bit
// cycles, and unsigned overflow is deliberately modulo 2^64.
class ExpressionGenerator {
public:
    static constexpr uint64_t seed = UINT64_C(0x4e55544a49543236);

    size_t pick(size_t limit) {
        state_ = state_ * UINT64_C(6364136223846793005)
               + UINT64_C(1442695040888963407);
        return static_cast<size_t>((state_ >> 32) % limit);
    }

    std::string expression(unsigned depth) {
        static const std::vector<std::string> leaves = {
            "x", "y", "z", "0", "1", "-1", "2", "-7", "127", "128",
            "2147483647", "2147483648", "4294967295", "4294967296",
            "9223372036854775807"
        };
        if (depth == 0 || pick(6) == 0)
            return leaves[pick(leaves.size())];

        const size_t shape = pick(10);
        // Evaluate generator calls in explicit order: changing host argument
        // evaluation order must not change the reproducible corpus.
        if (shape == 0)
            return "id(" + expression(depth - 1) + ")";
        if (shape == 1) {
            const std::string left = expression(depth - 1);
            const std::string right = expression(depth - 1);
            return "add(" + left + "," + right + ")";
        }
        if (shape == 2) {
            static const std::vector<std::string> names = {"x", "y", "z"};
            const std::string name = names[pick(names.size())];
            return "(" + name + "=" + expression(depth - 1) + ")";
        }
        static const std::vector<std::string> operators = {
            "+", "-", "*", "/", "+", "-", "*", "/", "%", "<", ">=", "==", "!="
        };
        const std::string op = operators[pick(operators.size())];
        const std::string left = expression(depth - 1);
        const std::string right = expression(depth - 1);
        return "(" + left + op + right + ")";
    }

private:
    uint64_t state_ = seed;
};

struct Outcome {
    int64_t value = 0;
    std::string error;
};

template <typename Action>
Outcome evaluate(Action action) {
    try {
        return {action(), {}};
    } catch (const std::runtime_error &error) {
        return {0, error.what()};
    }
}

std::string describe(const Outcome &outcome) {
    return outcome.error.empty() ? "value " + std::to_string(outcome.value)
                                 : "runtime error: " + outcome.error;
}

void test_generated_expressions() {
    ExpressionGenerator generator;
    constexpr size_t case_count = 500;
    static const std::vector<std::string> boundaries = {
        "0", "1", "-1", "2", "-7", "127", "128", "255", "256",
        "2147483647", "2147483648", "-2147483648", "-2147483649",
        "4294967295", "4294967296", "9223372036854775807",
        "(-9223372036854775807-1)"
    };
    // Ensure the fixed seed always covers critical wraparound and fault cases,
    // plus a pure right-deep tree that exhausts both R10 and R11 and spills.
    static const std::vector<std::string> required = {
        "9223372036854775807+1",
        "(-9223372036854775807-1)-1",
        "9223372036854775807*2",
        "(-9223372036854775807-1)*-1",
        "(-9223372036854775807-1)/1",
        "(-9223372036854775807-1)/-1",
        "1/0", "-7/2", "7/-2", "-7/-2", "0/-1",
        "x+(y*(z-(x+(y*z))))",
        "x-(y+(z*(x/(y-y))))",
        "add(id(x),add(id(y),id(z)))",
        "(x=x+1)*(x=x+1)",
        "add((x=x+1),(x=x+1))"
    };
    for (size_t index = 0; index < case_count; ++index) {
        const std::string x = boundaries[generator.pick(boundaries.size())];
        const std::string y = boundaries[generator.pick(boundaries.size())];
        const std::string z = boundaries[generator.pick(boundaries.size())];
        std::string expression;
        if (index < required.size()) {
            expression = required[index];
        } else if (index % 10 == 0) {
            // Variables prevent folding; retain this shape periodically with
            // different boundary inputs rather than relying on chance alone.
            expression = "x+(y*(z-(x+(y*z))))";
        } else {
            const unsigned depth = 1 + static_cast<unsigned>(generator.pick(5));
            expression = generator.expression(depth);
        }
        const std::string source =
            "fn id(a) { return a; } fn add(a,b) { return a+b; } "
            "let x=" + x + "; let y=" + y + "; let z=" + z + "; "
            + expression + ";";
        const std::string context = "seed=" + std::to_string(ExpressionGenerator::seed)
            + " case=" + std::to_string(index) + " source=" + source;
        try {
            // The oracle walks its own freshly parsed tree. Never derive an
            // expected value from the optimizer or compiler-generated bytes.
            const auto oracle_ast = parse(tokenize(source));
            const Outcome expected = evaluate([&] { return interpret(*oracle_ast); });
            for (bool optimise : {false, true}) {
                const std::string mode = optimise ? "optimised" : "no-opt";
                try {
                    const auto program = compile(source, optimise);
                    const JitBuffer buffer(program.code);
                    const Outcome actual = evaluate([&] {
                        return buffer.run(program.entry_offset);
                    });
                    const bool equal = expected.error == actual.error
                        && (!expected.error.empty() || expected.value == actual.value);
                    check(equal, context + " mode=" + mode + " expected="
                          + describe(expected) + " actual=" + describe(actual));
                } catch (const std::exception &error) {
                    check(false, context + " mode=" + mode
                          + " compilation/setup exception: " + error.what());
                }
            }
        } catch (const std::exception &error) {
            check(false, context + " invalid generated program: " + error.what());
        }
    }
    std::cout << "generated expressions: " << case_count << " cases, seed="
              << ExpressionGenerator::seed << " (interpreter vs both JIT modes)\n";
}

void test_power_of_two_division() {
    constexpr int64_t min = std::numeric_limits<int64_t>::min();
    constexpr int64_t max = std::numeric_limits<int64_t>::max();
    std::vector<int64_t> divisors = {1, min};
    for (unsigned shift = 1; shift < 63; ++shift) {
        const int64_t positive = int64_t{1} << shift;
        divisors.push_back(positive);
        divisors.push_back(-positive);
    }
    auto literal = [](int64_t value) {
        return value == min ? std::string("(-9223372036854775807-1)")
                            : std::to_string(value);
    };
    for (int64_t divisor : divisors) {
        for (int64_t dividend : {min, min + 1, int64_t{-17}, int64_t{-1},
                                int64_t{0}, int64_t{1}, int64_t{17}, max}) {
            const std::string division = literal(dividend) + " / " + literal(divisor);
            const auto program = compile("let dividend = " + literal(dividend)
                                         + "; dividend / " + literal(divisor) + ";", true);
            check(JitBuffer(program.code).run(program.entry_offset) == dividend / divisor,
                  "signed constant division " + division);
            const auto remainder = compile("let dividend = " + literal(dividend)
                                           + "; dividend % " + literal(divisor) + ";", true);
            check(JitBuffer(remainder.code).run(remainder.entry_offset) == dividend % divisor,
                  "signed remainder " + literal(dividend) + " % " + literal(divisor));
        }
    }
}

} // namespace

int main() {
    try {
        check_rejected([] { const JitBuffer empty(std::vector<uint8_t>{}); },
                       "empty machine code");
        test_mode(false);
        test_mode(true);
        test_budget(false);
        test_budget(true);
        test_generated_expressions();
        test_power_of_two_division();
    } catch (const std::exception &error) {
        check(false, "unexpected exception: " + std::string(error.what()));
    }
    std::cout << "runtime API tests: " << passed << " passed, " << failed << " failed\n";
    return failed == 0 ? 0 : 1;
}
