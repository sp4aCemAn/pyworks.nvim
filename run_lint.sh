#!/bin/bash
# Lint runner for pyworks.nvim (dev tool, zero external deps).
# Uses Neovim's bundled tree-sitter `lua` parser via a headless nvim.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if ! command -v nvim &> /dev/null; then
    echo "❌ Error: nvim not found in PATH"
    exit 1
fi

# Parse arguments
DUMP=0
JSON=0
GATE="${LINT_GATE:-0}"
TARGETS=()
OUTPUT="docs/notes/lint.txt"

die() {
    echo "❌ Error: $*" >&2
    echo "Use -h or --help for usage information" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case $1 in
        -d|--dump)    DUMP=1; shift ;;
        --json)       JSON=1; shift ;;
        --gate)       GATE=1; shift ;;
        -f|--file)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                die "$1 requires a path argument"
            fi
            TARGETS+=("$2")
            shift 2
            ;;
        -o|--output)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                die "$1 requires a path argument"
            fi
            OUTPUT="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [options] [dir ...]"
            echo ""
            echo "Options:"
            echo "  -d, --dump        Print AST node counts per file (skeleton debug)"
            echo "      --json        Emit JSON instead of text report"
            echo "      --gate        Exit non-zero if any finding (else advisory)"
            echo "  -f, --file PATH   Lint a single path (repeatable); default: lua/ plugin/"
            echo "  -o, --output PATH Report path (default: docs/notes/lint.txt)"
            echo "  -h, --help        Show this help"
            exit 0
            ;;
        *)            TARGETS+=("$1"); shift ;;
    esac
done

# Transport all options via per-target environment variables (no shell
# interpolation into Lua source, no delimiter ambiguity).
export PYWORKS_LINT_DUMP="$DUMP"
export PYWORKS_LINT_JSON="$JSON"
export PYWORKS_LINT_GATE="$GATE"
export PYWORKS_LINT_OUTPUT="$OUTPUT"
export PYWORKS_LINT_TARGET_COUNT="${#TARGETS[@]}"
i=1
while [ "$i" -le "${#TARGETS[@]}" ]; do
    export "PYWORKS_LINT_TARGET_$i=${TARGETS[$((i - 1))]}"
    i=$((i + 1))
done

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Pyworks.nvim Linter"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# Prepend ./?/init.lua to package.path so require("lint") resolves lint/init.lua
# from the repo root (default package.path lacks the init.lua form).
# The Lua wrapper converts any load/runtime error into a non-zero exit so
# failures are never masked by the trailing qa!.
set +e
nvim --headless -u NONE \
    -c "lua local ok, err = pcall(function() package.path = './?.lua;./?/init.lua;' .. package.path; require('lint.cli').main() end); if not ok then vim.api.nvim_err_writeln('[lint] ' .. tostring(err)); vim.cmd('cquit 2') end" \
    -c "qa!"
EXIT_CODE=$?
set -e

# Advisory by default; --gate/LINT_GATE=1 exits non-zero via lint.cli when the
# run actually produced findings (works with --json and -o - too).
exit $EXIT_CODE
