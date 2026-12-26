#!/usr/bin/env bash
# Builds the input of the vs-mlrt add-on for Linux; nothing of it goes into the AppImage.
# Usage: ./build-mlrt-addon-src.sh [output-dir]  ->  <output-dir>/mlrt-addon/vs-mlrt/
# The plugins come from the vs-mlrt wheels, the CUDA, cuDNN and TensorRT libraries from NVIDIA's wheels, trtexec is built here
# (no Linux build upstream). Layout as on Windows: plugins flat, their libraries in vsort/, vsov/, vsncnn/, vsmlrt-cuda/,
# because vsmlrt.py derives the trtexec and model paths from the folder of the first loaded plugin.
# Run on the oldest build host (Ubuntu 24.04): trtexec links against its glibc, one set serves both AppImages.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR/vsplugins-build}/mlrt-addon"
CACHE_DIR="${MLRT_ADDON_CACHE:-$SCRIPT_DIR/mlrt-addon-cache}"   # downloaded wheels (5 GB), kept between runs
WORK_DIR="$(mktemp -d)"
JOBS="$(nproc)"
trap 'rm -rf "$WORK_DIR"' EXIT

TENSORRT_OSS_COMMIT="7fe18f085276e1e1dd1f872c5b6568143b31b57d"   # NVIDIA/TensorRT v11.5, matches tensorrt-cu13-libs 11.5
VSMLRT_COMMIT="06cee6f29b55f032aedd597901c58f6784984a8d"         # AmusementClub/vs-mlrt: vstrt/trtexec/CMakeLists.txt, logfile.cpp
JSON_VERSION="3.11.3"
JSON_SHA256="9bea4c8066ef4a1c206b2be5a36302f8926f7fdc6087af5d20b417d0cf103ea6"

# file name, SHA-256, index ('pypi' or the project folder on pypi.nvidia.com)
PLUGIN_WHEELS="
vapoursynth_mlrt_ort-17.1.2-py3-none-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl c8cd4641301520ee4ab229144101765b7170fe1d4146790b0c7850e5d36a319e pypi
vapoursynth_mlrt_ort_cuda-17.1.2-py3-none-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl cd406431ae732ce6ce8f2bc2daca8e9880702c45134d49bb6e63751dd320b888 pypi
vapoursynth_mlrt_ov-17.1.1-py3-none-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl 360661ad0684ba4f76eab72cd9677a04bad80d49f07a12575f5aaf6ed8180d34 pypi
vapoursynth_mlrt_ncnn-17.1.2-py3-none-manylinux_2_35_x86_64.whl a87d642169c9ff60e80bff54c178991943e3ec4403dca111558dc38702969e44 pypi
vapoursynth_mlrt_trt-17.1.1-py3-none-manylinux_2_24_x86_64.manylinux_2_28_x86_64.whl 1bb1ee4abff25e0501a9ae7c1cc0b38c19dd1908f5fb236edf0351e679887138 pypi
"
LIBRARY_WHEELS="
nvidia_cublas-13.11.0.59-py3-none-manylinux1_x86_64.manylinux_2_5_x86_64.whl f174229685d908a1c98313d1ac6c9acb7e5072d6c8c3830c237deb8ea3789ad8 pypi
nvidia_cuda_runtime-13.5.76-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 9b23c3a1cfd00e47ab730c5f74c5ae75521feb803bf4e65b7870e8b6bbff5f13 pypi
nvidia_cudnn_cu13-9.29.0.40-py3-none-manylinux_2_27_x86_64.whl 281e8733cf5fa4b43c062d39b4286a053567ac21f786de87a7c1794bd5e92c82 pypi
nvidia_curand-10.4.5.76-py3-none-manylinux_2_27_x86_64.whl 7a1dc0a6779b2a2f16822b420f36b2c6b1e67efb9f498af913cd21a8acfda16b pypi
nvidia_cufft-12.5.0.65-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl f56d38bf5c3bd3cb31328384f4070700fd145cce6e62efc3e39f587855cae4bc pypi
nvidia_cuda_nvrtc-13.5.79-py3-none-manylinux2010_x86_64.manylinux_2_12_x86_64.whl 6aa9dc4ff34175ec50027965859672e10adeab03aecf8b1cf67ca37b2764b313 pypi
tensorrt_cu13_libs-11.5.0.63-py3-none-manylinux_2_28_x86_64.whl 56f4b6764cf86ed22202234b7a89d22a6b817493ab76f0c9d1a8d55d8497efdc tensorrt-cu13-libs
"
# nvcc and the CUDA headers for the trtexec build (no CUDA toolkit on the host, no sudo)
TOOLKIT_WHEELS="
nvidia_cuda_nvcc-13.5.79.post1-py3-none-manylinux2010_x86_64.manylinux_2_12_x86_64.whl f798d20ae5a3684b4dd08b4d38e72c284023d21c2c99fee5917d02268e81fd6d pypi
nvidia_cuda_crt-13.5.79-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 3f0bb34086652b99925eba59087b095fd10d5f9569c25bcb73e666ba4ebebb94 pypi
nvidia_nvvm-13.5.79-py3-none-manylinux2010_x86_64.manylinux_2_12_x86_64.whl 6344a46b0d656b8a895ccce0e6e8d0d367b323dccaa6d8c3b0018d6d06c7caa9 pypi
nvidia_cuda_cccl-13.3.5.0.6-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl d5230098fa2df5021e1a00c0c4eee41797671a91119d31e892463e5ccf3ee326 pypi
nvidia_cuda_profiler_api-13.5.76-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 8abe25578d28c3f3465e519b08e637126c1de4a34361d2fdfc5f2814f638e199 pypi
"

for tool in patchelf cmake g++ git curl python3; do
  command -v "$tool" >/dev/null || { echo "❌ $tool is missing"; exit 1; }
done

wheel_url() {
  local file="$1" index="$2" project version
  if [ "$index" != "pypi" ]; then
    echo "https://pypi.nvidia.com/$index/$file"
    return
  fi
  project="${file%%-*}"
  version="$(echo "$file" | cut -d- -f2)"
  curl -sf "https://pypi.org/pypi/${project//_/-}/$version/json" | python3 -c '
import json, sys
name = sys.argv[1]
print(next(u["url"] for u in json.load(sys.stdin)["urls"] if u["filename"] == name))' "$file"
}

fetch_wheel() {
  local file="$1" sha="$2" index="$3" target="$CACHE_DIR/$1"
  if [ ! -f "$target" ] || ! echo "$sha  $target" | sha256sum -c --quiet - 2>/dev/null; then
    echo "  ⬇️  $file"
    curl -sfL -o "$target.part" "$(wheel_url "$file" "$index")"
    echo "$sha  $target.part" | sha256sum -c --quiet - || { echo "❌ checksum of $file"; exit 1; }
    mv "$target.part" "$target"
  fi
}

# unpack_wheels <list> <folder>: every wheel of the list into its own folder below <folder>
unpack_wheels() {
  local file sha index
  while read -r file sha index; do
    [ -n "$file" ] || continue
    fetch_wheel "$file" "$sha" "$index"
    mkdir -p "$2/${file%%-*}"
    python3 -m zipfile -e "$CACHE_DIR/$file" "$2/${file%%-*}"
  done <<< "$1"
}

set_rpath() {
  local rpath="$1" file
  shift
  for file in "$@"; do
    patchelf --remove-rpath "$file"
    patchelf --set-rpath "$rpath" "$file"
  done
}

mkdir -p "$CACHE_DIR"
A="$OUT_DIR/vs-mlrt"
rm -rf "$OUT_DIR"
mkdir -p "$A/vsort" "$A/vsov" "$A/vsncnn" "$A/vsmlrt-cuda"

echo "[1/4] Plugins from the vs-mlrt wheels"
W="$WORK_DIR/wheels"
unpack_wheels "$PLUGIN_WHEELS" "$W"
P="vapoursynth/plugins"
cp "$W/vapoursynth_mlrt_ort/$P/ort/libvsort.so" "$A/"
cp "$W/vapoursynth_mlrt_ort/$P/ort/libonnxruntime.so.1" "$W/vapoursynth_mlrt_ort/$P/ort/libonnxruntime_providers_shared.so" \
   "$W/vapoursynth_mlrt_ort_cuda/$P/ort/libonnxruntime_providers_cuda.so" "$A/vsort/"
cp "$W/vapoursynth_mlrt_ov/$P/ov/libvsov.so" "$A/"
cp "$W"/vapoursynth_mlrt_ov/$P/ov/libopenvino* "$W/vapoursynth_mlrt_ov/$P/ov/cache.json" \
   "$W"/vapoursynth_mlrt_ov/vapoursynth_mlrt_ov.libs/libtbb* "$A/vsov/"
cp "$W/vapoursynth_mlrt_ncnn/$P/libvsncnn.so" "$A/"
cp "$W"/vapoursynth_mlrt_ncnn/vapoursynth_mlrt_ncnn.libs/libgomp* "$A/vsncnn/"
cp "$W/vapoursynth_mlrt_trt/$P/trt/libvstrt.so" "$A/"
# the wheels point into site-packages (nvidia/, tensorrt_libs, *.libs); here everything lies below the plugins
set_rpath '$ORIGIN/vsort' "$A/libvsort.so"
set_rpath '$ORIGIN/vsov' "$A/libvsov.so"
set_rpath '$ORIGIN/vsncnn' "$A/libvsncnn.so"
set_rpath '$ORIGIN/vsmlrt-cuda' "$A/libvstrt.so"
set_rpath '$ORIGIN:$ORIGIN/../vsmlrt-cuda' "$A"/vsort/*.so*
set_rpath '$ORIGIN' "$A"/vsov/*.so*

echo "[2/4] CUDA, cuDNN and TensorRT libraries"
L="$WORK_DIR/libs"
unpack_wheels "$LIBRARY_WHEELS" "$L"
# libnvinfer_builder_resource_win_* only build engines for Windows (1.9 GB)
find "$L" -type f \( -name '*.so' -o -name '*.so.*' \) ! -name 'libnvinfer_builder_resource_win_*' -exec cp {} "$A/vsmlrt-cuda/" \;

echo "[3/4] trtexec"
T="$WORK_DIR/toolkit"
mkdir -p "$T"
while read -r file sha index; do
  [ -n "$file" ] || continue
  fetch_wheel "$file" "$sha" "$index"
  python3 -m zipfile -e "$CACHE_DIR/$file" "$T"
done <<< "$TOOLKIT_WHEELS"
python3 -m zipfile -e "$CACHE_DIR/nvidia_cuda_runtime-13.5.76-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl" "$T"
CU="$T/nvidia/cu13"
chmod +x "$CU"/bin/* "$CU"/nvvm/bin/*
ln -s lib "$CU/lib64"
ln -s libcudart.so.13 "$CU/lib/libcudart.so"
fetch_commit() {   # fetch_commit <repo> <commit> <folder>
  git init -q "$3"
  git -C "$3" remote add origin "https://github.com/$1"
  git -C "$3" fetch -q --depth 1 origin "$2"
  git -C "$3" -c advice.detachedHead=false checkout -q FETCH_HEAD
}
fetch_commit NVIDIA/TensorRT "$TENSORRT_OSS_COMMIT" "$WORK_DIR/tensorrt-oss"
fetch_commit AmusementClub/vs-mlrt "$VSMLRT_COMMIT" "$WORK_DIR/vs-mlrt"
S="$WORK_DIR/tensorrt-oss/samples/trtexec"
cp "$WORK_DIR/vs-mlrt/vstrt/trtexec/CMakeLists.txt" "$WORK_DIR/vs-mlrt/vstrt/trtexec/logfile.cpp" "$S/"
mkdir -p "$WORK_DIR/tensorrt-oss/include/nlohmann"
curl -sfL -o "$WORK_DIR/tensorrt-oss/include/nlohmann/json.hpp" \
  "https://raw.githubusercontent.com/nlohmann/json/refs/tags/v$JSON_VERSION/single_include/nlohmann/json.hpp"
echo "$JSON_SHA256  $WORK_DIR/tensorrt-oss/include/nlohmann/json.hpp" | sha256sum -c --quiet -
PATH="$CU/bin:$PATH" CUDA_PATH="$CU" cmake -S "$S" -B "$WORK_DIR/build-trtexec" -D CMAKE_BUILD_TYPE=Release -D CMAKE_CXX_STANDARD=20 \
  -D CMAKE_CUDA_COMPILER="$CU/bin/nvcc" -D CMAKE_CUDA_ARCHITECTURES="75;86-real;89-real;120-real" > "$WORK_DIR/trtexec-cmake.log" 2>&1 \
  || { tail -30 "$WORK_DIR/trtexec-cmake.log"; exit 1; }
PATH="$CU/bin:$PATH" cmake --build "$WORK_DIR/build-trtexec" -j "$JOBS" > "$WORK_DIR/trtexec-build.log" 2>&1 \
  || { grep -E 'error|undefined' "$WORK_DIR/trtexec-build.log" | head -30; exit 1; }
strip "$WORK_DIR/build-trtexec/trtexec"
cp "$WORK_DIR/build-trtexec/trtexec" "$A/vsmlrt-cuda/"
# trtexec loads libnvinfer.so.11 and the parser with dlopen: they lie next to it
set_rpath '$ORIGIN' "$A/vsmlrt-cuda/trtexec"

echo "[4/4] Check"
worst="$(find "$A" -type f \( -name '*.so' -o -name '*.so.*' -o -name trtexec \) -exec objdump -T {} + 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -V | tail -1)"
echo "  highest glibc requirement: $worst"
if ! printf '%s\nGLIBC_2.38\n' "$worst" | sort -C -V; then
  echo "❌ needs more than GLIBC_2.38 (the 24.04 AppImage)"; exit 1
fi
{
  echo "vs-mlrt add-on input for Linux, built $(date +%F) on $(. /etc/os-release && echo "$PRETTY_NAME")"
  echo "TensorRT OSS $TENSORRT_OSS_COMMIT, vs-mlrt $VSMLRT_COMMIT, nlohmann/json $JSON_VERSION"
  echo "$PLUGIN_WHEELS$LIBRARY_WHEELS$TOOLKIT_WHEELS" | awk 'NF { print $1 "  " $2 }'
} > "$OUT_DIR/mlrt-addon-sources.txt"
du -sh "$A"/*.so "$A"/vs*/ | sed "s|$A/||"
echo "-> $A (add-on input, not deployed)"
