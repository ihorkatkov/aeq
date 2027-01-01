#!/bin/sh
# Run from any directory. No build products go into the source tree.
set -eu
case "${CFLAGS:-}" in
    *-fsanitize=*|*-O0*|*-Og*|*-fprofile*) CFLAGS="$CFLAGS -DAEQ_INSTRUMENTED" ;;
esac
cd "$(dirname "$0")"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/plink-dsp.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# CFLAGS supports optional sanitizers or optimization-level overrides.
# shellcheck disable=SC2086
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Wpedantic -Werror ${CFLAGS:-} \
    -I../../Core ../../Core/PlinkDSP.c test_dsp.c -pthread -lm -o "$tmp/test_dsp"
"$tmp/test_dsp"
"${CC:-cc}" -std=c11 -O3 -Wall -Wextra -Wpedantic -Werror ${CFLAGS:-} effects.c -lm -o "$tmp/effects"
"$tmp/effects"
