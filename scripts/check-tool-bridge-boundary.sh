#!/usr/bin/env bash
# fork(byok): src/core/tool_bridge is the fxtool bridge that lets a command
# run by fx's shell tool call the session's tools (docs/fork-port/code-mode.md).
# Code outside it imports only its front door, tool_bridge.zig.
# scripts/check_boundaries.py holds the rule and runs the check.

set -euo pipefail

# The repository root is the folder above this script's, found from the
# script's own path with no command substitution, so a line break at the
# end of a folder's name stays in it.
case "${BASH_SOURCE[0]}" in
  */*) scripts_dir="${BASH_SOURCE[0]%/*}" ;;
  *) scripts_dir=. ;;
esac
CDPATH='' cd -- "$scripts_dir/.."

exec python3 -B -m scripts.check_boundaries tool-bridge
