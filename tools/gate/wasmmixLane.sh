#!/usr/bin/env bash
# The wasmmix gate lane: the boundary unit modules and every wasmmix program on the candidate in MSC. WASMMIX_ONLY names
# programs and skips the units (a triage rerun of a named program).
set -uo pipefail

EMSDK_HOME=$HOME/projects/emsdk
[ -f "$EMSDK_HOME/emsdk_env.sh" ] || { echo "wasmmix setup: emsdk not found at ~/projects/emsdk"; exit 2; }
source "$EMSDK_HOME/emsdk_env.sh" >/dev/null 2>&1
command -v emcc >/dev/null || { echo "wasmmix setup: emcc is not on PATH after sourcing ~/projects/emsdk/emsdk_env.sh"; exit 2; }
[ -n "${MSC:-}" ] || { echo "wasmmix setup: MSC names no candidate"; exit 2; }

if [ -n "${WASMMIX_ONLY:-}" ]; then
  "$MSC" run src/test/wasmmix/run.ms
else
  HARNESS="$MSC" bash src/test/wasmmix/check.sh
fi
