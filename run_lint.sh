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
TARGETS=""
OUTPUT="docs/notes/lint.txt"

while [[ $# -gt 0 ]]; do
    case $1 in
        -d|--dump)    DUMP=1; shift ;;
        --json)       JSON=1; shift ;;
        --gate)       GATE=1; shift ;;
        -f|--file)    TARGETS="$TARGETS,\"$2\""; shift 2 ;;
        -o|--output)  OUTPUT="$2"; shift 2 ;;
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
        *)            TARGETS="$TARGETS,\"$1\""; shift ;;
    esac
done

# Build the Lua opts table (TARGETS collected via -f/positional; empty -> runner defaults).
DUMP_LUA=false; JSON_LUA=false
[ "$DUMP" -eq 1 ] && DUMP_LUA=true
[ "$JSON" -eq 1 ] && JSON_LUA=true

TARGETS="${TARGETS#,}"
if [ -n "$TARGETS" ]; then
    OPTS="{ targets = { $TARGETS }, dump = $DUMP_LUA, json = $JSON_LUA, output = \"$OUTPUT\" }"
else
    OPTS="{ dump = $DUMP_LUA, json = $JSON_LUA, output = \"$OUTPUT\" }"
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Pyworks.nvim Linter"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# Prepend ./?/init.lua to package.path so require("lint") resolves lint/init.lua
# from the repo root (default package.path lacks the init.lua form).
set +e
nvim --headless -u NONE \
    -c "lua package.path = './?.lua;./?/init.lua;' .. package.path; require('lint').run($OPTS)" \
    -c "qa!"

EXIT_CODE=$?

# Advisory by default: only fail under --gate when findings exist.
if [ "$GATE" = "1" ] && [ -f "$OUTPUT" ]; then
    COUNT="$(grep -E '^Findings: [0-9]+$' "$OUTPUT" | tail -n1 | awk '{print $2}')"
    if [ "${COUNT:-0}" -gt 0 ]; then
        echo ""
        echo "❌ Lint gate: ${COUNT} finding(s)"
        EXIT_CODE=1
    fi
fi

exit $EXIT_CODE
