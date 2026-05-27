#!/usr/bin/env bash
# Auto-format edited .cs files via `dotnet format whitespace`.
# Wired from .claude/settings.json as a PostToolUse hook on Edit/Write/MultiEdit.
#
# Uses `whitespace` (not full format) to keep this fast — style/analyzer issues
# are still caught by TreatWarningsAsErrors at build time.

command -v jq >/dev/null 2>&1 || exit 0
command -v dotnet >/dev/null 2>&1 || exit 0

file=$(jq -r '.tool_input.file_path // empty' 2>/dev/null)
case "$file" in
  *.cs) ;;
  *) exit 0 ;;
esac

[ -f "$file" ] || exit 0

cd "${CLAUDE_PROJECT_DIR:-$(pwd)}" || exit 0

# --include paths must be relative to the working dir
rel=${file#"$CLAUDE_PROJECT_DIR/"}

dotnet format whitespace eShop.Web.slnf --include "$rel" --verbosity quiet >/dev/null 2>&1 || true
exit 0
