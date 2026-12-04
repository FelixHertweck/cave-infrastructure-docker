# shellcheck shell=bash
# Assertion helpers, sourced by the test scripts.

FAILED=0

# check NAME CMD...: passes if CMD succeeds, shows its output if not
check() {
    local name="$1" out
    shift
    if out=$("$@" 2>&1); then
        echo "  ok    $name"
    else
        echo "  FAIL  $name"
        [ -n "$out" ] && printf '%s\n' "$out" | head -n 20 | sed 's/^/        /'
        FAILED=$((FAILED + 1))
    fi
}

# not CMD...: succeeds if CMD fails
not() {
    "$@" || return 0
    printf 'unexpectedly true: %s\n' "$*"
    return 1
}

# has_opt FILE OPT: OPT is a case label in FILE's option parser ("--opt)", "-o|--opt)", "--opt | -o)")
has_opt() { grep -qE "^[[:space:]]*([^#)]*\|)?[[:space:]]*$2[[:space:]]*(\)|\|)" "$1"; }

# contains HAYSTACK NEEDLE
contains() {
    [[ "$1" == *"$2"* ]] && return
    printf 'expected "%s" in:\n%s\n' "$2" "$1"
    return 1
}

# has FILE TEXT: fixed-string grep
has() { grep -qF -- "$2" "$1"; }

section() { echo "== $1"; }

finish() {
    if [ "$FAILED" -gt 0 ]; then
        echo "$FAILED check(s) failed"
        exit 1
    fi
}
