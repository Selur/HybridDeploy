#!/usr/bin/env bash
# Builds the input of the torch add-on for Linux; nothing of it goes into the AppImage.
# Usage: ./build-torch-addon-src.sh [output-dir]  ->  <output-dir>/torch-addon/python/lib/python3.14/site-packages
# The tree is what Hybrid unpacks into ~/.hybrid/addons/python (Hybrid docs 144): torch for CUDA 13 with the CUDA libraries it
# pins, the packages of the Windows catalog in their Linux wheels, and two extensions built here against that torch
# (spatial-correlation-sampler, deform_attn of vsrvrt). What the AppImage ships (numpy, ...) and Selur's pure-Python packages
# (shared with the Windows archives) are not part of it.
# Every file is pinned by name and SHA-256 in torch-addon-lock.txt (written by torch-addon-lock.py from torch-addon-packages.txt).
# Needs the Python of the AppImage: TORCH_ADDON_PYTHON, else the AppDir deploy-tools.sh --keep-appdir leaves behind.
# Run on the oldest build host (Ubuntu 24.04): the two extensions link against its glibc and libstdc++.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR/vsplugins-build}/torch-addon"
CACHE_DIR="${TORCH_ADDON_CACHE:-$SCRIPT_DIR/torch-addon-cache}"   # downloaded files (9 GB), kept between runs
LOCK="$SCRIPT_DIR/torch-addon-lock.txt"
PY="${TORCH_ADDON_PYTHON:-$SCRIPT_DIR/hybrid/AppDir/usr/vapoursynth/python/bin/python3}"
WORK_DIR="$(mktemp -d -p "${TMPDIR:-/var/tmp}")"   # not /tmp: a tmpfs on 26.04, the wheels unpack to several GB
trap 'rm -rf "$WORK_DIR"' EXIT

VSRVRT_COMMIT="6a3b106f61ad395a7cec5a8048c1802d5956e24a"   # Selur/vs-rvrt 1.1.7
VSRVRT_VERSION="1.1.7"
CUDA_ARCHS="75 86 89 120"                                   # Turing, Ampere, Ada, Blackwell

for tool in g++ gcc git curl objdump sha256sum; do
  command -v "$tool" >/dev/null || { echo "❌ $tool is missing"; exit 1; }
done
[ -x "$PY" ] || { echo "❌ no Python of the AppImage at $PY (set TORCH_ADDON_PYTHON)"; exit 1; }
[ -f "$LOCK" ] || { echo "❌ $LOCK is missing (run ./torch-addon-lock.py)"; exit 1; }

# the bundled Python on its own: no user site, no packages of the host
PY_HOME="$(cd "$(dirname "$PY")/.." && pwd)"
BUNDLE_SP="$PY_HOME/lib/python3.14/site-packages"
[ -d "$BUNDLE_SP" ] || { echo "❌ $PY is not a Python 3.14 with site-packages"; exit 1; }
py() { env -u PYTHONUSERBASE PYTHONHOME="$PY_HOME" PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$BUNDLE_SP${EXTRA_PATH:+:$EXTRA_PATH}" "$PY" "$@"; }

# lock_section <name>: the 'file sha256 url' lines of one section
lock_section() {
  awk -v want="[$1]" '/^\[/ { on = ($0 == want); next } on && NF == 3' "$LOCK"
}

fetch() {
  local file="$1" sha="$2" url="$3" target="$CACHE_DIR/$1"
  if [ ! -f "$target" ] || ! echo "$sha  $target" | sha256sum -c --quiet - 2>/dev/null; then
    echo "  ⬇️  $file"
    curl -sfL --retry 3 -o "$target.part" "$url"
    echo "$sha  $target.part" | sha256sum -c --quiet - || { echo "❌ checksum of $file"; exit 1; }
    mv "$target.part" "$target"
  fi
}

fetch_section() {
  local file sha url
  while read -r file sha url; do
    fetch "$file" "$sha" "$url"
  done < <(lock_section "$1")
}

# install <wheel>...: into the add-on tree, without dependencies and without the index
install() {
  py -m pip install --no-deps --no-index --no-compile --disable-pip-version-check -q --no-warn-script-location --target "$SP" "$@"
}

mkdir -p "$CACHE_DIR"
ROOT="$OUT_DIR/python"
SP="$ROOT/lib/python3.14/site-packages"
rm -rf "$OUT_DIR"
mkdir -p "$SP"

echo "[1/6] Download ($(grep -c '^[^#[]' "$LOCK") files)"
for section in install sdist toolkit build; do
  fetch_section "$section"
done

echo "[2/6] Wheels of the lock file"
TOOLS="$WORK_DIR/tools"   # setuptools, wheel, ninja and the CUDA compiler for the builds below, not part of the add-on
mkdir -p "$TOOLS"
while read -r file _; do
  py -m zipfile -e "$CACHE_DIR/$file" "$TOOLS"
done < <(lock_section toolkit)
chmod +x "$TOOLS"/ninja/data/bin/* 2>/dev/null || true
mapfile -t wheels < <(lock_section install | awk -v dir="$CACHE_DIR" '{ print dir "/" $1 }')
install "${wheels[@]}"

echo "[3/6] Source archives without a binary part"
BUILT="$WORK_DIR/built"
mkdir -p "$BUILT"
while read -r file _; do
  EXTRA_PATH="$TOOLS" py -m pip wheel --no-deps --no-build-isolation --no-index --disable-pip-version-check -q -w "$BUILT" "$CACHE_DIR/$file" \
    > "$WORK_DIR/sdist.log" 2>&1 || { tail -20 "$WORK_DIR/sdist.log"; echo "❌ $file"; exit 1; }
done < <(lock_section sdist)
if ls "$BUILT" | grep -qv -- '-none-any\.whl$'; then
  echo "❌ a source archive built a binary wheel: $(ls "$BUILT" | grep -v -- '-none-any\.whl$')"; exit 1
fi
install "$BUILT"/*.whl

echo "[4/6] CUDA compiler"
CU="$TOOLS/nvidia/cu13"
cp -rn "$SP/nvidia/cu13/include/." "$CU/include/"
mkdir -p "$CU/lib"
ln -s "$SP"/nvidia/cu13/lib/*.so* "$CU/lib/"
ln -s lib "$CU/lib64"
ln -s libcudart.so.13 "$CU/lib/libcudart.so"
chmod +x "$CU"/bin/* "$CU"/nvvm/bin/*
# glibc 2.42 declares rsqrt/rsqrtf with noexcept, the CUDA 13.0 header without: nvcc stops with 'exception specification is incompatible'
if grep -qs 'rsqrt' /usr/include/x86_64-linux-gnu/bits/mathcalls.h; then
  sed -i -E 's/^(extern __DEVICE_FUNCTIONS_DECL__ __device_builtin__ (double|float) +rsqrtf?\((double|float) x\));/\1 noexcept (true);/' \
    "$CU/include/crt/math_functions.h"
fi
# the bundled Python names clang as its compiler; torch's extension builder takes CC/CXX
build_env() {
  env PATH="$TOOLS/ninja/data/bin:$CU/bin:$PATH" CUDA_HOME="$CU" CUDA_PATH="$CU" CC=gcc CXX=g++ LDSHARED="gcc -shared" LDCXXSHARED="g++ -shared" \
      PYTHONUSERBASE="$ROOT" EXTRA_PATH="$SP:$TOOLS" "$@"
}
export -f py
export PY PY_HOME BUNDLE_SP

echo "[5/6] spatial-correlation-sampler and vsrvrt against this torch"
S="$WORK_DIR/scs"
mkdir -p "$S"
read -r file _ < <(lock_section build)
tar -xf "$CACHE_DIR/$file" -C "$S" --strip-components 1
# the headers of torch 2.14 need C++20
grep -q -- "-std=c++17" "$S/setup.py" || { echo "❌ setup.py of spatial-correlation-sampler changed"; exit 1; }
sed -i 's/-std=c++17/-std=c++20/' "$S/setup.py"
(cd "$S" && GPU_ARCH="$CUDA_ARCHS" build_env bash -c 'py -m pip wheel --no-deps --no-build-isolation --no-index --disable-pip-version-check -q -w dist .') \
  > "$WORK_DIR/scs.log" 2>&1 || { grep -E 'error|Error' "$WORK_DIR/scs.log" | head -20; echo "❌ spatial-correlation-sampler"; exit 1; }
install "$S"/dist/*.whl

V="$WORK_DIR/vs-rvrt"
git init -q "$V"
git -C "$V" remote add origin https://github.com/Selur/vs-rvrt
git -C "$V" fetch -q --depth 1 origin "$VSRVRT_COMMIT"
git -C "$V" -c advice.detachedHead=false checkout -q FETCH_HEAD
(cd "$V" && TORCH_CUDA_ARCH_LIST="$(echo "$CUDA_ARCHS" | sed -E 's/([0-9]+)([0-9])/\1.\2/g; s/ /;/g')" build_env bash -c 'py build_wheels.py') \
  > "$WORK_DIR/vsrvrt.log" 2>&1 || { grep -E 'ERROR|error' "$WORK_DIR/vsrvrt.log" | head -20; echo "❌ vsrvrt"; exit 1; }
install "$V/dist/vsrvrt-$VSRVRT_VERSION"-*.whl

# entry-point scripts carry the path of this build's Python
rm -rf "$SP/bin"

echo "[6/6] Check"
worst_glibc="$(find "$SP" -type f \( -name '*.so' -o -name '*.so.*' \) -exec objdump -T {} + 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -V | tail -1)"
echo "  highest glibc requirement: $worst_glibc"
if ! printf '%s\nGLIBC_2.38\n' "$worst_glibc" | sort -C -V; then
  echo "❌ needs more than GLIBC_2.38 (the 24.04 AppImage)"; exit 1
fi
# the two extensions take libstdc++ from the host; 24.04 has GLIBCXX_3.4.33
own="$(find "$SP" -name 'spatial_correlation_sampler_backend*.so' -o -name 'deform_attn*.so')"
worst_cxx="$(objdump -T $own 2>/dev/null | grep -o 'GLIBCXX_[0-9.]*' | sort -V | tail -1)"
echo "  highest libstdc++ requirement of the built extensions: $worst_cxx"
if ! printf '%s\nGLIBCXX_3.4.33\n' "$worst_cxx" | sort -C -V; then
  echo "❌ the built extensions need more than GLIBCXX_3.4.33 (Ubuntu 24.04): build on 24.04"; exit 1
fi
# imports with the tree as the add-on lies at run time: behind the bundle and as user site
env -u PYTHONNOUSERSITE PYTHONHOME="$PY_HOME" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$BUNDLE_SP:$SP" PYTHONUSERBASE="$ROOT" "$PY" - <<'EOF'
import importlib
for name in ("torch", "torchvision", "cv2", "scipy", "cupy", "triton", "tensorrt", "torch_tensorrt", "matplotlib", "pandas", "numba", "spacy",
             "skimage", "timm", "kornia", "spatial_correlation_sampler", "vsrvrt._binary.manylinux_x86_64.cp314.deform_attn"):
    importlib.import_module(name)
import torch, numpy
assert "site-packages/numpy" in numpy.__file__ and "/vapoursynth/python/" in numpy.__file__, numpy.__file__
print(f"  imports fine; torch {torch.__version__}, CUDA {'available' if torch.cuda.is_available() else 'not available on this host'}")
EOF
# requirements nothing in the bundle or the tree fulfils (information: the Windows catalog is the reference)
EXTRA_PATH="$SP" py -m pip check --disable-pip-version-check 2>/dev/null | grep -v '^No broken' | sed 's/^/  pip check: /' || true
{
  echo "torch add-on input for Linux, built $(date +%F) on $(. /etc/os-release && echo "$PRETTY_NAME") with $("$PY" -V 2>&1)"
  echo "vsrvrt $VSRVRT_VERSION from Selur/vs-rvrt $VSRVRT_COMMIT, spatial-correlation-sampler with -std=c++20, CUDA architectures $CUDA_ARCHS"
  awk 'NF == 3 && !/^#/ { print $1 "  " $2 }' "$LOCK"
} > "$OUT_DIR/torch-addon-sources.txt"
du -sh "$SP" | sed "s|$OUT_DIR/||"
echo "-> $ROOT (add-on input, not deployed)"
