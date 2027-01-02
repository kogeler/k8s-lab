#!/usr/bin/env bash
# The programs of the harness, before the first target of a `make` (tools.mk): those of .tool-paths are there in the versions of .tool-versions,
# .cache/bin/ links to them, .venv has the packages of uv.lock. No program is installed here: what is missing or has another version stops the run.
#   tools.sh <k8s-lab> <.tool-paths>          check and link
#   tools.sh <k8s-lab> <.tool-paths> show     print them as well
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Nothing of the caller's decides which Python or which directory uv takes; terraform asks no server whether it is the newest.
unset VIRTUAL_ENV PYTHONPATH PYTHONHOME UV_PYTHON UV_PROJECT UV_PROJECT_ENVIRONMENT UV_MANAGED_PYTHON UV_NO_MANAGED_PYTHON
export UV_PYTHON_DOWNLOADS=never CHECKPOINT_DISABLE=1

root=$1 list=$2 show=${3:-}
bin=$root/.cache/bin
cd "$root"

if [ ! -f "$list" ]; then
  echo "ERROR: no $list: the paths of the installed programs. Copy $root/.tool-paths.example there and put in where they are." >&2
  exit 1
fi

declare -A wanted path found
while read -r name version _; do wanted[$name]=$version; done < <(grep -v '^ *#' .tool-versions | grep .)
wanted[python]=$(<.python-version)
errors=()
while read -r name where _; do
  if [ -z "${wanted[$name]:-}" ]; then errors+=("$name: neither in .tool-versions nor python")
  elif [[ $where != /* ]]; then errors+=("$name: '$where' is no full path")
  elif [ ! -f "$where" ] || [ ! -x "$where" ]; then errors+=("$name ${wanted[$name]} is wanted, and $where is no program")
  else path[$name]=$where; fi
done < <(grep -v '^ *#' "$list" | grep .)

# All at once: each takes up to a third of a second.
said=$(mktemp -d)
trap 'rm -rf "$said"' EXIT
for name in "${!path[@]}"; do
  case $name in
    helm) ask=(version --short) ;;
    kubectl) ask=(version --client) ;;
    kubeconform) ask=(-v) ;;
    actionlint) ask=(-version) ;;
    *) ask=(--version) ;;
  esac
  (cd "$said" && "${path[$name]}" "${ask[@]}" >"$said/$name" 2>&1 </dev/null || true) &
done
wait
for name in "${!path[@]}"; do
  [[ $(<"$said/$name") =~ [0-9]+\.[0-9]+\.[0-9]+ ]] && found[$name]=${BASH_REMATCH[0]} || found[$name]=unknown
  have=${found[$name]} want=${wanted[$name]}
  case $name in
    python) have=${have%.*} ;;                  # .python-version names the minor version
    kubectl) have=${have%.*} want=${want%.*} ;;  # Kubernetes promises compatibility by minor version
  esac
  [ "$have" = "$want" ] || errors+=("$name ${wanted[$name]} is wanted, ${path[$name]} is ${found[$name]}")
done
for name in python uv; do [ -n "${path[$name]:-}" ] || [ ${#errors[@]} -gt 0 ] || errors+=("$name: not there"); done
if [ ${#errors[@]} -gt 0 ]; then
  echo "ERROR: $list and the versions of $root do not fit; nothing is installed for you:" >&2
  printf '  %s\n' "${errors[@]}" | sort >&2
  exit 1
fi

# Two runs of make in one checkout do not build the same thing at once.
mkdir -p "$bin"
exec 9>"$root/.cache/tools.lock"
flock 9
for name in "${!wanted[@]}"; do
  case $name in python) continue ;; opentofu) link=$bin/tofu ;; *) link=$bin/$name ;; esac
  if [ -n "${path[$name]:-}" ]; then
    [ "$(readlink "$link" || true)" = "${path[$name]}" ] || ln -sfn "${path[$name]}" "$link"
  else
    # Whoever calls it is told so, and does not get the one the system happens to have.
    rm -f "$link"
    printf '#!/bin/sh\necho "ERROR: %s %s is not in %s" >&2\nexit 127\n' "$name" "${wanted[$name]}" "$list" >"$link"
    chmod +x "$link"
  fi
done

made_of="$(sha256sum pyproject.toml uv.lock) ${path[python]} ${found[python]}"
if [ "$(cat .venv/.made-of 2>/dev/null)" != "$made_of" ] || [ ! -x .venv/bin/python3 ]; then
  echo "== .venv from uv.lock, with ${path[python]}" >&2
  "${path[uv]}" sync --quiet --locked --all-groups --python "${path[python]}" >&2
  echo "$made_of" >.venv/.made-of
fi

if [ "$show" = show ]; then
  for name in "${!wanted[@]}"; do printf '%-15s %-9s %-9s %s\n' "$name" "${wanted[$name]}" "${found[$name]:--}" "${path[$name]:-not in .tool-paths}"; done | sort
fi
