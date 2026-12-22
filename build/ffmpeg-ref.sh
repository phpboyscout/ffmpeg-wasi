#!/bin/sh
# build/ffmpeg-ref.sh — print the upstream git ref for one of our FFmpeg versions.
#   sh build/ffmpeg-ref.sh n9.1.0   -> n9.1
#
# Our versions always have three parts, because colophon's tag pattern does.
# Upstream leaves the patch number off a .0 release.
set -eu

[ "$#" -eq 1 ] && [ -n "$1" ] || { echo "usage: ffmpeg-ref.sh <version>" >&2; exit 2; }

case "$1" in
n*.*.0) printf '%s\n' "${1%.0}" ;;
*)      printf '%s\n' "$1" ;;
esac
