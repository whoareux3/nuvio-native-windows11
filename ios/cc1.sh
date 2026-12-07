#!/usr/bin/env bash
# Compiles ONE source file; called in parallel by build-ios.sh through xargs.
# usage: cc1.sh <source>      env: NV_CC (compiler words), NV_CFLAGS, NV_OBJ
# (word-split on purpose: build-ios.sh refuses a checkout path with spaces)
f="$1"
n="$(echo "$f" | tr '/' '_')"
case "$f" in *.m) extra="-fobjc-arc" ;; *) extra="" ;; esac
# shellcheck disable=SC2086
if ! $NV_CC $NV_CFLAGS $extra -c "$f" -o "$NV_OBJ/$n.o" 2>"$NV_OBJ/$n.err"; then
  echo "$f" >> "$NV_OBJ/fails.txt"
fi
