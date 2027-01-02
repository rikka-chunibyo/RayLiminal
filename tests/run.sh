#!/usr/bin/env bash
# Runs every test, several at a time. Set GODOT_BIN if Godot 4.5 is not called "godot".
set -uo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export GODOT="${GODOT_BIN:-godot}"
LOGS="$(mktemp -d)"
export LOGS PYTHONDONTWRITEBYTECODE=1
trap 'rm -rf -- "$LOGS"' EXIT

# Each test gets its own settings, so none of them touches those of the user or of another test.
run_test() {
    local name="$1" home="$LOGS/$1.home" log="$LOGS/$1.log" status=0
    shift
    mkdir -p -m 700 -- "$home"
    HOME="$home" XDG_RUNTIME_DIR="$home" XDG_DATA_HOME="$home" XDG_CONFIG_HOME="$home" XDG_CACHE_HOME="$home" \
        timeout 120 "$@" >"$log" 2>&1 </dev/null || status=$?
    # Godot can report a broken script and still end as if all went well.
    if (( status == 0 )) && ! grep -qaE '^(SCRIPT ERROR|Traceback)' "$log"; then
        echo "passed  $name"
        return
    fi
    printf 'FAILED  %s (exit status %s)\n' "$name" "$status"
    tail -n 40 -- "$log" | sed 's/^/    /'
    touch -- "$LOGS/failed"
}

run_named() {
    case "$1" in
        *.gd) run_test "${1##*/}" "$GODOT" --headless --path . --script "$1" ;;
        *.py) run_test "${1##*/}" python3 -m unittest "$1" ;;
        smoke) run_test smoke "$GODOT" --headless --path . -- --smoke-test ;;
        rendering) run_test rendering xvfb-run -a "$GODOT" --path . --audio-driver Dummy -- --smoke-test ;;
    esac
}
export -f run_test run_named

if [[ ! -d .godot/imported ]]; then
    "$GODOT" --headless --path . --import >"$LOGS/import.log" 2>&1 </dev/null || { cat -- "$LOGS/import.log"; exit 1; }
fi
tests=(tests/*.gd tests/test_*.py smoke)
if command -v xvfb-run >/dev/null; then
    tests+=(rendering)
fi
printf '%s\0' "${tests[@]}" | xargs -0 -P "$(( $(nproc) < 6 ? $(nproc) : 6 ))" -I{} bash -c 'run_named "$1"' _ {}
[[ ! -e "$LOGS/failed" ]]
