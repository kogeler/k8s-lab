#!/usr/bin/env bash
# For a job of GitHub Actions only: .tool-paths (tools.mk) from the programs its steps have installed, and a Python of the version in
# .python-version, which uv brings when the runner has none. On a machine of somebody's own nothing is installed, and its owner writes the file.
#   .github/tool-paths.sh helm terraform …    names of .tool-versions; uv is always there
set -euo pipefail
cd "$(dirname "$0")/.."

[ "${GITHUB_ACTIONS:-}" = true ] || { echo "ERROR: only in GitHub Actions; elsewhere copy .tool-paths.example to .tool-paths" >&2; exit 1; }

python=$(<.python-version)
uv python find --system "$python" >/dev/null 2>&1 || uv python install "$python"
{
  echo "python $(uv python find --system "$python")"
  for name in uv "$@"; do
    where=$(command -v "${name/opentofu/tofu}")
    echo "$name $where"
  done
} >.tool-paths
cat .tool-paths
