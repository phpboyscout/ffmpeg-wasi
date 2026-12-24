#!/bin/sh
# build/notices.sh — the third-party licence notices a release carries.
#
#   notices.sh collect MAP ENGINE   gather the licence texts for one linked engine
#                                   into notices/<engine name>/ beside it
#   notices.sh render DIR           print one notices file for every engine in DIR
#
# The list comes from the linker's map rather than from the build's profile, so
# an engine names a library only if code from it was linked in. An archive this
# script does not know stops the build.
set -eu

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
: "${PREFIX:=/opt/vendor}"
: "${FFMPEG_SRC:=/ffmpeg}"
: "${WASI_SDK:=/opt/wasi-sdk}"

# component ARCHIVE — the id of the library an archive was built from.
component() {
  case "$1" in
    libavcodec.a|libavfilter.a|libavformat.a|libavutil.a|libswresample.a|libswscale.a) echo ffmpeg ;;
    libz.a)                                  echo zlib ;;
    libopenh264.a)                           echo openh264 ;;
    libx264.a)                               echo x264 ;;
    libx265.a)                               echo x265 ;;
    libSvtAv1Enc.a)                          echo svtav1 ;;
    libopus.a)                               echo opus ;;
    libmp3lame.a)                            echo lame ;;
    libogg.a)                                echo ogg ;;
    libvorbis.a|libvorbisenc.a|libvorbisfile.a) echo vorbis ;;
    libwebp.a|libwebpmux.a|libwebpdemux.a|libwebpdecoder.a|libsharpyuv.a) echo webp ;;
    libvpx.a)                                echo libvpx ;;
    libfreetype.a)                           echo freetype ;;
    libharfbuzz.a|libharfbuzz-subset.a)      echo harfbuzz ;;
    libfribidi.a)                            echo fribidi ;;
    libass.a)                                echo libass ;;
    libdav1d.a)                              echo dav1d ;;
    libc++.a|libc++abi.a|libclang_rt.builtins.a) echo llvm ;;
    libc.a|libm.a|libsetjmp.a|libwasi-emulated-*.a) echo wasi-libc ;;
    # GCC's and glibc's link-time stubs, whose licences except them from notice.
    libgcc.a|libgcc_eh.a|libc_nonshared.a)   echo none ;;
    *) echo "notices: no licence recorded for linked archive $1; add it to build/notices.sh" >&2; return 1 ;;
  esac
}

# describe ID — sets TITLE, LICENCE, ROOT and FILES (relative to ROOT).
describe() {
  ROOT="/$1"; FILES=COPYING
  case "$1" in
    ffmpeg-wasi) TITLE="ffmpeg-wasi engine"; LICENCE="MIT"; ROOT="$HERE/.."; FILES=LICENSE ;;
    cjson)     TITLE="cJSON"; LICENCE="MIT"; ROOT="$HERE/../src/third_party/cJSON"; FILES=LICENSE ;;
    ffmpeg)    TITLE="FFmpeg"; ROOT="$FFMPEG_SRC"
               LICENCE="LGPL-2.1-or-later (GPL-2.0-or-later as built in the gpl engines)"
               FILES="LICENSE.md COPYING.LGPLv2.1 COPYING.GPLv2" ;;
    zlib)      TITLE="zlib"; LICENCE="Zlib"; FILES=LICENSE ;;
    openh264)  TITLE="OpenH264"; LICENCE="BSD-2-Clause"; FILES=LICENSE ;;
    x264)      TITLE="x264"; LICENCE="GPL-2.0-or-later" ;;
    x265)      TITLE="x265"; LICENCE="GPL-2.0-or-later" ;;
    svtav1)    TITLE="SVT-AV1"; LICENCE="BSD-3-Clause-Clear, with the AOMedia patent licence"
               FILES="LICENSE.md LICENSE-BSD2.md PATENTS.md third_party/cpuinfo/LICENSE third_party/fastfeat/LICENSE third_party/safestringlib/LICENSE" ;;
    opus)      TITLE="Opus"; LICENCE="BSD-3-Clause" ;;
    lame)      TITLE="LAME (https://lame.sourceforge.io)"; LICENCE="LGPL-2.0-or-later"; FILES="COPYING LICENSE" ;;
    ogg)       TITLE="libogg"; LICENCE="BSD-3-Clause" ;;
    vorbis)    TITLE="libvorbis"; LICENCE="BSD-3-Clause" ;;
    webp)      TITLE="libwebp"; LICENCE="BSD-3-Clause"; FILES="COPYING PATENTS" ;;
    libvpx)    TITLE="libvpx"; LICENCE="BSD-3-Clause"; FILES="LICENSE PATENTS third_party/x86inc/LICENSE" ;;
    freetype)  TITLE="FreeType"; LICENCE="FTL in the lgpl engines, GPL-2.0-or-later in the gpl engines"
               FILES="LICENSE.TXT docs/FTL.TXT docs/GPLv2.TXT src/bdf/README src/pcf/README" ;;
    harfbuzz)  TITLE="HarfBuzz"; LICENCE="MIT-Modern-Variant" ;;
    fribidi)   TITLE="FriBidi"; LICENCE="LGPL-2.1-or-later" ;;
    libass)    TITLE="libass"; LICENCE="ISC" ;;
    dav1d)     TITLE="dav1d"; LICENCE="BSD-2-Clause"; FILES="COPYING doc/PATENTS" ;;
    llvm)      TITLE="LLVM runtime libraries"; LICENCE="Apache-2.0 WITH LLVM-exception"
               ROOT="$HERE/licenses/llvm"; FILES=LICENSE.TXT ;;
    wasi-libc) TITLE="wasi-libc"; LICENCE="Apache-2.0 WITH LLVM-exception, Apache-2.0 and MIT"
               ROOT="$HERE/licenses/wasi-libc"
               FILES="LICENSE LICENSE-APACHE-LLVM LICENSE-APACHE LICENSE-MIT musl-COPYRIGHT cloudlibc-LICENSE" ;;
    *) echo "notices: unknown component $1" >&2; return 1 ;;
  esac
}

# source_of ID — where its source came from, as the build recorded it.
source_of() {
  case "$1" in
    ffmpeg-wasi|cjson) echo "https://gitlab.com/phpboyscout/ffmpeg-wasi" ;;
    llvm)      echo "https://github.com/llvm/llvm-project $(sed -n 's/^llvm: //p' "$WASI_SDK/VERSION")" ;;
    wasi-libc) echo "https://github.com/WebAssembly/wasi-libc $(sed -n 's/^wasi-libc: //p' "$WASI_SDK/VERSION")" ;;
    *)         cat "$PREFIX/sources/$1" ;;
  esac
}

collect() { # map engine
  dir="$(dirname -- "$2")/notices/$(basename -- "$2")"
  rm -rf "$dir"
  mkdir -p "$dir"
  archives="$(grep -oE '[^ /]+\.a\(' "$1" | tr -d '(' | sort -u)"
  ids="ffmpeg-wasi cjson"
  for a in $archives; do
    id="$(component "$a")"
    [ "$id" = none ] || ids="$ids $id"
  done
  case " $ids " in *" ffmpeg "*) ;; *) echo "notices: $1 names no FFmpeg archive" >&2; exit 1 ;; esac
  for id in $ids; do
    [ -d "$dir/$id" ] && continue
    describe "$id"
    src="$(source_of "$id")"
    mkdir "$dir/$id"
    printf '%s\nLicence: %s\nSource:  %s\n' "$TITLE" "$LICENCE" "$src" > "$dir/$id/ABOUT"
    for f in $FILES; do
      cp "$ROOT/$f" "$dir/$id/$(printf '%s' "$f" | tr / _)"
    done
  done
  echo "notices: $(basename -- "$2") contains:$(cd "$dir" && printf ' %s' *)"
}

rule() { printf '\n%s\n' "================================================================================"; }

render() { # dir
  cd "$1"
  engines=""
  for f in ffmpeg-wasi-*; do
    case "$f" in *.gz) continue ;; esac
    [ -f "$f" ] || continue
    [ -f "notices/$f/ffmpeg/ABOUT" ] || { echo "notices: $f has no collected notices" >&2; exit 1; }
    engines="$engines $f"
  done
  [ -n "$engines" ] || { echo "notices: no engines in $1" >&2; exit 1; }

  cat <<'TXT'
THIRD-PARTY NOTICES FOR FFMPEG-WASI

This file covers the engines published with it. The first part lists what each
engine contains and the licence the engine as a whole is under. The second part
gives each component's source and licence texts.

The ffmpeg-wasi build scripts, with the patches they apply, are at
https://gitlab.com/phpboyscout/ffmpeg-wasi under this release's tag. With the
sources named below they are what each engine is built from.

The native drivers load zlib and the C and C++ runtime libraries from the system
they run on, and do not contain them.
TXT

  rule; echo "WHAT EACH ENGINE CONTAINS"
  for e in $engines; do
    case "$e" in *-gpl|*-gpl.wasm) l=GPL-2.0-or-later ;; *) l=LGPL-2.1-or-later ;; esac
    printf '\n%s (%s)\n' "$e" "$l"
    for a in notices/"$e"/*/ABOUT; do printf '  - %s\n' "$(head -n 1 "$a")"; done
  done

  rule
  cat <<'TXT'
ACKNOWLEDGEMENTS

This software uses libraries from the FFmpeg project.

This software is based in part on the work of the Independent JPEG Group. FFmpeg
carries modified copies of three of its files: jfdctfst.c, jfdctint_template.c
and jrevdct.c.
TXT
  if ls notices/*/freetype/ABOUT >/dev/null 2>&1; then
    printf '\nPortions of this software are copyright (c) 1996-2024 The FreeType Project\n(www.freetype.org). All rights reserved.\n'
  fi

  for id in $(for p in notices/*/*/ABOUT; do basename "$(dirname "$p")"; done | sort -u); do
    first=""
    for d in notices/*/"$id"; do
      if [ -z "$first" ]; then first="$d"; continue; fi
      diff -r "$first" "$d" >&2 || { echo "notices: $first and $d disagree" >&2; exit 1; }
    done
    rule; cat "$first/ABOUT"
    for t in "$first"/*; do
      case "$t" in */ABOUT) continue ;; esac
      printf '\n--- %s ---\n\n' "$(basename "$t")"
      cat "$t"
    done
  done
}

case "${1:-}" in
  collect) [ $# -eq 3 ] || { echo "usage: notices.sh collect MAP ENGINE" >&2; exit 2; }; collect "$2" "$3" ;;
  render)  [ $# -eq 2 ] || { echo "usage: notices.sh render DIR" >&2; exit 2; }; render "$2" ;;
  *) echo "usage: notices.sh collect MAP ENGINE | render DIR" >&2; exit 2 ;;
esac
