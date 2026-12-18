#!/usr/bin/env bash
# Builds the VapourSynth plugins with no pip wheel, for the Linux AppImage bundle (Hybrid/docs/32-linux-appimage-vapoursynth.md).
# Usage: ./build-vapoursynth-plugins.sh [output-dir]  ->  <output-dir>/*.so
# BUILD_RIFE=1 also builds librife.so for the general add-on (off by default, not part of the AppImage)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR/vsplugins-build}"
WORK_DIR="$(mktemp -d)"
JOBS="$(nproc)"

# Keep in step with VS_VERSION in deploy-tools.sh (R82, like the Windows trees; macOS see docs/16-macos-build.md).
VS_TAG="R82"

trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$OUT_DIR"

# vs-placebo needs meson >= 1.4 (Ubuntu 24.04 ships 1.3.2): meson is pure Python and runs from its release tarball
MESON_VERSION="1.12.1"
if ! printf '1.4.0\n%s\n' "$(meson --version)" | sort -C -V; then
  curl -sL "https://github.com/mesonbuild/meson/releases/download/$MESON_VERSION/meson-$MESON_VERSION.tar.gz" | tar xz -C "$WORK_DIR"
  mkdir -p "$WORK_DIR/bin"
  printf '#!/bin/sh\nexec python3 "%s/meson-%s/meson.py" "$@"\n' "$WORK_DIR" "$MESON_VERSION" > "$WORK_DIR/bin/meson"
  chmod +x "$WORK_DIR/bin/meson"
  export PATH="$WORK_DIR/bin:$PATH"
fi
echo "Working directory: $WORK_DIR"
echo "Output directory:  $OUT_DIR"

# --- Step 1: pull the pip core wheel as a build SDK (headers + .pc) ---------
echo "Fetching vapoursynth core wheel (build SDK)..."
SDK_DIR="$WORK_DIR/sdk"
mkdir -p "$SDK_DIR"

# Same release as the bundled core (VS_VERSION in deploy-tools.sh), not the newest.
VS_WHEEL_URL=$(curl -s "https://pypi.org/pypi/vapoursynth/json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
v = sys.argv[1]
for u in d["releases"][v]:
    # R82 ships a cp312-abi3 and a free-threaded cp315t wheel; the SDK comes from the abi3 one
    if "manylinux" in u["filename"] and "x86_64" in u["filename"] and "aarch64" not in u["filename"] and "abi3" in u["filename"]:
        print(u["url"])
        break
' "${VS_TAG#R}")
curl -sL "$VS_WHEEL_URL" -o "$WORK_DIR/vapoursynth-core.whl"
python3 -c "
import zipfile
zipfile.ZipFile('$WORK_DIR/vapoursynth-core.whl').extractall('$SDK_DIR')
"

PC_FILE="$SDK_DIR/vapoursynth/pkgconfig/vapoursynth.pc"
# meson needs a libdir var to compute its (unused) install_dir; the pip wheel's .pc lacks one.
if ! grep -q '^libdir=' "$PC_FILE"; then
  sed -i '1a libdir=${prefix}/lib' "$PC_FILE"
fi
export PKG_CONFIG_PATH="$SDK_DIR/vapoursynth/pkgconfig"

# --- Helpers -----------------------------------------------------------------

# build_meson <name> <git-url> <so-filename-in-build-dir> [extra CXXFLAGS] [branch-or-tag] [subdir-with-meson.build] [installed-filename] [extra meson args]
build_meson() {
  local name="$1" url="$2" so_name="$3" extra_cxxflags="${4:-}" branch="${5:-}" subdir="${6:-.}" dest_name="${7:-$3}" meson_args="${8:-}"
  echo "=== Building $name (meson) ==="
  local src="$WORK_DIR/$name"
  git clone --depth 1 ${branch:+--branch "$branch"} "$url" "$src"
  (
    cd "$src/$subdir"
    CXXFLAGS="$extra_cxxflags" meson setup build $meson_args
    ninja -C build -j"$JOBS"
  )
  cp "$src/$subdir/build/$so_name" "$OUT_DIR/$dest_name"
  echo "-> $OUT_DIR/$dest_name"
}

# --- Step 3: build the meson-based plugins ------------------------------

build_meson AddGrain \
  https://github.com/HomeOfVapourSynthEvolution/VapourSynth-AddGrain.git \
  libaddgrain.so

# TCanny: the SIMD files bind 117 'auto& v{ VecX().load(...) }' to a temporary that dies with the statement; GCC then reads
# garbage (black frames with every opt but 1, MSVC keeps the value). 'auto' copies the vector and matches the Windows DLL.
echo "=== Building TCanny (meson) ==="
TC_SRC="$WORK_DIR/TCanny"
git clone --depth 1 https://github.com/HomeOfVapourSynthEvolution/VapourSynth-TCanny.git "$TC_SRC"
(
  cd "$TC_SRC"
  sed -i -E 's/auto& ([A-Za-z_0-9]+)\{ (Vec[0-9a-z]+)\(\)\.load/auto \1{ \2().load/' TCanny/TCanny_SSE2.cpp TCanny/TCanny_AVX2.cpp TCanny/TCanny_AVX512.cpp
  ! grep -Eq 'auto& [A-Za-z_0-9]+\{ Vec' TCanny/TCanny_SSE2.cpp TCanny/TCanny_AVX2.cpp TCanny/TCanny_AVX512.cpp || { echo "TCanny patch did not apply"; exit 1; }
  meson setup build
  ninja -C build -j"$JOBS"
)
cp "$TC_SRC/build/libtcanny.so" "$OUT_DIR/"
echo "-> $OUT_DIR/libtcanny.so"

# tcannyx: TCanny r14 rewrite (namespace tcannyx, same arguments and output), tools value of the tcanny family;
# CPU only, Hybrid never hands it GPU frames
build_meson TCannyX \
  https://github.com/AmusementClub/vapoursynth-tcannyx.git \
  libtcannyx.so \
  "" r2 . libtcannyx.so "-Dvulkan=false -Dcuda=false -Dtests=false -Dvapoursynth_headers=$SDK_DIR/vapoursynth/include"

# --- Step 3a: plugins without a wheel, filters that had no Linux build before (docs 32, 6) ----------------
# FrFun7, DeJitter (vcm), ReduceFlicker and DeblockPP7 come as API 4 wheels from deploy-tools.sh, so no API 3 plugin is built here any more.

# Bore (API 4, GPL-3): GSL is linked statically so the bundle needs no libgsl; the distro libgsl.a is not PIC,
# so GSL is built from the tarball with --with-pic.
GSL_VERSION="2.8"
echo "=== Building GSL $GSL_VERSION (static, PIC, for Bore) ==="
GSL_SRC="$WORK_DIR/gsl-$GSL_VERSION"
# Download to a file, try several mirrors and check the SHA-256 before unpacking: ftpmirror.gnu.org redirects to a mirror that is
# sometimes down, and a truncated stream piped into tar ended the whole deploy.
GSL_SHA256="6a99eeed15632c6354895b1dd542ed5a855c0f15d9ad1326c6fe2b2c9e423190"
GSL_TARBALL="$WORK_DIR/gsl-$GSL_VERSION.tar.gz"
gsl_ok=0
for base in https://ftp.fau.de/gnu/gsl https://mirror.dogado.de/gnu/gsl https://mirrors.kernel.org/gnu/gsl https://ftpmirror.gnu.org/gnu/gsl https://ftp.gnu.org/gnu/gsl; do
  if curl -sfL --retry 2 --retry-delay 3 --connect-timeout 15 -m 120 -o "$GSL_TARBALL" "$base/gsl-$GSL_VERSION.tar.gz" \
     && echo "$GSL_SHA256  $GSL_TARBALL" | sha256sum -c --status -; then
    gsl_ok=1
    break
  fi
  echo "  ⚠️ gsl-$GSL_VERSION.tar.gz from $base failed or does not match the SHA-256, trying the next mirror"
done
[ "$gsl_ok" = 1 ] || { echo "  ❌ could not download gsl-$GSL_VERSION.tar.gz"; exit 1; }
tar -xzf "$GSL_TARBALL" -C "$WORK_DIR"
GSL_PREFIX="$WORK_DIR/gsl-prefix"
(
  cd "$GSL_SRC"
  ./configure --prefix="$GSL_PREFIX" --disable-shared --enable-static --with-pic -q
  make -j"$JOBS" -s
  make install -s
)
PKG_CONFIG_PATH="$GSL_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH" build_meson Bore \
  https://github.com/OpusGang/bore.git \
  libbore.so \
  "" "" . libbore.so "-Dstatic_gsl=true"

# --- Step 3b: neo-fft (cmake; replaces FFT3DFilter and DFTTest) -------------
# Built from the tag, not taken from the release zip: the release .so is built on glibc 2.43 and needs GLIBC_2.43,
# a source build links against the build host's glibc (2.32 on Ubuntu 24.04). Dependencies (dualsynth2, highway,
# pocketfft) are pinned by commit in the tag's cmake/Dependencies.cmake and fetched at configure time.
NEO_FFT_TAG="0.9.0"
echo "=== Building neo-fft $NEO_FFT_TAG (cmake) ==="
NF_SRC="$WORK_DIR/neo-fft"
git clone --depth 1 --branch "$NEO_FFT_TAG" https://github.com/HomeOfAviSynthPlusEvolution/neo-fft.git "$NF_SRC"
(
  cd "$NF_SRC"
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DNEO_FFT_BUILD_AVISYNTH=OFF
  cmake --build build --target neo_fft -j"$JOBS"
)
cp "$NF_SRC/build/neo-fft.so" "$OUT_DIR/"
echo "-> $OUT_DIR/neo-fft.so"

# --- Step 3c: neo-smo (cmake; second implementation of rg, ttempsmooth, cnr, ccd beside zsmooth, docs 60) ---
# Not the linux-x64 release zip: 0.9.3 is built against glibc 2.43 (sqrtf@GLIBC_2.43), too new for the 24.04 AppImage
NEO_SMO_TAG="0.9.3"
echo "=== Building neo-smo $NEO_SMO_TAG (cmake) ==="
NS_SRC="$WORK_DIR/neo-smo"
git clone --depth 1 --branch "$NEO_SMO_TAG" https://github.com/HomeOfAviSynthPlusEvolution/neo-smo.git "$NS_SRC"
(
  cd "$NS_SRC"
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DNEO_SMO_BUILD_AVISYNTH=OFF -DBUILD_TESTING=OFF
  cmake --build build --target neo_smo -j"$JOBS"
)
cp "$NS_SRC/build/neo-smo.so" "$OUT_DIR/"
echo "-> $OUT_DIR/neo-smo.so"

# --- Step 3d: Anime4KCPP (cmake; resizer Anime4KCPP, VapourSynth filter only, CPU and OpenCL, no CUDA) ---
# OpenCL loader and libgomp go to site-packages/vapoursynth_anime4kcpp.libs/, the place auditwheel uses for the wheels
A4K_TAG="v3.2.0"
# stb master moved stb_image_resize2.h to deprecated/ (db69a229ae); the last commit before that keeps it at the top level
A4K_STB_COMMIT="2b2e64bc4778df6a06fbea3a5dbe61f7a76ecf19"
echo "=== Building Anime4KCPP $A4K_TAG (cmake, stb ${A4K_STB_COMMIT:0:7}) ==="
A4K_SRC="$WORK_DIR/Anime4KCPP"
git clone --depth 1 --branch "$A4K_TAG" https://github.com/TianZerL/Anime4KCPP.git "$A4K_SRC"
git init -q "$WORK_DIR/stb"
(
  cd "$WORK_DIR/stb"
  git fetch -q --depth 1 https://github.com/nothings/stb.git "$A4K_STB_COMMIT"
  git checkout -q FETCH_HEAD
)
(
  cd "$A4K_SRC"
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DAC_BUILD_CLI=OFF -DAC_BUILD_FILTER_VAPOURSYNTH=ON -DAC_CORE_WITH_OPENCL=ON \
    -DAC_PATH_STB="$WORK_DIR/stb" \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$ORIGIN/../../vapoursynth_anime4kcpp.libs'
  cmake --build build --target ac_filter_vs -j"$JOBS"
)
cp "$A4K_SRC/build/bin/libac_filter_vs.so" "$OUT_DIR/libanime4kcpp.so"
mkdir -p "$OUT_DIR/vapoursynth_anime4kcpp.libs"
for lib in libOpenCL.so.1 libgomp.so.1; do
  cp -L "$(ldconfig -p | awk -v l="$lib" '$1 == l && /x86-64/ {print $NF; exit}')" "$OUT_DIR/vapoursynth_anime4kcpp.libs/$lib"
done
echo "-> $OUT_DIR/libanime4kcpp.so (+ vapoursynth_anime4kcpp.libs/)"

# --- Step 3e: AvsInpaint (cmake; InpaintDelogo, VapourSynth interface only, docs 69) ---
# The release ships Windows DLLs only; the tag vendors its API 4 headers. OUTPUT_NAME is lowercased outside MSVC: libavsinpaint.so
AVSINPAINT_TAG="v1.4"
echo "=== Building AvsInpaint $AVSINPAINT_TAG (cmake) ==="
AI_SRC="$WORK_DIR/AvsInpaint"
git clone --depth 1 --branch "$AVSINPAINT_TAG" https://github.com/pinterf/AvsInpaint.git "$AI_SRC"
(
  cd "$AI_SRC"
  cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DENABLE_AVISYNTH=OFF
  cmake --build build -j"$JOBS"
)
cp "$AI_SRC/build/avsinpaint/libavsinpaint.so" "$OUT_DIR/"
echo "-> $OUT_DIR/libavsinpaint.so"

# --- Step 3f: Faveworm (autotools; audio scope of Hybrid's Vapoursynth preview, docs 72) ---
# No Linux release; the tag vendors VapourSynth4.h. configure always adds -g3, so the copy is stripped
FAVEWORM_TAG="r2"
echo "=== Building Faveworm $FAVEWORM_TAG (autotools) ==="
FW_SRC="$WORK_DIR/faveworm"
git clone --depth 1 --branch "$FAVEWORM_TAG" https://gitlab.com/EleonoreMizo/faveworm.git "$FW_SRC"
(
  cd "$FW_SRC/build/unix"
  ./autogen.sh
  ./configure
  make -j"$JOBS" libfaveworm.la
)
strip --strip-unneeded -o "$OUT_DIR/libfaveworm.so" "$FW_SRC/build/unix/.libs/libfaveworm.so"
cp "$FW_SRC/COPYING" "$OUT_DIR/faveworm-LICENSE.txt"
echo "-> $OUT_DIR/libfaveworm.so"

# --- Step 4: RemoveDirt (cmake, vendors its own API4 headers) --------------

echo "=== Building RemoveDirt (cmake) ==="
RD_SRC="$WORK_DIR/RemoveDirt"
git clone --depth 1 https://github.com/pinterf/RemoveDirt.git "$RD_SRC"
(
  cd "$RD_SRC"
  # RestoreMotionBlocks shares one block buffer across frames: fmParallel gives other frames per run (pinterf/RemoveDirt#5)
  sed -i 's/restoreMotionBlocksFree, fmParallel, deps/restoreMotionBlocksFree, fmParallelRequests, deps/' RemoveDirt/RemoveDirt.cpp
  grep -aq 'restoreMotionBlocksFree, fmParallelRequests, deps' RemoveDirt/RemoveDirt.cpp || { echo "RemoveDirt patch did not apply"; exit 1; }
  cmake .
  make -j"$JOBS"
)
cp "$RD_SRC/RemoveDirt/libremovedirt.so" "$OUT_DIR/"
echo "-> $OUT_DIR/libremovedirt.so"

# --- Step 4a: vs-placebo (meson; replaces libvs_placebo.so and libplacebo of the pip wheel) ---
# libplacebo's blue noise LUT draws from its own random_r() state seeded like an unseeded rand() instead of the process-wide rand()
# (haasn/libplacebo#382): same output as the wheel with one thread, the same in every run with many (Hybrid docs 32).
# The Deband shader index fix (Lypheo/vs-placebo#70) and the math.h include are part of 2.0.5, vs-placebo itself builds unpatched.
# Keep VSPLACEBO_VERSION in step with the vs-placebo pin in deploy-tools.sh; the build links against the libs bundled in that wheel.
# The libplacebo ref is the revision in subprojects/libplacebo.wrap of that tag; VSPLACEBO_LIBPLACEBO_API is the API number of its SONAME,
# the same as in the file name of the wheel's libplacebo (libplacebo-<hash>.so.<API>).
VSPLACEBO_VERSION="2.0.5"
VSPLACEBO_LIBPLACEBO_REF="v7.387.0"
VSPLACEBO_LIBPLACEBO_API="387"
echo "=== Building vs-placebo $VSPLACEBO_VERSION (meson, libplacebo $VSPLACEBO_LIBPLACEBO_REF) ==="
VSP_SRC="$WORK_DIR/vs-placebo"
VSP_WHEEL="$WORK_DIR/vs-placebo-wheel"
VSP_DEPS="$WORK_DIR/vs-placebo-deps"
mkdir -p "$VSP_WHEEL" "$VSP_DEPS/lib" "$VSP_DEPS/pkgconfig" "$VSP_DEPS/include/libdovi"
VSP_WHEEL_URL=$(curl -s "https://pypi.org/pypi/vs-placebo/$VSPLACEBO_VERSION/json" | python3 -c '
import json, sys
print(next(u["url"] for u in json.load(sys.stdin)["urls"] if u["filename"].endswith("manylinux_2_28_x86_64.whl")))
')
curl -sfL "$VSP_WHEEL_URL" -o "$WORK_DIR/vs-placebo.whl"
python3 -c "import zipfile; zipfile.ZipFile('$WORK_DIR/vs-placebo.whl').extractall('$VSP_WHEEL')"
VSP_LIBS="$VSP_WHEEL/vs_placebo.libs"
VSP_LIBPLACEBO=$(basename "$VSP_LIBS"/libplacebo-*.so.*)
# Link names for the wheel's renamed libs: the linker records their SONAMEs, so the plugin needs exactly these files at run time
ln -s "$VSP_LIBS"/libshaderc_shared-*.so.* "$VSP_DEPS/lib/libshaderc_shared.so"
ln -s "$VSP_LIBS"/libglslang-????????.so.* "$VSP_DEPS/lib/libglslang.so"
ln -s "$VSP_LIBS"/libglslang-default-resource-limits-*.so.* "$VSP_DEPS/lib/libglslang-default-resource-limits.so"
ln -s "$VSP_LIBS"/libSPIRV-????????.so.* "$VSP_DEPS/lib/libSPIRV.so"
ln -s "$VSP_LIBS"/libvulkan-*.so.* "$VSP_DEPS/lib/libvulkan.so"
ln -s "$VSP_LIBS"/libdovi-*.so.* "$VSP_DEPS/lib/libdovi.so"
for pc in "shaderc 2026.1 shaderc_shared" "vulkan 1.4.341 vulkan" "dovi 3.3.2 dovi"; do
  read -r pc_name pc_version pc_lib <<< "$pc"
  printf 'Name: %s\nDescription: %s of the vs-placebo wheel\nVersion: %s\nLibs: -L%s -l%s\nCflags: -I%s\n' \
    "$pc_name" "$pc_name" "$pc_version" "$VSP_DEPS/lib" "$pc_lib" "$VSP_DEPS/include" > "$VSP_DEPS/pkgconfig/$pc_name.pc"
done
# Ubuntu's libdovi-dev ships an empty rpu_parser.h, so the header comes from cbindgen on the tag of the wheel's libdovi
git clone --depth 1 --branch libdovi-3.3.2 https://github.com/quietvoid/dovi_tool.git "$WORK_DIR/dovi_tool"
# cbindgen calls cargo metadata; cargo comes from rustup (build-tools.sh), which is not on PATH by default
# libdovi uses #[unsafe(no_mangle)] (Rust 2024), cbindgen < 0.28 can't parse it (Ubuntu 24.04 ships 0.26): newer one into ~/.cargo/bin
cbindgen_ver=$(PATH="$HOME/.cargo/bin:$PATH" cbindgen --version | cut -d' ' -f2)
printf '0.28.0\n%s\n' "$cbindgen_ver" | sort -C -V || PATH="$HOME/.cargo/bin:$PATH" cargo install --quiet --locked cbindgen
(cd "$WORK_DIR/dovi_tool/dolby_vision" && PATH="$HOME/.cargo/bin:$PATH" cbindgen --quiet --config cbindgen.toml --output "$VSP_DEPS/include/libdovi/rpu_parser.h")
grep -q 'dovi_parse_unspec62_nalu' "$VSP_DEPS/include/libdovi/rpu_parser.h" || { echo "rpu_parser.h from cbindgen is incomplete"; exit 1; }
git clone --depth 1 --branch "$VSPLACEBO_VERSION" https://github.com/Lypheo/vs-placebo.git "$VSP_SRC"
git init -q "$VSP_SRC/subprojects/libplacebo"
(
  cd "$VSP_SRC/subprojects/libplacebo"
  git fetch -q --depth 1 https://github.com/haasn/libplacebo.git "$VSPLACEBO_LIBPLACEBO_REF"
  git checkout -q FETCH_HEAD
  git submodule update -q --init --depth 1
  git apply "$SCRIPT_DIR/patches/libplacebo-blue-noise-random-r.patch"
)
(
  cd "$VSP_SRC"
  # libplacebo finds glslang by find_library() and links it with a bare -l, so the link step needs LIBRARY_PATH too
  export LIBRARY_PATH="$VSP_DEPS/lib"
  # r73-compat takes the VapourSynth headers from the SDK's pkg-config file; the wheel's libplacebo has OpenGL, no lcms, no unwind
  PKG_CONFIG_PATH="$VSP_DEPS/pkgconfig:$PKG_CONFIG_PATH" \
    meson setup build --buildtype=release -Dr73-compat=true --force-fallback-for=libplacebo \
    -Dlibplacebo:demos=false -Dlibplacebo:vulkan=enabled -Dlibplacebo:glslang=enabled -Dlibplacebo:shaderc=enabled \
    -Dlibplacebo:opengl=enabled -Dlibplacebo:libdovi=enabled -Dlibplacebo:lcms=disabled -Dlibplacebo:unwind=disabled \
    -Dlibplacebo:xxhash=disabled
  ninja -C build -j"$JOBS"
)
grep -q ' U random_r' <(nm -D "$VSP_SRC/build/subprojects/libplacebo/src/libplacebo.so.$VSPLACEBO_LIBPLACEBO_API") || { echo "libplacebo patch did not apply"; exit 1; }
mkdir -p "$OUT_DIR/vs_placebo.libs"
cp "$VSP_SRC/build/libvs_placebo.so" "$OUT_DIR/"
cp "$VSP_SRC/build/subprojects/libplacebo/src/libplacebo.so.$VSPLACEBO_LIBPLACEBO_API" "$OUT_DIR/vs_placebo.libs/$VSP_LIBPLACEBO"
# Same layout as the wheel: DT_RPATH (passed on to the wheel's glslang, which has none) and libplacebo under its renamed SONAME
patchelf --replace-needed libplacebo.so.$VSPLACEBO_LIBPLACEBO_API "$VSP_LIBPLACEBO" --force-rpath --set-rpath '$ORIGIN/../../vs_placebo.libs' "$OUT_DIR/libvs_placebo.so"
patchelf --set-soname "$VSP_LIBPLACEBO" --remove-rpath "$OUT_DIR/vs_placebo.libs/$VSP_LIBPLACEBO"
echo "-> $OUT_DIR/libvs_placebo.so (+ vs_placebo.libs/$VSP_LIBPLACEBO)"

# --- Step 5: RIFE (meson, ncnn+glslang as cmake subprojects) ---------------

if [ "${BUILD_RIFE:-0}" = "1" ]; then
  echo "=== Building RIFE (meson + ncnn subproject) ==="
  RIFE_SRC="$WORK_DIR/rife"
  git clone --depth 1 --recurse-submodules \
    https://github.com/styler00dollar/VapourSynth-RIFE-ncnn-Vulkan.git "$RIFE_SRC"
  (
    cd "$RIFE_SRC"
    meson setup build
    ninja -C build -j"$JOBS"
  )
  # not in the AppImage: librife.so is the input of the general add-on's archive rife_<version>_linux.7z (Hybrid docs 95,
  # build_general_addon.py --linux-src); the 24.04 build serves both AppImages, the models are a shared archive
  rm -rf "$OUT_DIR/general-addon/RIFE"
  mkdir -p "$OUT_DIR/general-addon/RIFE"
  cp "$RIFE_SRC/build/librife.so" "$OUT_DIR/general-addon/RIFE/"
  echo "-> $OUT_DIR/general-addon/RIFE/librife.so (add-on input, not deployed)"
else
  echo "=== Skipping RIFE (add-on input only, set BUILD_RIFE=1 to build it) ==="
fi

# --- Done --------------------------------------------------------------------

echo
echo "All plugins built:"
ls -la "$OUT_DIR"
echo
echo "Verifying entry points..."
for so in "$OUT_DIR"/*.so; do
  entry=$(nm -D --extern-only "$so" 2>/dev/null | grep -o 'VapourSynthPluginInit2\?' | head -1)
  printf '  %-24s %s\n' "$(basename "$so")" "${entry:-MISSING ENTRY POINT}"
done
