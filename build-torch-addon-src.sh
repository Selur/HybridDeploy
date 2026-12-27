#!/usr/bin/env bash
# Builds the input of the torch add-on for Linux; nothing of it goes into the AppImage.
# Usage: ./build-torch-addon-src.sh [output-dir]  ->  <output-dir>/torch-addon/python/lib/python3.14/site-packages
# The folder is the overlay the add-on unpacks to ~/.hybrid/addons/python: the Linux wheels of the binary groups (torch with its
# CUDA libraries, torchvision, TensorRT, timm, cupy, OpenCV, SciPy, the shared small packages), each with its dist-info, and
# vsrvrt's deform_attn extension, built here (no Linux build upstream). Packages the bundle ships (numpy, typing_extensions) are
# left out: the bundle's site-packages comes first in PYTHONPATH.
# Needs the Python of the bundle (3.14 with pip and numpy): TORCH_ADDON_PYTHON, default the AppDir of deploy-tools.sh.
# Run on the oldest build host (Ubuntu 24.04): deform_attn links against its glibc, one set serves both AppImages.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR/vsplugins-build}/torch-addon"
CACHE_DIR="${TORCH_ADDON_CACHE:-$SCRIPT_DIR/torch-addon-cache}"   # downloaded wheels (10 GB), kept between runs
PY="${TORCH_ADDON_PYTHON:-$SCRIPT_DIR/hybrid/AppDir/usr/vapoursynth/python/bin/python3}"
WHEEL_LIST="$SCRIPT_DIR/torch-addon-wheels.txt"                    # file name, SHA-256, index ('pypi', 'pytorch' or the project folder on pypi.nvidia.com)
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

VSRVRT_COMMIT="6a3b106f61ad395a7cec5a8048c1802d5956e24a"   # Selur/vs-rvrt v1.1.7, the version of the shared vsrvrt archive
CUDA_ARCH_LIST="7.5;8.6;8.9;12.0"

# nvcc, the CUDA headers and ninja for the deform_attn build (no CUDA toolkit on the host, no sudo)
TOOLKIT_WHEELS="
nvidia_cuda_nvcc-13.5.79.post1-py3-none-manylinux2010_x86_64.manylinux_2_12_x86_64.whl f798d20ae5a3684b4dd08b4d38e72c284023d21c2c99fee5917d02268e81fd6d pypi
nvidia_cuda_crt-13.5.79-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 3f0bb34086652b99925eba59087b095fd10d5f9569c25bcb73e666ba4ebebb94 pypi
nvidia_nvvm-13.5.79-py3-none-manylinux2010_x86_64.manylinux_2_12_x86_64.whl 6344a46b0d656b8a895ccce0e6e8d0d367b323dccaa6d8c3b0018d6d06c7caa9 pypi
nvidia_cuda_cccl-13.3.5.0.6-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl d5230098fa2df5021e1a00c0c4eee41797671a91119d31e892463e5ccf3ee326 pypi
nvidia_cuda_runtime-13.5.76-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 9b23c3a1cfd00e47ab730c5f74c5ae75521feb803bf4e65b7870e8b6bbff5f13 pypi
ninja-1.13.2-py3-none-manylinux2014_x86_64.manylinux_2_17_x86_64.whl 65a24341b5ac09fcadcc37082660be40a94174e51a937fabf6e2cae26225fa2c pypi
"

for tool in g++ git curl objdump; do
  command -v "$tool" >/dev/null || { echo "❌ $tool is missing"; exit 1; }
done
[ -x "$PY" ] || { echo "❌ no Python at $PY (set TORCH_ADDON_PYTHON to the bundle's python3)"; exit 1; }
[ -f "$WHEEL_LIST" ] || { echo "❌ $WHEEL_LIST is missing"; exit 1; }
# the bundle's Python finds its own standard library; a foreign PYTHONHOME would break it
py() { env -u PYTHONHOME -u PYTHONPATH "$PY" "$@"; }
[ "$(py -c 'import sys; print("%d.%d" % sys.version_info[:2])')" = "3.14" ] || { echo "❌ $PY is not Python 3.14"; exit 1; }

wheel_url() {
  local file="$1" index="$2" project version
  case "$index" in
    pytorch) echo "https://download.pytorch.org/whl/cu130/${file//+/%2B}"; return ;;
    pypi) ;;
    *) echo "https://pypi.nvidia.com/$index/$file"; return ;;
  esac
  if [ "${file%.whl}" != "$file" ]; then
    project="${file%%-*}"
    version="$(echo "$file" | cut -d- -f2)"
  else   # source package: <project>-<version>.tar.gz
    project="${file%-*}"
    version="${file##*-}"
    version="${version%.tar.gz}"
  fi
  curl -sf "https://pypi.org/pypi/${project//_/-}/$version/json" | py -c '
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

mkdir -p "$CACHE_DIR"
SP="$OUT_DIR/python/lib/python3.14/site-packages"
rm -rf "$OUT_DIR"
mkdir -p "$SP"

echo "[1/4] Wheels"
wheels=()
sdists=()
while read -r file sha index; do
  case "$file" in ''|'#'*) continue ;; esac
  fetch_wheel "$file" "$sha" "$index"
  case "$file" in
    *.whl) wheels+=("$CACHE_DIR/$file") ;;
    *) sdists+=("$CACHE_DIR/$file") ;;
  esac
done < "$WHEEL_LIST"
echo "  ${#wheels[@]} wheels, ${#sdists[@]} source packages"

echo "[2/4] Install into the overlay"
py -m pip install --quiet --no-deps --no-index --no-compile --disable-pip-version-check --target "$SP" "${wheels[@]}"
# packages without a wheel (pure Python) build with the setuptools that just went into the overlay
if [ "${#sdists[@]}" -gt 0 ]; then
  env -u PYTHONHOME PYTHONPATH="$SP" "$PY" -m pip install --quiet --no-deps --no-index --no-compile --no-build-isolation \
    --disable-pip-version-check --target "$SP" "${sdists[@]}"
fi
# start scripts are of no use in the overlay; libnvinfer_builder_resource_win_* only build engines for Windows (1.8 GB)
rm -rf "$SP/bin"
find "$SP/tensorrt_libs" -name 'libnvinfer_builder_resource_win_*' -delete
# every RECORD lists only what is still there: the add-on builder assigns files by RECORD
py - "$SP" <<'PYEOF'
import csv, os, sys
sp = sys.argv[1]
for entry in os.listdir(sp):
    record = os.path.join(sp, entry, "RECORD")
    if not entry.endswith(".dist-info") or not os.path.isfile(record):
        continue
    with open(record, newline="", encoding="utf-8") as f:
        rows = [row for row in csv.reader(f) if row]
    kept = [row for row in rows if os.path.exists(os.path.join(sp, row[0]))]
    if len(kept) != len(rows):
        with open(record, "w", newline="", encoding="utf-8") as f:
            csv.writer(f, lineterminator="\n").writerows(kept)
PYEOF

echo "[3/4] deform_attn of vsrvrt"
T="$WORK_DIR/toolkit"
mkdir -p "$T"
while read -r file sha index; do
  [ -n "$file" ] || continue
  fetch_wheel "$file" "$sha" "$index"
  py -m zipfile -e "$CACHE_DIR/$file" "$T"
done <<< "$TOOLKIT_WHEELS"
CU="$T/nvidia/cu13"
chmod +x "$CU"/bin/* "$CU"/nvvm/bin/* "$T"/ninja-*.data/scripts/ninja
ln -s lib "$CU/lib64"
ln -s libcudart.so.13 "$CU/lib/libcudart.so"
# torch's headers want the CUDA library headers (cusparse.h, ...), which lie with torch's own CUDA wheels; only those the compiler's
# folder lacks: the complete CUDA 13.0 header set in front of the 13.5 compiler is refused as incompatible
X="$WORK_DIR/cuda-extra-include"
mkdir -p "$X"
for header in "$SP"/nvidia/cu13/include/*; do
  [ -e "$CU/include/$(basename "$header")" ] || ln -s "$header" "$X/"
done
git init -q "$WORK_DIR/vs-rvrt"
git -C "$WORK_DIR/vs-rvrt" remote add origin https://github.com/Selur/vs-rvrt
git -C "$WORK_DIR/vs-rvrt" fetch -q --depth 1 origin "$VSRVRT_COMMIT"
git -C "$WORK_DIR/vs-rvrt" -c advice.detachedHead=false checkout -q FETCH_HEAD
cat > "$WORK_DIR/build_deform_attn.py" <<'PYEOF'
import sys
from pathlib import Path
from torch.utils.cpp_extension import load
op = Path(sys.argv[1]) / "vsrvrt" / "rvrt_src" / "models" / "op"
flags = ["-DGLOG_EXPORT=", "-DGLOG_NO_EXPORT=", "-DGLOG_DEPRECATED="]   # as build_wheels.py of the fork
load("deform_attn", sources=[str(op / name) for name in ("deform_attn_ext.cpp", "deform_attn_cuda_pt110.cpp", "deform_attn_cuda_kernel.cu")],
     extra_cflags=flags, extra_cuda_cflags=flags, build_directory=sys.argv[2], is_python_module=False, verbose=True)
PYEOF
mkdir -p "$WORK_DIR/build-deform-attn"
PY_INCLUDE="$(py -c 'import sysconfig; print(sysconfig.get_paths()["include"])')"
env -u PYTHONHOME PYTHONPATH="$SP" PATH="$(echo "$T"/ninja-*.data/scripts):$CU/bin:$PATH" CUDA_HOME="$CU" CPATH="$PY_INCLUDE:$X" TORCH_CUDA_ARCH_LIST="$CUDA_ARCH_LIST" \
  "$PY" "$WORK_DIR/build_deform_attn.py" "$WORK_DIR/vs-rvrt" "$WORK_DIR/build-deform-attn" > "$WORK_DIR/deform-attn.log" 2>&1 \
  || { grep -E 'error|Error' "$WORK_DIR/deform-attn.log" | head -30; exit 1; }
B="$SP/vsrvrt/_binary/manylinux_x86_64/cp314"
mkdir -p "$B"
touch "$SP/vsrvrt/_binary/manylinux_x86_64/__init__.py" "$B/__init__.py"
strip "$WORK_DIR/build-deform-attn/deform_attn.so"
cp "$WORK_DIR/build-deform-attn/deform_attn.so" "$B/deform_attn.cpython-314-x86_64-linux-gnu.so"

echo "[4/4] Check"
worst="$(find "$SP" -type f \( -name '*.so' -o -name '*.so.*' \) -exec objdump -T {} + 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -V | tail -1)"
echo "  highest glibc requirement: $worst"
if ! printf '%s\nGLIBC_2.38\n' "$worst" | sort -C -V; then
  echo "❌ needs more than GLIBC_2.38 (the 24.04 AppImage)"; exit 1
fi
env -u PYTHONHOME PYTHONPATH="$SP" "$PY" -c '
import torch, torchvision, tensorrt, torch_tensorrt, cupy, cv2, scipy, timm
from vsrvrt._binary.manylinux_x86_64.cp314 import deform_attn
print("  torch %s, torchvision %s, TensorRT %s, cupy %s, OpenCV %s, SciPy %s, timm %s" % (torch.__version__, torchvision.__version__, tensorrt.__version__, cupy.__version__, cv2.__version__, scipy.__version__, timm.__version__))' 2>/dev/null \
  || { echo "❌ a package of the overlay does not import"; exit 1; }
{
  echo "torch add-on input for Linux, built $(date +%F) on $(. /etc/os-release && echo "$PRETTY_NAME")"
  echo "vs-rvrt $VSRVRT_COMMIT, CUDA architectures $CUDA_ARCH_LIST"
  awk 'NF && $1 !~ /^#/ { print $1 "  " $2 }' "$WHEEL_LIST"
  echo "$TOOLKIT_WHEELS" | awk 'NF { print $1 "  " $2 }'
} > "$OUT_DIR/torch-addon-sources.txt"
du -sh "$SP" | sed "s|$OUT_DIR/||"
echo "-> $OUT_DIR/python (add-on input, not deployed)"
