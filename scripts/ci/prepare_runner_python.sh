#!/bin/sh
set -eu

# setup-uv selects a version, but a fresh Actions job may have no interpreter
# until its first uv run. Prepare only the managed interpreter in runner temp.
# The same entry points run in MCP qualification and release packaging.
if [ "${GITHUB_ACTIONS:-}" = true ] && [ -n "${RUNNER_TEMP:-}" ] && [ -n "${UV_PYTHON:-}" ]; then
  case "${UV_PYTHON_INSTALL_DIR:-}" in
    "$RUNNER_TEMP"/*) uv python install --no-bin "$UV_PYTHON" ;;
  esac
fi
