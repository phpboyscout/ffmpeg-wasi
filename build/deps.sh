#!/bin/sh
# build/deps.sh — build the external codec libraries a variant needs into $PREFIX,
# for the libav* build to link against. Build orchestration only; MIT.
#   VARIANT=gpl sh build/deps.sh
set -eu
HERE_DEPS="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091  # sourced at build time
. "$HERE_DEPS/toolchain.sh"

: "${VARIANT:=lgpl}"
: "${PROFILE:=lean}"                # lean | intermediate | full — spec 0022; 0018 libs are intermediate, 0023 heavy encoders are full (native)
# x264 has no release tags; pin an exact commit for a reproducible build (fetched
# by SHA — the branch is only a hint). Bump X264_COMMIT to advance it.
: "${X264_COMMIT:=b35605ace3ddf7c1a5d67a2eb553f034aef41d55}"
: "${ZLIB_VERSION:=v1.3.1}"
: "${OPENH264_VERSION:=v2.6.0}"     # H.264 encode for both variants (BSD source)
# Heavy native-only encoders (spec 0023, the full profile). x265 is GPL → the gpl
# variant only; SVT-AV1 is BSD-3-Clause-Clear + AOM patent grant → both variants.
# Both are cmake, thread- + asm-hungry — impractical in wasm (0023 deferred them
# there), first-class native. git-pinned like the other native encoders.
: "${X265_VERSION:=3.6}"            # libx265 (GPL) — HEVC encode; full/gpl only
: "${SVTAV1_VERSION:=v2.3.0}"       # SVT-AV1 (BSD) — AV1 encode; full, both variants
# libdav1d (BSD) — AV1 *decode* (spec 0023 D-0023-C). Native-only: dav1d is
# thread-architected, and FFmpeg's in-tree `av1` decoder is hwaccel-only, so
# software AV1 decode needs this lib. meson build, real asm + threads.
: "${DAV1D_VERSION:=1.5.0}"         # dav1d (BSD) — AV1 decode; intermediate + full, both variants
# External LGPL/BSD encoder libs (spec 0018) — intermediate profile only. Each
# tarball is pinned by SHA-256 (verified in fetch_tarball); bump version + digest
# together.
: "${OPUS_VERSION:=1.5.2}"          # libopus (BSD) — Opus encode
OPUS_SHA256=65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1
: "${LAME_VERSION:=3.100}"          # libmp3lame (LGPL) — MP3 encode
LAME_SHA256=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e
: "${OGG_VERSION:=1.3.5}"           # libogg (BSD) — Vorbis container dependency
OGG_SHA256=0eb4b4b9420a0f51db142ba3f9c64b333f826532dc0f48c6410ae51f4799b664
: "${VORBIS_VERSION:=1.3.7}"        # libvorbis (BSD) — Vorbis encode
VORBIS_SHA256=0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab
: "${WEBP_VERSION:=1.4.0}"          # libwebp (BSD) — WebP encode
WEBP_SHA256=61f873ec69e3be1b99535634340d5bde750b2e4447caa1db9f61be3fd49ab1e5
: "${VPX_VERSION:=v1.14.1}"         # libvpx (BSD) — VP8/VP9 encode (the heavyweight)
# Text/subtitle burn-in libs (spec 0019, via the meson toolchain of spec 0029).
: "${FREETYPE_VERSION:=2.13.3}"     # freetype (FTL) — glyph rasteriser (drawtext + libass)
FREETYPE_SHA256=5c3a8e78f7b24c20b25b54ee575d6daa40007a5f4eea2845861c3409b3021747
: "${HARFBUZZ_VERSION:=8.5.0}"      # harfbuzz (MIT) — shaping; FFmpeg 8 drawtext requires it
HARFBUZZ_SHA256=77e4f7f98f3d86bf8788b53e6832fb96279956e1c3961988ea3d4b7ca41ddc27
: "${FRIBIDI_VERSION:=1.0.16}"      # fribidi (LGPL) — bidi; libass requires it
FRIBIDI_SHA256=1b1cde5b235d40479e91be2f0e88a309e3214c8ab470ec8a2744d82a5a9ea05c
: "${LIBASS_VERSION:=0.17.3}"       # libass (ISC) — subtitles/ass burn-in
LIBASS_SHA256=da7c348deb6fa6c24507afab2dee7545ba5dd5bbf90a137bfe9e738f7df68537

mkdir -p "$PREFIX"

# record_source <destdir> <url> [ref] — note where a library came from, for the
# licence notices (build/notices.sh).
record_source() {
  mkdir -p "$PREFIX/sources"
  printf '%s\n' "$2${3:+ $3}" > "$PREFIX/sources/$(basename -- "$1")"
}

# git_clone <url> <ref> <destdir> — clone one pinned ref, with the same retry
# discipline fetch_tarball has had since the release CDNs proved flaky.
#
# The clones never got it, and they are now the dominant cause of a red pipeline:
# five jobs in one run died on code.videolan.org returning a 502 or an HTML error
# page mid-git-protocol, each after already spending minutes building the
# dependencies ahead of it (ffmpeg-wasi#33).
#
# The exposure is structural rather than bad luck. A release build needs four
# third-party hosts healthy at the same moment — code.videolan.org (x264, dav1d),
# bitbucket.org (x265), gitlab.com (SVT-AV1) and github.com (zlib, openh264,
# libvpx) — and the `full` profiles need the most of them and take the longest, so
# they are both the likeliest to be hit and the most expensive to redo.
#
# The destination is removed before each attempt: a clone that dies part-way
# leaves a directory behind, and git refuses to clone into one that is not empty,
# so without this the retry fails for a different reason than the original.
git_clone() {
  record_source "$3" "$1" "$2"
  url="$1"; ref="$2"; dest="$3"
  n=0
  while [ "$n" -lt 5 ]; do
    n=$((n + 1))
    rm -rf "$dest"
    if git clone "$url" --depth=1 --branch "$ref" "$dest"; then
      return 0
    fi
    echo "clone: $url@$ref failed (attempt $n/5)" >&2
    sleep $((n * 5))
  done
  echo "clone: giving up on $url@$ref after $n attempts" >&2
  return 1
}

# fetch_tarball <destdir> <sha256> <url...> — download, verify, and extract a
# release tarball (which ships a pre-generated ./configure, so the image needs no
# autoconf/automake). Tries each mirror URL in turn with retries (release CDNs —
# SourceForge, xiph — 502/stall often enough that a single URL makes the build
# flaky), and rejects any download whose SHA-256 doesn't match the pinned digest,
# so a compromised/altered mirror can't slip tainted source into the artifact.
fetch_tarball() {
  dest="$1"; sha="$2"; shift 2
  record_source "$dest" "$1"
  mkdir -p "$dest"
  for url in "$@"; do
    if curl -fsSL --retry 4 --retry-all-errors --retry-delay 3 -o /tmp/fetch.tgz "$url"; then
      got=$(sha256sum /tmp/fetch.tgz | cut -d' ' -f1)
      if [ "$got" != "$sha" ]; then
        echo "fetch: $url sha256 mismatch (got $got, want $sha) — trying next mirror" >&2
        rm -f /tmp/fetch.tgz
        continue
      fi
      # tar auto-detects the compression (gzip / xz — harfbuzz + fribidi ship .tar.xz).
      tar xf /tmp/fetch.tgz -C "$dest" --strip-components=1 && rm -f /tmp/fetch.tgz && return 0
    fi
    echo "fetch: $url failed — trying next mirror" >&2
  done
  echo "fetch: all mirrors failed (or checksum mismatched) for $dest" >&2
  return 1
}

# The vendored config.sub (build/config.sub, committed to the repo) is a modern
# one that knows the wasm32-wasi triple — the older autotools libs' bundled copies
# predate wasm and reject it ("machine wasm32 not recognized"). Vendoring it (vs
# fetching a moving gcc master each build) makes the build deterministic + offline.
FRESH_CONFIG_SUB="$HERE_DEPS/config.sub"
fetch_config_sub() {
  [ -f "$FRESH_CONFIG_SUB" ] || { echo "deps: vendored config.sub missing at $FRESH_CONFIG_SUB" >&2; return 1; }
}

# The autotools cross-compile shape shared by the 0018 audio libs: a fake host
# triple to force cross mode (CC/CFLAGS from toolchain.sh do the real wasm32-wasi
# targeting), asm off, static only, and LD routed through clang (mirrors x264).
# Drops the fresh config.sub in first so the wasm host triple canonicalises.
autotools_configure() {
  fetch_config_sub
  cp "$FRESH_CONFIG_SUB" config.sub
  LD="$CC" \
  LDFLAGS="--target=wasm32-wasip1 --sysroot=$WASI_SYSROOT $WASI_EMULATED_LIBS" \
  ./configure --host=wasm32-wasi --prefix="$PREFIX" \
    --enable-static --disable-shared "$@"
}

# meson_list turns its arguments into a meson string-list body ('a','b',…), single-
# quoting each and escaping any embedded single quote, so a flag value can't break
# the meson parse. (Each argument is one list element — a flag must not itself
# contain a space; the toolchain's paths are space-free by construction.)
meson_list() {
  out=""
  for w in "$@"; do
    esc=$(printf '%s' "$w" | sed "s/'/'\\\\''/g")
    out="$out'$esc',"
  done
  printf '%s' "${out%,}"
}

# write_meson_cross emits a meson cross-file for wasm32-wasi (spec 0029) from the
# toolchain's $CFLAGS — harfbuzz + fribidi are meson-only. c_args/cpp_args carry the
# exact same wasm target flags as the rest of the build. needs_exe_wrapper=true: the
# sandbox can't run the wasm output during the build.
# The binaries key is spelled pkgconfig, NOT pkg-config. The hyphenated form is a
# newer alias that meson honours for the HOST machine only from 1.3 or so; on 1.0
# a cross build finds no pkg-config at all and every dependency comes back
# missing. That surfaced from harfbuzz as "Dependency 'freetype2' is required but
# not found", a long way from a key spelling in this file. It held for as long as
# it did only because the wasm image carried no meson and the job apt-installed
# Ubuntu noble's. Checked both ways: the canonical key works on 1.0.1 and 1.3.2,
# the alias only on 1.3.2.
write_meson_cross() {
  # shellcheck disable=SC2086  # $CFLAGS is deliberately split into per-flag args
  cargs=$(meson_list $CFLAGS)
  # shellcheck disable=SC2086
  ldargs=$(meson_list --target=wasm32-wasip1 --sysroot="$WASI_SYSROOT" $WASI_EMULATED_LIBS)
  cat > /tmp/wasi-cross.txt <<EOF
[binaries]
c = 'clang'
cpp = 'clang++'
ar = 'llvm-ar'
strip = 'llvm-strip'
pkgconfig = 'pkg-config'

[host_machine]
system = 'wasi'
cpu_family = 'wasm32'
cpu = 'wasm32'
endian = 'little'

[properties]
needs_exe_wrapper = true

[built-in options]
c_args = [$cargs]
c_link_args = [$ldargs]
cpp_args = [$cargs]
cpp_link_args = [$ldargs]
EOF
}

# --- native build helpers (spec 0028) --------------------------------------
# The native-target equivalents of autotools_configure / write_meson_cross: no
# cross host, no wasm flags, real asm + threads. Each intermediate lib's build
# function branches on TARGET to reuse the shared fetch above.
native_configure() {
  ./configure --prefix="$PREFIX" --enable-static --disable-shared "$@" \
    || { echo "native configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
  make -j"$(nproc)" install
}

native_meson() {
  # --libdir=lib pins the pkgconfig/.pc + .a under $PREFIX/lib (meson defaults to
  # the Debian multiarch lib/x86_64-linux-gnu, which our PKG_CONFIG_PATH doesn't
  # scan — so a downstream lib, e.g. libass looking for fribidi, wouldn't find it).
  meson setup build --prefix="$PREFIX" --libdir=lib --default-library=static --buildtype=release "$@" \
    || { echo "native meson setup failed"; tail -40 build/meson-logs/meson-log.txt 2>/dev/null; exit 1; }
  ninja -C build install
}

# build_libopus — Opus encode (BSD). Autotools; asm/rtcd/intrinsics off for the
# portable C path (spec 0018).
build_libopus() {
  fetch_tarball /opus "$OPUS_SHA256" \
    "https://downloads.xiph.org/releases/opus/opus-${OPUS_VERSION}.tar.gz" \
    "https://ftp.osuosl.org/pub/xiph/releases/opus/opus-${OPUS_VERSION}.tar.gz"
  cd /opus
  if [ "$TARGET" = native ]; then
    native_configure --disable-doc --disable-extra-programs
  else
    autotools_configure --disable-asm --disable-rtcd --disable-intrinsics \
      --disable-doc --disable-extra-programs \
      || { echo "opus configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libopus built → $PREFIX"
}

# build_libmp3lame — MP3 encode (LGPL). Old autotools; force the wasi-compat
# shims and drop the frontend/gtk test.
build_libmp3lame() {
  fetch_tarball /lame "$LAME_SHA256" \
    "https://downloads.sourceforge.net/project/lame/lame/${LAME_VERSION}/lame-${LAME_VERSION}.tar.gz" \
    "https://ftp.osuosl.org/pub/blfs/conglomeration/lame/lame-${LAME_VERSION}.tar.gz"
  cd /lame
  if [ "$TARGET" = native ]; then
    native_configure --disable-frontend --disable-gtktest --disable-decoder
  else
    CFLAGS="$CFLAGS -include $HERE_DEPS/wasi-compat.h" \
    autotools_configure --disable-frontend --disable-gtktest --disable-decoder \
      || { echo "lame configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libmp3lame built → $PREFIX"
}

# build_libvorbis — Vorbis encode (BSD), on libogg (BSD). Two static archives.
build_libvorbis() {
  fetch_tarball /ogg "$OGG_SHA256" \
    "https://downloads.xiph.org/releases/ogg/libogg-${OGG_VERSION}.tar.gz" \
    "https://ftp.osuosl.org/pub/xiph/releases/ogg/libogg-${OGG_VERSION}.tar.gz"
  cd /ogg
  if [ "$TARGET" = native ]; then
    native_configure
  else
    autotools_configure \
      || { echo "libogg configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libogg built → $PREFIX"

  fetch_tarball /vorbis "$VORBIS_SHA256" \
    "https://downloads.xiph.org/releases/vorbis/libvorbis-${VORBIS_VERSION}.tar.gz" \
    "https://ftp.osuosl.org/pub/xiph/releases/vorbis/libvorbis-${VORBIS_VERSION}.tar.gz"
  cd /vorbis
  if [ "$TARGET" = native ]; then
    native_configure --disable-oggtest
  else
    autotools_configure --disable-oggtest \
      || { echo "libvorbis configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libvorbis built → $PREFIX"
}

# build_libwebp — WebP encode (BSD). Autotools (the release tarball ships
# configure); threads off (no pthreads), SIMD auto-disables for the wasm target.
# Installs libwebp + libwebpmux/demux + libsharpyuv and their .pc files.
build_libwebp() {
  fetch_tarball /webp "$WEBP_SHA256" \
    "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-${WEBP_VERSION}.tar.gz" \
    "https://github.com/webmproject/libwebp/releases/download/v${WEBP_VERSION}/libwebp-${WEBP_VERSION}.tar.gz"
  cd /webp
  if [ "$TARGET" = native ]; then
    native_configure
  else
    autotools_configure --disable-threading \
      || { echo "libwebp configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libwebp built → $PREFIX"
}

# build_libvpx — VP8/VP9 encode (BSD), the heavyweight of the five. libvpx has its
# own configure (not autotools): target=generic-gnu is the portable C path (no
# asm), and wasi has neither threads nor cpuid, so multithread + runtime CPU detect
# are off. VP9 encode is notably slow single-threaded (documented on the codec).
build_libvpx() {
  git_clone https://github.com/webmproject/libvpx.git "$VPX_VERSION" /libvpx
  cd /libvpx
  if [ "$TARGET" = native ]; then
    # libvpx pulls no external deps, so keep $PREFIX/include OFF its own compile
    # line (the global CFLAGS carries it): the vp8_ratectrl_rtc.cc C++ unit does
    # #include "vpx/vp8.h", and with $PREFIX/include on the path a parallel
    # `make install` feeds it a half-installed header whose "./vpx_image.h" isn't
    # copied yet — a build race. Clean flags + a separate install step both close it.
    CFLAGS="-O2 -g0 -fPIC" CXXFLAGS="-O2 -g0 -fPIC" \
    ./configure --target=x86_64-linux-gcc --prefix="$PREFIX" \
      --enable-static --disable-shared --enable-pic --enable-vp8 --enable-vp9 \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests \
      || { echo "libvpx (native) configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)"
    make install
  else
    LD="$CC" CROSS='' \
    ./configure --target=generic-gnu --prefix="$PREFIX" \
      --enable-static --disable-shared --enable-vp8 --enable-vp9 \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests \
      --disable-runtime-cpu-detect --disable-multithread \
      || { echo "libvpx configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libvpx built → $PREFIX"
}

# build_freetype — glyph rasteriser (FTL) for drawtext + libass (spec 0019).
# Autotools; every optional dependency (harfbuzz/brotli/png/bz2/zlib) is off — we
# need only core glyph rendering, and harfbuzz would circular-dep with freetype.
# freetype's real configure is in builds/unix, so its config.sub is refreshed too.
build_freetype() {
  fetch_tarball /freetype "$FREETYPE_SHA256" \
    "https://download.savannah.gnu.org/releases/freetype/freetype-${FREETYPE_VERSION}.tar.gz" \
    "https://downloads.sourceforge.net/freetype/freetype-${FREETYPE_VERSION}.tar.gz"
  cd /freetype
  if [ "$TARGET" = native ]; then
    native_configure --without-harfbuzz --without-brotli --without-png --without-bzip2 --without-zlib
  else
    fetch_config_sub
    [ -f builds/unix/config.sub ] && cp "$FRESH_CONFIG_SUB" builds/unix/config.sub
    autotools_configure --without-harfbuzz --without-brotli --without-png \
      --without-bzip2 --without-zlib \
      || { echo "freetype configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "freetype built → $PREFIX"
}

# build_harfbuzz — text-shaping engine (MIT), meson-built (spec 0029). FFmpeg 8's
# drawtext requires it (drawtext_filter_deps="libfreetype libharfbuzz"), and libass
# uses it for shaping. C++ — links libc++ at the final engine link. Everything but
# freetype integration is off. Slow to compile under -Oz (~5-8 min).
build_harfbuzz() {
  fetch_tarball /harfbuzz "$HARFBUZZ_SHA256" \
    "https://github.com/harfbuzz/harfbuzz/releases/download/${HARFBUZZ_VERSION}/harfbuzz-${HARFBUZZ_VERSION}.tar.xz"
  cd /harfbuzz
  if [ "$TARGET" = native ]; then
    native_meson -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
      -Dicu=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled
  else
    # -DHB_NO_MT: single-threaded harfbuzz (no std::atomic). meson pulls the threads
    # dep, so without this clang emits wasm atomic ops (i32.atomic.store) that
    # wazero rejects (the threads feature is off). Safe — the engine is single-threaded.
    CFLAGS="$CFLAGS -DHB_NO_MT" write_meson_cross
    meson setup build --cross-file /tmp/wasi-cross.txt --prefix="$PREFIX" \
      --default-library=static --buildtype=minsize \
      -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled \
      -Dicu=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled \
      || { echo "harfbuzz setup failed"; tail -40 build/meson-logs/meson-log.txt 2>/dev/null; exit 1; }
    ninja -C build install
  fi
  echo "harfbuzz built → $PREFIX"
}

# build_fribidi — Unicode bidi algorithm (LGPL), meson-built (spec 0029). Required
# by libass.
build_fribidi() {
  fetch_tarball /fribidi "$FRIBIDI_SHA256" \
    "https://github.com/fribidi/fribidi/releases/download/v${FRIBIDI_VERSION}/fribidi-${FRIBIDI_VERSION}.tar.xz"
  cd /fribidi
  if [ "$TARGET" = native ]; then
    native_meson -Ddocs=false -Dtests=false -Dbin=false
  else
    write_meson_cross
    meson setup build --cross-file /tmp/wasi-cross.txt --prefix="$PREFIX" \
      --default-library=static --buildtype=minsize -Ddocs=false -Dtests=false -Dbin=false \
      || { echo "fribidi setup failed"; tail -40 build/meson-logs/meson-log.txt 2>/dev/null; exit 1; }
    ninja -C build install
  fi
  echo "fribidi built → $PREFIX"
}

# build_libass — ASS/SSA + SRT/VTT rasteriser (ISC) for the subtitles/ass burn-in
# filters (spec 0019). Autotools, needs freetype + fribidi (+ harfbuzz for shaping),
# all built above. fontconfig is off — the sandbox has no system fonts, so fonts
# come from the mounted fs by path (D-0019-C); asm off for the portable path.
build_libass() {
  fetch_tarball /libass "$LIBASS_SHA256" \
    "https://github.com/libass/libass/releases/download/${LIBASS_VERSION}/libass-${LIBASS_VERSION}.tar.gz"
  cd /libass
  if [ "$TARGET" = native ]; then
    native_configure --disable-fontconfig --disable-require-system-font-provider --disable-libunibreak
  else
    autotools_configure --disable-fontconfig --disable-require-system-font-provider \
      --disable-libunibreak --disable-asm \
      || { echo "libass configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
    make -j"$(nproc)" install
  fi
  echo "libass built → $PREFIX"
}

# build_zlib cross-compiles zlib (permissive) to wasm32-wasi, static. FFmpeg's
# native PNG codec needs it, so both variants get it.
build_zlib() {
  git_clone https://github.com/madler/zlib.git "$ZLIB_VERSION" /zlib
  cd /zlib
  # zlib's configure uses CC/CFLAGS/AR from toolchain.sh; clang cross-links its tests.
  ./configure --prefix="$PREFIX" --eprefix="$PREFIX" --static \
    || { echo "zlib configure failed"; cat configure.log 2>/dev/null; exit 1; }
  make -j"$(nproc)" install
  echo "zlib built → $PREFIX"
}

# build_x264 cross-compiles libx264 (GPL) to wasm32-wasi, static, no asm/cli.
build_x264() {
  # Pin to an exact commit (x264 publishes no release tags): shallow-fetch just
  # that SHA so the build is reproducible regardless of where `stable` points.
  record_source /x264 https://code.videolan.org/videolan/x264.git "$X264_COMMIT"
  mkdir -p /x264 && cd /x264 && git init -q
  git remote add origin https://code.videolan.org/videolan/x264.git
  git fetch -q --depth=1 origin "$X264_COMMIT"
  git checkout -q FETCH_HEAD
  # x264's configure wants a host triple to cross-compile; "x86-gnu" + --disable-asm
  # selects the portable C path. CC/CFLAGS come from toolchain.sh; clang links the
  # test programs (no raw wasm-ld), so unset LD for x264's checks.
  LD="$CC" \
  CFLAGS="$CFLAGS -D_WASI_EMULATED_SIGNAL -include $HERE_DEPS/wasi-compat.h" \
  LDFLAGS="--target=wasm32-wasip1 --sysroot=$WASI_SYSROOT -lwasi-emulated-signal" \
  ./configure \
    --host=x86-gnu --prefix="$PREFIX" --exec-prefix="$PREFIX" \
    --enable-static --disable-cli --disable-asm --disable-opencl \
    --disable-avs --disable-gpac --disable-lsmash --bit-depth=8 \
    || { echo "x264 configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
  # wasm has no malloc.h.
  sed -i 's|#define HAVE_MALLOC_H.*|#define HAVE_MALLOC_H 0|' config.h || true
  make -j"$(nproc)" install-lib-static
  echo "libx264 built → $PREFIX"
}

# build_openh264 cross-compiles Cisco's openh264 (BSD-2-Clause) to wasm32-wasi,
# static, no asm, single-threaded. Both variants get it for H.264 encode. The
# artifact's AVC *patent* posture (self-compiled → outside Cisco's binary grant)
# is covered in docs/explanation/licensing.md.
build_openh264() {
  git_clone https://github.com/cisco/openh264.git "$OPENH264_VERSION" /openh264
  cd /openh264
  # Teach WelsThreadLib about wasip1: no <sys/sysctl.h>, no SCHED_FIFO, CPU count = 1.
  git apply "$HERE_DEPS/openh264-wasi.patch"
  # OS=linux only steers the Makefile's platform .mk — not the C preprocessor, which
  # never sees __linux__ for wasm. ARCH=generic + USE_ASM=No takes the portable C
  # path; USE_STACK_PROTECTOR=No drops __stack_chk_* the sysroot won't link;
  # -fno-exceptions/-fno-rtti keeps the archive free of unwind tables.
  make -j"$(nproc)" V=No \
    OS=linux ARCH=generic USE_ASM=No USE_STACK_PROTECTOR=No \
    CC="$CC" CXX="$CXX" AR="$AR" \
    CFLAGS="$CFLAGS" CXXFLAGS="$CXXFLAGS -fno-exceptions -fno-rtti" \
    libopenh264.a \
    || { echo "openh264 build failed"; exit 1; }
  # wasip1 has no pthreads; fold the single-threaded shim into the archive so it
  # resolves both FFmpeg's configure link-probe and the final engine link.
  # shellcheck disable=SC2086  # $CFLAGS is deliberately split into args
  "$CC" $CFLAGS -c "$HERE_DEPS/openh264-threads.c" -o openh264-threads.o
  "$AR" rs libopenh264.a openh264-threads.o
  # Install lib + public headers + a pkg-config file FFmpeg's configure can use.
  # (openh264's own .pc emits -lstdc++/-lpthread, neither present on wasi.)
  mkdir -p "$PREFIX/lib/pkgconfig" "$PREFIX/include/wels"
  cp libopenh264.a "$PREFIX/lib/"
  cp codec/api/wels/*.h "$PREFIX/include/wels/"
  cat > "$PREFIX/lib/pkgconfig/openh264.pc" <<EOF
prefix=$PREFIX
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: OpenH264
Description: Cisco OpenH264 — H.264 codec (wasm32-wasi, single-threaded)
Version: ${OPENH264_VERSION#v}
Libs: -L\${libdir} -lopenh264
Libs.private: -lc++ -lc++abi
Cflags: -I\${includedir}
EOF
  echo "openh264 built → $PREFIX"
}

# build_openh264_native — openh264 for the native driver (spec 0028): real x86
# asm + real pthreads, none of the wasm patches/shims. A static archive + pkg-config.
build_openh264_native() {
  git_clone https://github.com/cisco/openh264.git "$OPENH264_VERSION" /openh264
  cd /openh264
  make -j"$(nproc)" V=No OS=linux CC="$CC" CXX="$CXX" AR="$AR" libopenh264.a \
    || { echo "openh264 (native) build failed"; exit 1; }
  mkdir -p "$PREFIX/lib/pkgconfig" "$PREFIX/include/wels"
  cp libopenh264.a "$PREFIX/lib/"
  cp codec/api/wels/*.h "$PREFIX/include/wels/"
  cat > "$PREFIX/lib/pkgconfig/openh264.pc" <<EOF
prefix=$PREFIX
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: OpenH264
Description: Cisco OpenH264 — H.264 codec (native)
Version: ${OPENH264_VERSION#v}
Libs: -L\${libdir} -lopenh264
Libs.private: -lstdc++ -lm
Cflags: -I\${includedir}
EOF
  echo "openh264 (native) built → $PREFIX"
}

# build_x264_native — libx264 (GPL) for the native driver: real asm, static, PIC.
build_x264_native() {
  record_source /x264 https://code.videolan.org/videolan/x264.git "$X264_COMMIT"
  mkdir -p /x264 && cd /x264 && git init -q
  git remote add origin https://code.videolan.org/videolan/x264.git
  git fetch -q --depth=1 origin "$X264_COMMIT"
  git checkout -q FETCH_HEAD
  ./configure --prefix="$PREFIX" --enable-static --enable-pic --disable-cli \
    --disable-opencl --disable-avs --disable-gpac --disable-lsmash --bit-depth=8 \
    || { echo "x264 (native) configure failed"; tail -40 config.log 2>/dev/null; exit 1; }
  make -j"$(nproc)" install-lib-static
  echo "libx264 (native) built → $PREFIX"
}

# build_x265_native — libx265 (GPL) HEVC encode for the native driver (spec 0023,
# full profile, gpl variant only). cmake, static, 8-bit, no CLI. Real asm + threads
# — this is x265's home turf (why 0023 kept it out of wasm). PATENT CAVEAT mirrors
# openh264/x264: self-compiled → outside any binary patent grant; HEVC pools are
# active (no AVC-style sunset), so ship comply-on-demand (docs/explanation/licensing.md).
build_x265_native() {
  git_clone https://bitbucket.org/multicoreware/x265_git.git "$X265_VERSION" /x265
  # cmake root is source/; -DENABLE_PIC for the static-into-shared-driver link.
  cmake -S /x265/source -B /x265/build -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DENABLE_PIC=ON \
    || { echo "x265 (native) cmake failed"; exit 1; }
  cmake --build /x265/build -j"$(nproc)" --target install
  echo "libx265 (native) built → $PREFIX"
}

# build_svtav1_native — SVT-AV1 (BSD-3-Clause-Clear + AOM patent grant) AV1 encode
# for the native driver (spec 0023, full profile, both variants — royalty-free, no
# patent caveat). cmake, static, encoder-only. Thread-pool architected → its whole
# point needs real threads, so native only.
build_svtav1_native() {
  git_clone https://gitlab.com/AOMediaCodec/SVT-AV1.git "$SVTAV1_VERSION" /svtav1
  cmake -S /svtav1 -B /svtav1/build -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_APPS=OFF -DBUILD_DEC=OFF \
    || { echo "SVT-AV1 (native) cmake failed"; exit 1; }
  cmake --build /svtav1/build -j"$(nproc)" --target install
  echo "SVT-AV1 (native) built → $PREFIX"
}

# build_libdav1d — AV1 *decode* (BSD, spec 0023 D-0023-C, intermediate + full, both
# variants — royalty-free). meson. Software AV1 decode needs this: FFmpeg's in-tree
# `av1` decoder is a hwaccel-only frontend. Native: real asm + threads. wasm: built
# SINGLE-THREADED with NO atomics — dav1d's meson pulls dependency('threads')
# (→ -pthread → wasi-threads → wasm atomics wazero rejects) AND explicitly
# force-enables atomics+bulk-memory for wasm; neuter both, and dav1d runs at
# n_threads=1 against wasi-libc's pthread stubs while clang lowers its C11 atomics to
# plain single-threaded ops (same class as the openh264 single-thread shim).
build_libdav1d() {
  git_clone https://code.videolan.org/videolan/dav1d.git "$DAV1D_VERSION" /dav1d
  cd /dav1d
  if [ "$TARGET" = native ]; then
    native_meson -Denable_tools=false -Denable_tests=false
  else
    sed -i "s/thread_dependency = dependency('threads')/thread_dependency = []/" meson.build
    sed -i "/startswith('wasm')/,/endif/d" meson.build   # drop the wasm atomics-forcing block
    # meson's has_function is systematically false-negative for wasi-libc functions
    # under our cross setup (clock_gettime, aligned_alloc, posix_memalign all compile
    # fine — verified — but the link-only cross probe misreports them). Drop the
    # clock_gettime hard error and force the aligned-alloc HAVE_* dav1d's mem.h needs.
    sed -i "/error('clock_gettime not found')/d" meson.build
    sed -i "s/cdata.set10('HAVE_ALIGNED_ALLOC', have_aligned_alloc)/cdata.set10('HAVE_ALIGNED_ALLOC', true)/" meson.build
    sed -i "s/cdata.set10('HAVE_POSIX_MEMALIGN', have_posix_memalign)/cdata.set10('HAVE_POSIX_MEMALIGN', true)/" meson.build
    write_meson_cross
    meson setup build --cross-file /tmp/wasi-cross.txt --prefix="$PREFIX" \
      --default-library=static --buildtype=minsize \
      -Denable_tools=false -Denable_tests=false -Denable_asm=false \
      || { echo "dav1d setup failed"; tail -60 build/meson-logs/meson-log.txt 2>/dev/null; exit 1; }
    ninja -C build install
  fi
  echo "dav1d built → $PREFIX"
}

# Scoped to what this invocation will actually reach: lean touches neither the
# tarball fetchers nor the meson builds, so demanding their tools would fail a
# build that never needed them. full is a superset of intermediate.
#
# Accumulated into one list and checked once, so the report names everything that
# is absent. Checking in stages would hand back one missing tool per run, which is
# the shape of failure this exists to stop.
DEPS_TOOLS="git make nproc sed $CC"
if [ "$PROFILE" != lean ]; then
  DEPS_TOOLS="$DEPS_TOOLS curl tar sha256sum meson ninja pkg-config"
fi
if [ "$PROFILE" = full ]; then
  DEPS_TOOLS="$DEPS_TOOLS cmake"
fi
# shellcheck disable=SC2086  # deliberate word-splitting: a list of tool names
require_tools $DEPS_TOOLS

if [ "$TARGET" = native ]; then
  # Native external codec libraries (spec 0028): openh264 for both variants, libx264
  # for gpl. zlib comes from the system (zlib1g-dev). The intermediate profile adds
  # the full software-codec batch native (threads + SIMD): Opus/MP3/Vorbis/WebP/VP8-9
  # + the subtitle/burn-in libs — the same set as the wasm intermediate (0022 parity).
  # The full profile adds the heavy native-only encoders (spec 0023): SVT-AV1 (both
  # variants) + x265/HEVC (gpl only). No .pc pthread strip here: native wants real pthreads.
  build_openh264_native
  [ "$VARIANT" = gpl ] && build_x264_native
  # full ⊃ intermediate — build the software batch for both.
  if [ "$PROFILE" = intermediate ] || [ "$PROFILE" = full ]; then
    build_libopus
    build_libmp3lame
    build_libvorbis
    build_libwebp
    build_libvpx
    build_freetype
    build_harfbuzz
    build_fribidi
    build_libass
    build_libdav1d   # AV1 decode (spec 0023)
  fi
  if [ "$PROFILE" = full ]; then
    build_svtav1_native
    [ "$VARIANT" = gpl ] && build_x265_native
  fi
  echo "native deps built ($VARIANT, $PROFILE) → $PREFIX"
  exit 0
fi

build_zlib       # both variants (PNG)
build_openh264   # both variants (H.264 encode)

case "$VARIANT" in
  gpl)  build_x264 ;;   # GPL-only: best-in-class H.264 encode (libx264)
  lgpl) : ;;            # openh264 (above) is the LGPL variant's H.264 encoder
  *)    echo "deps: unknown VARIANT $VARIANT" >&2; exit 2 ;;
esac

# The external LGPL/BSD encoder quartet (spec 0018) lands in the intermediate
# profile only (0022 §6) — both licence variants, since they are LGPL-compatible.
if [ "$PROFILE" = intermediate ]; then
  build_libopus
  build_libmp3lame
  build_libvorbis
  build_libwebp
  build_libvpx
  # Text/subtitle burn-in (spec 0019): freetype → harfbuzz → fribidi → libass,
  # in dependency order (harfbuzz + libass link freetype; libass links fribidi).
  build_freetype
  build_harfbuzz
  build_fribidi
  build_libass
  build_libdav1d   # AV1 decode (spec 0023) — single-threaded wasm build (the spike)
  # wasi has no pthreads and every lib here is built single-threaded, but some
  # .pc files still advertise it: libvpx lists -lpthread, harfbuzz (meson) lists
  # -pthread. FFmpeg probes deps with --static pkg-config, so either reaches the
  # wasm link — -lpthread has no archive, and -pthread makes clang emit
  # --shared-memory (which wasm-ld rejects without atomics). Strip both.
  sed -i 's/-lpthread//g; s/-pthread//g' "$PREFIX"/lib/pkgconfig/*.pc
fi
