/* Reference tree-walking interpreter with map-based environments.
 * Function invocations reuse their frame when a body produces a tail call. */

#include <cstring>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "interp.hpp"

namespace {

int64_t signed_bits(uint64_t value) {
    static_assert(sizeof(value) == sizeof(int64_t));
    int64_t result;
    std::memcpy(&result, &value, sizeof(result));
    return result;
}

int64_t wrap_add(int64_t left, int64_t right) {
    return signed_bits(static_cast<uint64_t>(left)
                       + static_cast<uint64_t>(right));
}

int64_t wrap_sub(int64_t left, int64_t right) {
    return signed_bits(static_cast<uint64_t>(left)
                       - static_cast<uint64_t>(right));
}

int64_t wrap_mul(int64_t left, int64_t right) {
    return signed_bits(static_cast<uint64_t>(left)
                       * static_cast<uint64_t>(right));
}

/* Thrown to unwind out of a `return`. */
struct ReturnValue {
    int64_t value;
};

struct TailCall {
    const Node *function = nullptr;
    std::vector<int64_t> arguments;
};

enum class LoopControl { Break, Continue };

using Env = std::map<std::string, int64_t>;

class Interpreter {
public:
    Interpreter(const Node &program, std::optional<uint64_t> budget)
        : budget_(budget) {
        for (const auto &stmt : program.body)
            if (stmt->kind == NodeKind::Function)
                functions_[stmt->name] = stmt.get();
    }

    int64_t run(const Node &program) {
        Env env;
        int64_t last = 0;
        for (const auto &stmt : program.body)
            if (stmt->kind != NodeKind::Function)
                last = eval(*stmt, env);
        return last;
    }

private:
    std::map<std::string, const Node *> functions_;
    int depth_ = 0;
    std::optional<uint64_t> budget_;

    void consume_budget(size_t pos) {
        if (!budget_)
            return;
        if (*budget_ == 0)
            throw std::runtime_error("execution budget exhausted at offset " + std::to_string(pos));
        --*budget_;
    }

    TailCall prepare_call(const Node &node, Env &env) {
        auto it = functions_.find(node.name);
        if (it == functions_.end())
            throw std::runtime_error("call to undefined function '" + node.name + "'");
        const Node &function = *it->second;
        if (node.args.size() != function.params.size())
            throw std::runtime_error("wrong number of arguments to '" + node.name + "'");

        TailCall call{&function, {}};
        call.arguments.reserve(node.args.size());
        for (const auto &arg : node.args)
            call.arguments.push_back(eval(*arg, env));
        consume_budget(function.pos);
        return call;
    }

    int64_t invoke(TailCall call) {
        if (depth_ == 10000)
            throw std::runtime_error("recursion too deep");
        ++depth_;
        struct DepthGuard {
            int &depth;
            ~DepthGuard() { --depth; }
        } guard{depth_};

        for (;;) {
            const Node &function = *call.function;
            Env local;
            for (size_t i = 0; i < function.params.size(); i++)
                local[function.params[i]] = call.arguments[i];

            TailCall next;
            int64_t result = 0;
            try {
                result = eval(*function.then_branch, local, &next);
            } catch (const ReturnValue &r) {
                return r.value;
            } catch (TailCall &pending) {
                next = std::move(pending);
            }
            if (!next.function)
                return result;
            call = std::move(next);
        }
    }

    int64_t eval(const Node &node, Env &env, TailCall *tail = nullptr) {
        switch (node.kind) {
        case NodeKind::Number:
            return node.value;

        case NodeKind::Var: {
            auto it = env.find(node.name);
            if (it == env.end())
                throw std::runtime_error("undefined variable '" + node.name + "'");
            return it->second;
        }

        case NodeKind::Let: {
            const int64_t value = eval(*node.rhs, env);
            env[node.name] = value;
            return value;
        }

        case NodeKind::Assign: {
            if (!env.count(node.name))
                throw std::runtime_error("undefined variable '" + node.name + "'");
            const int64_t value = eval(*node.rhs, env);
            env[node.name] = value;
            return value;
        }

        case NodeKind::Binary: {
            const int64_t a = eval(*node.lhs, env);
            if (node.op == BinOp::And)
                return a != 0 && eval(*node.rhs, env) != 0;
            if (node.op == BinOp::Or)
                return a != 0 || eval(*node.rhs, env) != 0;
            const int64_t b = eval(*node.rhs, env);
            switch (node.op) {
            case BinOp::Add: return wrap_add(a, b);
            case BinOp::Sub: return wrap_sub(a, b);
            case BinOp::Mul: return wrap_mul(a, b);
            case BinOp::Div:
            case BinOp::Rem:
                if (b == 0)
                    throw std::runtime_error("division by zero at offset " + std::to_string(node.pos));
                if (a == std::numeric_limits<int64_t>::min() && b == -1)
                    throw std::runtime_error("division overflow at offset " + std::to_string(node.pos));
                return node.op == BinOp::Rem ? a % b : a / b;
            case BinOp::Lt: return a <  b;
            case BinOp::Gt: return a >  b;
            case BinOp::Le: return a <= b;
            case BinOp::Ge: return a >= b;
            case BinOp::Eq: return a == b;
            case BinOp::Ne: return a != b;
            case BinOp::And:
            case BinOp::Or: break;
            }
            throw std::runtime_error("unknown operator");
        }

        case NodeKind::Block: {
            int64_t last = 0;
            for (size_t index = 0; index < node.body.size(); index++) {
                TailCall *position = index + 1 == node.body.size() ? tail : nullptr;
                last = eval(*node.body[index], env, position);
            }
            return last;
        }

        case NodeKind::If:
            if (eval(*node.lhs, env) != 0)
                return eval(*node.then_branch, env, tail);
            if (node.else_branch)
                return eval(*node.else_branch, env, tail);
            return 0;

        case NodeKind::While: {
            int64_t last = 0;
            for (;;) {
                consume_budget(node.pos);
                if (eval(*node.lhs, env) == 0)
                    break;
                try {
                    last = eval(*node.then_branch, env);
                } catch (LoopControl control) {
                    if (control == LoopControl::Break)
                        break;
                }
            }
            return last;
        }

        case NodeKind::Break:
            throw LoopControl::Break;

        case NodeKind::Continue:
            throw LoopControl::Continue;

        case NodeKind::Return:
            if (node.rhs->kind == NodeKind::Call) {
                TailCall next = prepare_call(*node.rhs, env);
                // An early return unwinds the remaining block or loop.
                if (!tail)
                    throw next;
                *tail = std::move(next);
                return 0;
            }
            throw ReturnValue{eval(*node.rhs, env)};

        case NodeKind::Call: {
            TailCall call = prepare_call(node, env);
            if (tail) {
                *tail = std::move(call);
                return 0;
            }
            return invoke(std::move(call));
        }

        case NodeKind::Function:
            return 0;   // declarations produce no value

        case NodeKind::Program:
            throw std::runtime_error("nested program node");
        }
        throw std::runtime_error("unhandled node kind");
    }
};

} // namespace

int64_t interpret(const Node &program, std::optional<uint64_t> budget) {
    Interpreter interpreter(program, budget);
    return interpreter.run(program);
}
