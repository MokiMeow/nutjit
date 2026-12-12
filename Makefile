# nutjit — build system
#
# Quick start (WSL2 / Linux):
#   make run     # JIT-compile a sample program and dump its machine code
#   make test    # the differential test suite (JIT vs interpreter)
#   make bench   # fib(30): interpreter vs JIT
#   make repl    # interactive

CXX      ?= g++
CXXFLAGS ?= -std=c++17 -Wall -Wextra -O2 -Iinclude

BUILD ?= build
BIN   := $(BUILD)/nutjit
RUNTIME_TEST := $(BUILD)/runtime-tests

SRC := $(wildcard src/*.cpp)
OBJ := $(patsubst src/%.cpp,$(BUILD)/%.o,$(SRC))
LIB_OBJ := $(filter-out $(BUILD)/main.o,$(OBJ))
DEP := $(OBJ:.o=.d) $(RUNTIME_TEST).d

.PHONY: all run test bench repl sanitize clean

all: $(BIN)

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/%.o: src/%.cpp | $(BUILD)
	$(CXX) $(CXXFLAGS) -MMD -MP -c $< -o $@

$(BIN): $(OBJ)
	$(CXX) $(CXXFLAGS) $(LDFLAGS) -o $@ $(OBJ) $(LDLIBS)

$(RUNTIME_TEST): tests/runtime-tests.cpp $(LIB_OBJ) | $(BUILD)
	$(CXX) $(CXXFLAGS) -MMD -MP -MF $@.d $(LDFLAGS) -o $@ $< $(LIB_OBJ) $(LDLIBS)

-include $(DEP)

# Compile a sample program to machine code, dump the bytes, and run it.
# Statements end in ';' — the folded expression collapses to a single mov.
run: $(BIN)
	@$(BIN) --dump "2 + 3 * (10 - 4) / 2;"
	@echo "--- a program with a function, a loop and recursion ---"
	@$(BIN) "fn fib(n) { if (n < 2) { return n; } return fib(n-1) + fib(n-2); } fib(20);"

test: $(BIN) $(RUNTIME_TEST)
	@bash tests/run-tests.sh $(BIN)
	@bash tests/check-diagnostics.sh $(BIN)
	@bash tests/check-encodings.sh $(BIN)
	@$(RUNTIME_TEST)

# Keep instrumented objects separate so sanitizer flags cannot silently mix
# with an incremental release build. Generated machine code is not instrumented.
sanitize:
	$(MAKE) BUILD=build/sanitize CXXFLAGS='-std=c++17 -Wall -Wextra -Werror -O1 -g -Iinclude -fsanitize=undefined -fno-sanitize-recover=all' test

bench: $(BIN)
	@$(BIN) --bench

repl: $(BIN)
	@$(BIN) --repl

clean:
	rm -rf $(BUILD)
