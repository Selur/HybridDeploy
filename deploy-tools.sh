#!/usr/bin/env bash
# build-appimage.sh

set -euo pipefail


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$SCRIPT_DIR/tools"

if [ ! -d "$TOOLS_DIR" ]; then
  echo "❌ tools directory not found: $TOOLS_DIR"
  exit 1
fi

all_binaries=$(find "$TOOLS_DIR" -maxdepth 1 -type f ! -name "*-sources.txt" -exec basename {} \; | tr '\n' ' ')
if [ -z "$all_binaries" ]; then
  echo "❌ No tool binaries found in $TOOLS_DIR"
  exit 1
fi

# CLI args
COMPRESS=0
KEEP_APPDIR=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --compress) COMPRESS=1; shift ;;
    --keep-appdir) KEEP_APPDIR=1; shift ;;
    -h|--help) echo "Usage: $0 [--compress] [--keep-appdir]"; exit 0 ;;
    *) echo "Unknown arg: $1"; exit 2 ;;
  esac
done

version=$(date +"%Y.%m.%d.1")
# A 24.04 build runs on older glibc, the 26.04 build needs glibc 2.43 (docs 32): the name tells them apart.
name_suffix=""
if [ "$(. /etc/os-release && echo "${VERSION_ID:-}")" = "24.04" ]; then
  name_suffix="_oldGlibc"
fi
OUT_APPIMAGE="$SCRIPT_DIR/Hybrid-$version-x86_64$name_suffix.AppImage"
echo "🧱 Building Hybrid version: $version -> $OUT_APPIMAGE"

# --- Verify binaries ---
echo "🔍 Checking binaries..."
missing_bins=""
for bin in $all_binaries; do
  if [ ! -f "$TOOLS_DIR/$bin" ]; then
    echo "❌ Missing: $bin"
    missing_bins="$missing_bins $bin"
  else
    echo "✅ Found: $bin"
  fi
done

if [ -n "$missing_bins" ]; then
  echo "⚠️ Missing binaries: $missing_bins"
  echo "❌ Aborting build due to missing binaries."
  exit 1
fi

# --- Check dependencies (installed by setup-root.sh, the only step with sudo) ---
source "$SCRIPT_DIR/apt-packages.sh"
require_packages "${DEPLOY_PACKAGES[@]}"

# --- Prepare AppDir ---
DEPLOY_DIR="$SCRIPT_DIR/hybrid"
APPDIR="$DEPLOY_DIR/AppDir"

rm -rf "$DEPLOY_DIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" "$APPDIR/usr/lib32" \
         "$APPDIR/usr/share/applications" "$APPDIR/usr/share/icons/hicolor/512x512/apps"

echo "📦 Copying tool binaries into AppDir..."
for bin in $all_binaries; do
  cp "$TOOLS_DIR/$bin" "$APPDIR/usr/bin/"
  chmod +x "$APPDIR/usr/bin/$bin"
done

# --- VapourSynth: bundled interpreter + wheelhouse + hand-built plugins --- see Hybrid/docs/32-linux-appimage-vapoursynth.md
echo "🐍 Bundling VapourSynth (interpreter + pip wheelhouse + native plugins)..."

VS_DIR="$APPDIR/usr/vapoursynth"
VS_PYTHON="$VS_DIR/python"
mkdir -p "$VS_DIR"

VS_PBS_TAG="20260901"
VS_PBS_ASSET="cpython-3.14.7+${VS_PBS_TAG}-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz"
if [ ! -x "$VS_PYTHON/bin/python3" ]; then
  echo "  ⬇️ Fetching python-build-standalone ($VS_PBS_TAG)..."
  curl -sL "https://github.com/astral-sh/python-build-standalone/releases/download/${VS_PBS_TAG}/${VS_PBS_ASSET}" \
    -o "$DEPLOY_DIR/python.tar.gz"
  mkdir -p "$VS_PYTHON"
  tar xzf "$DEPLOY_DIR/python.tar.gz" -C "$VS_DIR"
  rm -f "$DEPLOY_DIR/python.tar.gz"
fi

VS_PY_BIN="$VS_PYTHON/bin/python3"
"$VS_PY_BIN" -m ensurepip --upgrade >/dev/null 2>&1 || true

# Core pin for every pip call (same as VS_TAG); R80+ loads no API 3 plugins; bestsource 23, Hybrid writes neither hwdevice nor gpu here (docs 32, 7 and 56, 2 D).
# vs-placebo stays at VSPLACEBO_VERSION of build-vapoursynth-plugins.sh, whose patched build replaces its plugin and libplacebo.
VS_VERSION="83"
echo "vapoursynth==$VS_VERSION" > "$DEPLOY_DIR/vs-constraints.txt"
export PIP_CONSTRAINT="$DEPLOY_DIR/vs-constraints.txt"

# open-svpflow (Interframe/SVP and the SVP methods, docs 47) comes from pip, 0.1.6 (manylinux_2_34) is bit-identical to
# nightly-20261216-badc0de43f58; the plugins land in site-packages/vapoursynth/plugins/open-svpflow/ (Autoload finds them).
# dedot pinned to 4.0 (8-16 bit); 3.0 only takes 8 bit (docs 32, 1).
# mvutensilsvk (tools mv "mvgpu", Vulkan GPU frames) needs VapourSynth R82 (docs 80).
# Packages confirmed to have a working manylinux wheel (docs 32, 1); dghdrtosdr excluded, win_amd64-only, see docs 32, 1.
VS_PIP_PACKAGES="
vapoursynth
vapoursynth-mvutensils vapoursynth-mvutensilsvk==1 vapoursynth-adaptivegrain vapoursynth-akarin
vapoursynth-awarp vapoursynth-bestsource==23
vapoursynth-bm3d vapoursynth-bm3dvk2 vapoursynth-bwdif vapoursynth-cas vapoursynth-cdef
vapoursynth-cranexpr vapoursynth-d2vsource vapoursynth-dctfilter vapoursynth-dfttest2-cpu
vapoursynth-deblock vapoursynth-decross vapoursynth-descale
vapoursynth-dedot==4.0
vapoursynth-descratch vapoursynth-dotkill vapoursynth-edgefixer
vapoursynth-edgemasks vapoursynth-eedi3 vapoursynth-eedi3vk2
vapoursynth-fillborders vapoursynth-ffms2 vapoursynth-fmtconv
vapoursynth-hysteresis vapoursynth-iscombed vapoursynth-knlmeanscl
vapoursynth-lsmas vapoursynth-readmpls
vapoursynth-mvtools vapoursynth-nnedi3vk vapoursynth-knlmeansvk vapoursynth-feel==2.1.1
vapoursynth-nlm-ispc vapoursynth-resize2 vapoursynth-sangnom
vapoursynth-scenechange vapoursynth-scxvid vapoursynth-sneedif vapoursynth-subtext
vapoursynth-timecube vapoursynth-vivtc vapoursynth-tivtc
vapoursynth-bifrost vapoursynth-vszip==25.0.0 vapoursynth-vszipcu
vapoursynth-vszipcl vapoursynth-zit vapoursynth-znedi3
vapoursynth-zsmooth>=0.20.2 vapoursynth-oxidctf vapoursynth-composite
vapoursynth-interlace vs-placebo==2.0.5 vsnoise vsavd vapoursynth-atools
onnx onnxconverter_common
open-svpflow==0.1.6
"
echo "  📦 Installing pip wheelhouse..."
# pip's etag cache makes it send If-None-Match to GitHub's signed release-asset URL; the 304 that comes back has no body
# and no cache entry behind it, so pip stores an empty wheel and fails the hash check. A second try without cache works.
pip_wheelhouse_install() {
  "$VS_PY_BIN" -m pip install "$1" \
    --extra-index-url https://jaded-encoding-thaumaturgy.github.io/vs-wheels/simple/ \
    --disable-pip-version-check -q "${@:2}"
}
for pkg in $VS_PIP_PACKAGES; do
  pip_wheelhouse_install "$pkg" && continue
  echo "  ⚠️ $pkg failed to install, retrying without pip's cache"
  pip_wheelhouse_install "$pkg" --no-cache-dir || { echo "  ❌ $pkg failed to install"; exit 1; }
done
# Local wheels in tools/wheels/ replace the pip versions (--no-deps), e.g. a CI build that is not on PyPI yet
for whl in "$TOOLS_DIR"/wheels/*.whl; do
  [ -f "$whl" ] || continue
  echo "  📦 Installing local wheel $(basename "$whl")..."
  "$VS_PY_BIN" -m pip install --no-deps --disable-pip-version-check -q "$whl"
done

echo "  📦 Installing GitHub-release wheels (vinverse, grwrld)..."
"$VS_PY_BIN" -m pip install --disable-pip-version-check -q \
  "https://github.com/Asd-g/vinverse/releases/download/0.9.6/vapoursynth_vinverse-0.9.6-py3-none-manylinux_2_24_x86_64.manylinux_2_28_x86_64.whl" \
  "https://github.com/Asd-g/AviSynthPlus-grayworld/releases/download/1.0.4/vapoursynth_grwrld-1.0.4-py3-none-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl"

# Own plugins with GitHub release wheels (API 4, x86_64 only here): always the latest release.
# Tag, wheel URL and SHA-256 come from the release API; the wheel is picked by platform (manylinux x86_64), not by name,
# because a release can keep the version of its metadata in the file name (MiniDeenNeo v1.1 ships *-1.0-*.whl).
# GitHub (API and the signed release-asset redirect) now and then fails for a moment; a single failed request must not end a deploy that has run for minutes.
CURL_RETRY=(--retry 3 --retry-delay 5 --retry-all-errors)
# The release API allows 60 requests per hour and IP without a token (about three deploys); a GITHUB_TOKEN raises it to 5000.
# A token without any scopes is enough (public repos); it goes to api.github.com only, never to the asset downloads.
# Without GITHUB_TOKEN in the environment the token comes from ~/.config/hybriddeploy/github_token, if present.
if [ -z "${GITHUB_TOKEN:-}" ] && [ -s "$HOME/.config/hybriddeploy/github_token" ]; then
  GITHUB_TOKEN="$(tr -d '[:space:]' < "$HOME/.config/hybriddeploy/github_token")"
fi
GITHUB_AUTH=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  GITHUB_AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi
# install_latest_release_wheel <label> <owner/repo>
install_latest_release_wheel() {
  local label="$1" repo="$2" info tag url sha wheel
  echo "  📦 Installing $label (latest release of $repo)..."
  info=$(curl -sfL "${CURL_RETRY[@]}" "${GITHUB_AUTH[@]}" "https://api.github.com/repos/$repo/releases/latest" | "$VS_PY_BIN" -c '
import json, sys
d = json.load(sys.stdin)
for a in d["assets"]:
    n = a["name"]
    if n.endswith(".whl") and "manylinux" in n and "x86_64" in n:
        print(d["tag_name"], a["browser_download_url"], a.get("digest", "").removeprefix("sha256:"), n)
        break
else:
    sys.exit("no manylinux x86_64 wheel in the latest release")
') || { echo "  ❌ could not resolve the latest $label release (GitHub API rate limit? set GITHUB_TOKEN)"; exit 1; }
  read -r tag url sha wheel <<< "$info"
  echo "     $tag ($wheel)"
  curl -sfL "${CURL_RETRY[@]}" -o "$DEPLOY_DIR/$wheel" "$url" || { echo "  ❌ download of $wheel failed"; exit 1; }
  if [ -n "$sha" ]; then
    echo "$sha  $DEPLOY_DIR/$wheel" | sha256sum -c - || exit 1
  fi
  "$VS_PY_BIN" -m pip install --disable-pip-version-check -q --no-deps "$DEPLOY_DIR/$wheel"
}
# neo-minideen (MiniDeenNeo, docs 49), hqdn3d (Selur/vapoursynth-hqdn3d, 8-16 bit integer and GRAY since 1.1),
# eedi2 (Selur/VapourSynth-EEDI2, API 4 port of the EEDI2 plugin, same namespace),
# neo-vague-denoiser (Selur/neo_Vague_Denoiser, API 4, namespace neo_vd, docs 52)
install_latest_release_wheel neo-minideen Selur/MiniDeenNeo
install_latest_release_wheel hqdn3d Selur/vapoursynth-hqdn3d
install_latest_release_wheel eedi2 Selur/VapourSynth-EEDI2
install_latest_release_wheel neo-vague-denoiser Selur/neo_Vague_Denoiser
# vcm (DeJitter, Selur/vcm v1.0.1: API 4 port that fixes jmax = 0) and ReduceFlicker (Selur/ReduceFlicker v1.0.2: API 4 port, runs 12 bit);
# both wheels put libvcm.so / libReduceFlicker.so into vapoursynth/plugins, same namespaces (vcm, rdfl) as the API 3 builds they replace
install_latest_release_wheel vcm Selur/vcm
install_latest_release_wheel ReduceFlicker Selur/ReduceFlicker
# RemapFrames (Selur/Vapoursynth-RemapFrames, API 4, namespace remap): core.remap.Rfs for ApplyOnlyTo ranges and scene-change apply
install_latest_release_wheel remapframes Selur/Vapoursynth-RemapFrames
# DeblockPP7 (Selur/VapourSynth-DeblockPP7 v5: API 4 port, namespace pp7, libdeblockpp7.so)
install_latest_release_wheel DeblockPP7 Selur/VapourSynth-DeblockPP7
# FrFun7 (Selur/vapoursynth-frfun7 v1: API 4 port, 8 bit only, libfrfun7.so in vapoursynth/plugins, same namespace as the API 3 build it replaces)
install_latest_release_wheel FrFun7 Selur/vapoursynth-frfun7
# API 4 forks of plugins Hybrid uses (Hybrid docs 61), all with manylinux wheels that put the plugin into vapoursynth/plugins:
# SmoothUV (RainbowSmooth; fixes the right chroma edge, odd interlaced chroma height and threshold 0/1), VFRToCFR, FixTelecinedFades (namespace ftf),
# LGhost, assrender (libass, FreeType, FriBidi, HarfBuzz and fontconfig bundled by auditwheel)
install_latest_release_wheel smoothuv Selur/vapoursynth-smoothuv
install_latest_release_wheel VFRToCFR Selur/Vapoursynth-VFRToCFR
install_latest_release_wheel FixTelecinedFades Selur/Fix-Telecined-Fades
install_latest_release_wheel LGhost Selur/VapourSynth-LGhost
install_latest_release_wheel assrender Selur/assrender
# ncnn/Vulkan resizers, each in its own vapoursynth/plugins/<name>/ folder with its models (RealCUGAN 63 MB, SRMD 39 MB, RealSR 81 MB)
install_latest_release_wheel RealCUGAN Selur/VapourSynth-RealCUGAN-ncnn-Vulkan
install_latest_release_wheel SRMD Selur/VapourSynth-SRMD-ncnn-Vulkan
install_latest_release_wheel RealSR Selur/VapourSynth-RealSR-ncnn-Vulkan
# dpid (Selur/VapourSynth-dpid, API 4 port, namespace dpid, libdpid.so): resizer DPID and the downscale before resizing
install_latest_release_wheel dpid Selur/VapourSynth-dpid
# MotionMask (Selur/vapoursynth-motionmask-api4, API 4 port with SSE2/AVX2 kernels, namespace motionmask, libmotionmask.so): masked.py, motion masks
install_latest_release_wheel MotionMask Selur/vapoursynth-motionmask-api4
# AWarpSharp2 (Selur/vapoursynth-awarpsharp2, API 4 port, namespace warp, libawarpsharp2.so): tools value warp next to awarp
install_latest_release_wheel AWarpSharp2 Selur/vapoursynth-awarpsharp2
# aWarpSharpMT (Selur/aWarpSharpMT, namespace awarpsharpmt, libaWarpSharpMT.so): tools value awarpsharpmt (warp default)
install_latest_release_wheel aWarpSharpMT Selur/aWarpSharpMT
# ExBlend (Selur/ExBlend, namespace exblend, libExBlend.so): VsExBlend and VsAnimDeblend (Hybrid docs 68)
install_latest_release_wheel ExBlend Selur/ExBlend
# DeblendS (Selur/DeblendS, deblending with cadence detection, namespace deblends, libDeblendS.so): VsDeblendS (Hybrid docs 147)
install_latest_release_wheel DeblendS Selur/DeblendS
# AutoChromaFix (Selur/AutoChromaFix, finds and corrects the shift of chroma against luma, namespace autochromafix,
# libAutoChromaFix.so): VsAutoChromaFix (Hybrid docs 153)
install_latest_release_wheel AutoChromaFix Selur/AutoChromaFix
# SpotLess (Selur/SpotLess, sharpening and restoring of SpotDelta, namespace spotless, libSpotLess.so): SpotLess.py uses it when
# it is loaded, VsSpotLess loads it for DeltaRestore (Hybrid docs 154)
install_latest_release_wheel SpotLess Selur/SpotLess
# ProToon (Selur/ProToon, darkens and sharpens the lines of cartoons, namespace protoon, libProToon.so): VsProToon
# (Hybrid docs 155)
install_latest_release_wheel ProToon Selur/ProToon
# FrameRateConverter (Selur/FrameRateConverter, blending, stripe and continuous masks, namespace frc, libframerateconverter.so):
# FrameRateConverter.py, VsFramerateConverter (Hybrid docs 56)
install_latest_release_wheel FrameRateConverter Selur/FrameRateConverter
# DeSpot (Selur/despot, port of DeSpot 3.6.3, namespace despot, libDeSpot.so): VsDespot
install_latest_release_wheel DeSpot Selur/despot
# AutoLevels (Selur/AutoLevels, port of AutoLevels 0.12 Beta 3, namespace autolevels, libAutoLevels.so): VsAutoLevels (Hybrid docs 88)
install_latest_release_wheel AutoLevels Selur/AutoLevels
# ColorBalance (iAvoe/ColorBalance_VS_AVS_Plus, GIMP style color balance, namespace colorbalance, libColorBalance.so): VsColorBalance (Hybrid docs 132)
install_latest_release_wheel ColorBalance iAvoe/ColorBalance_VS_AVS_Plus
# MMPX (iAvoe/MMPX_VS_AVS_Plus, 2x pixel art upscaling, namespace mmpx, libMMPX.so): VsMMPX
install_latest_release_wheel MMPX iAvoe/MMPX_VS_AVS_Plus
# Deflicker (Selur/Deflicker, port of Deflicker 0.6, namespace deflicker, libDeflicker.so): mean luma stabilizer
install_latest_release_wheel Deflicker Selur/Deflicker
# FlowDeflicker (Selur/FlowDeflicker, port of fabiocolor-deflicker, namespace flowdeflicker, libFlowDeflicker.so): VsFlowDeflicker (Hybrid docs 134)
install_latest_release_wheel FlowDeflicker Selur/FlowDeflicker
# HDRAGCNext (Selur/HDRAGC-Next, shadow brightening, namespace hlgef, libHDRAGCNext.so): VsHDRAGCNext (Hybrid docs 139)
install_latest_release_wheel HDRAGCNext Selur/HDRAGC-Next
# DeFreq (Selur/DeFreqPlus, port of DeFreq 0.7, namespace defreq, libDeFreq.so, FFTW built in): VsDeFreq (Hybrid docs 108)
install_latest_release_wheel DeFreq Selur/DeFreqPlus
# amDCT (Selur/amDCT 2.0, AviSynth+/VapourSynth port of amDCT 1.4.2, namespace amdct, libamDCT.so): VsAmDCT (Hybrid docs 120)
install_latest_release_wheel amDCT Selur/amDCT
# BlockDetect (Selur/BlockDetect, port of AviSynthPlus-BlockDetect, namespace blockdetect, libBlockDetect.so): Diagnosis block check (Hybrid docs 115)
install_latest_release_wheel BlockDetect Selur/BlockDetect
# ScratchDetect (Selur/ScratchDetect, line scratch detection after Newson et al. 2014, namespace scratchdetect, libScratchDetect.so): mask type Scratches (Hybrid docs 123)
install_latest_release_wheel ScratchDetect Selur/ScratchDetect
# Dust (Selur/Dust, port of DustPort 1.0.0, namespace dust, libDust.so): DustDenoise.py / VsDustDenoise (Hybrid docs 92)
install_latest_release_wheel Dust Selur/Dust
# Deen (Selur/Deen, port of Deen 1.0 beta 1, namespace deen, libDeen.so): fupp.py (HybridFuPP)
install_latest_release_wheel Deen Selur/Deen
# Retinex (Selur/VapourSynth-Retinex-api4, API 4 port with SSE2/AVX2 kernels, namespace retinex, libretinex.so): MSRCP/MSRCR
install_latest_release_wheel Retinex Selur/VapourSynth-Retinex-api4

echo "  📦 Installing vsjetpack from git..."
"$VS_PY_BIN" -m pip install --disable-pip-version-check -q \
  "vsjetpack @ git+https://github.com/Jaded-Encoding-Thaumaturgy/vs-jetpack.git@de0ba4a1ab2c1aa1bdf8024e62d551402e2a2cf6"

# pip's vspipe entry script carries this build machine's interpreter path as shebang and would shadow the real
# vspipe (site-packages/vapoursynth, next in AppRun's PATH) - it only works where the build tree still exists.
rm -f "$VS_PYTHON/bin/vspipe"
# python/bin/ffmsindex (statically linked, from the vapoursynth-ffms2 wheel) stays: Hybrid indexes FFMS2 jobs with it, so the index matches libffms2.so.

VS_SITE="$VS_PYTHON/lib/python3.14/site-packages"
VS_PLUGDIR="$VS_SITE/vapoursynth/plugins"

echo "  🔧 Building the 12 plugins with no pip wheel (docs 32, 1)..."
"$SCRIPT_DIR/build-vapoursynth-plugins.sh" "$DEPLOY_DIR/vsplugins-build"
cp "$DEPLOY_DIR"/vsplugins-build/*.so "$DEPLOY_DIR"/vsplugins-build/*-LICENSE.txt "$VS_PLUGDIR/"
# OpenCL loader and libgomp of the Anime4KCPP build (RUNPATH $ORIGIN/../../vapoursynth_anime4kcpp.libs)
cp -r "$DEPLOY_DIR/vsplugins-build/vapoursynth_anime4kcpp.libs" "$VS_SITE/"
# Patched libplacebo of the vs-placebo build replaces the wheel's copy under the same renamed file name (libvs_placebo.so came with *.so)
for lib in "$DEPLOY_DIR"/vsplugins-build/vs_placebo.libs/*; do
  [ -f "$VS_SITE/vs_placebo.libs/$(basename "$lib")" ] || { echo "  ❌ $(basename "$lib") is not in the installed vs-placebo wheel (VSPLACEBO_VERSION in build-vapoursynth-plugins.sh)"; exit 1; }
  cp "$lib" "$VS_SITE/vs_placebo.libs/"
done

echo "  🔧 Installing vsconfig-write.py (fixes vspipe on python-build-standalone, docs 32, 2.1)..."
cp "$SCRIPT_DIR/vsconfig-write.py" "$VS_SITE/vapoursynth/"

if [ ! -d "$VS_DIR/vsscripts/.git" ]; then
  echo "  ⬇️ Cloning vsscripts..."
  git clone --depth 1 https://github.com/Selur/VapoursynthScriptsInHybrid.git "$VS_DIR/vsscripts"
fi

# LUTs, RIFE and the GLSL shaders are not bundled: Hybrid installs them as its add-on general into ~/.hybrid/addons (docs 95)

# Hybrid's translations (docs 58) go next to the binary; qtbase_*.qm already sit in usr/translations (qt.conf).
HYBRID_SRC="${HYBRID_SRC:-$SCRIPT_DIR/../Hybrid}"
if ! ls "$HYBRID_SRC"/translations/hybrid_*.ts >/dev/null 2>&1; then
  echo "  ❌ no translations/hybrid_*.ts in $HYBRID_SRC (set HYBRID_SRC to the Hybrid checkout)"
  exit 1
fi
mkdir -p "$APPDIR/usr/bin/translations"
cp "$HYBRID_SRC"/translations/hybrid_*.ts "$APPDIR/usr/bin/translations/"
echo "  🌐 $(ls "$APPDIR"/usr/bin/translations/hybrid_*.ts | wc -l) translations from $HYBRID_SRC"

# arnndn speech denoiser models (Hybrid: Audio > Filtering > Denoise, docs 122 §4.1) go next to the binary.
# Pinned commit of richardpl/arnndn-models, every file checked by SHA-256; the download cache survives the AppDir rebuild.
ARNNDN_COMMIT=0fda24c46d78f0207d820bb970fbe85c1971b39c
ARNNDN_CACHE="$SCRIPT_DIR/arnndn-models"
mkdir -p "$ARNNDN_CACHE" "$APPDIR/usr/bin/arnndn"
while read -r sum name; do
  if ! echo "$sum  $ARNNDN_CACHE/$name" | sha256sum -c --status >/dev/null 2>&1; then
    curl -fsSL -o "$ARNNDN_CACHE/$name" "https://raw.githubusercontent.com/richardpl/arnndn-models/$ARNNDN_COMMIT/$name"
  fi
  if ! echo "$sum  $ARNNDN_CACHE/$name" | sha256sum -c --status; then
    echo "  ❌ arnndn model $name: checksum mismatch"
    exit 1
  fi
  cp "$ARNNDN_CACHE/$name" "$APPDIR/usr/bin/arnndn/"
done <<'ARNNDN_SUMS'
ae3f7411e1e6a884f839a4a145c394408398f09854dbc1216ee02faafc98a17b bd.rnnn
f1357c4e5be9dee8467bead486dfced2d75b640c26ad0b594fa7f102322371d9 cb.rnnn
1957528b752799fddf06270bc5469af7cf54c3badc358544ae2abed730943ff9 lq.rnnn
4e84a448a4baf937992aaf4d10c8258007ec5d24219b6647dfd5fb4b563ad231 mp.rnnn
70bb6685eb0c2a1d18e2918dca3fbfbd39317010b1802eb1b6ea73a92f3fdec0 sh.rnnn
6b8943dc4a9b6b24425873992a44f29c0577503276456af46a8854774faeb294 std.rnnn
ARNNDN_SUMS
cp "$SCRIPT_DIR/arnndn-README.txt" "$APPDIR/usr/bin/arnndn/README.txt"
echo "  🎙️ $(ls "$APPDIR"/usr/bin/arnndn/*.rnnn | wc -l) arnndn models"

# Stable, Python-version-independent paths for Hybrid's C++ side (Stufe E); "site-packages" name is required, see SystemHelper::resolveVapoursynthSitePackagesPath().
ln -sf "python/lib/python3.14/site-packages" "$VS_DIR/site-packages"
ln -sf "site-packages/vapoursynth/vspipe" "$VS_DIR/vspipe"
# nvencc --vpy opens libvapoursynth-script.so, the wheel names it libvsscript.so (vsconfig-write.py registers both paths)
ln -sf "libvsscript.so" "$VS_DIR/python/lib/python3.14/site-packages/vapoursynth/libvapoursynth-script.so"

echo "🔍 Scanning for missing dependencies..."

MISSING_LIBS=()

scan_binary_deps() {
    local BIN="$1"

    while IFS= read -r line; do
        lib=$(echo "$line" | awk '{print $1}')
        echo "  ❌ Missing dependency: $lib for $BIN"
        MISSING_LIBS+=("$lib")
    done < <(ldd "$BIN" 2>/dev/null | grep "not found" || true)
}

# Scan using original binaries (correct)
for bin in $all_binaries; do
    echo "➡️ Checking: $bin"
    scan_binary_deps "$TOOLS_DIR/$bin"
done

# Remove duplicates
MISSING_LIBS=($(printf "%s\n" "${MISSING_LIBS[@]}" | sort -u))
echo "📋 Missing libs to bundle: ${MISSING_LIBS[*]}"

echo "🔧 Resolving missing libraries..."

resolve_and_copy_lib() {
    local LIB="$1"
    local FOUND=""

    FOUND=$(ldconfig -p | grep "/$LIB" | awk '{print $NF}' | head -n1 || true)

    if [ -z "$FOUND" ]; then
        echo "  ⚠️ Could not locate: $LIB"
        return 1
    fi

    echo "  📦 Copying: $FOUND"
    cp -v --preserve=links "$FOUND" "$APPDIR/usr/lib/" || true

    local DIR=$(dirname "$FOUND")
    local BASE=$(basename "$FOUND" | sed 's/\.so.*/.so/')

    for so in "$DIR/$BASE"*; do
        [ -f "$so" ] && cp -v --preserve=links "$so" "$APPDIR/usr/lib/" || true
    done
}

for lib in "${MISSING_LIBS[@]}"; do
    resolve_and_copy_lib "$lib"
done

echo "🔄 Re-checking dependencies after bundling..."
UNRESOLVED_AGAIN=0

for bin in $all_binaries; do
    echo "➡️ Checking: $bin"
    if ldd "$TOOLS_DIR/$bin" | grep -q "not found"; then
        echo "  ❌ Still missing after bundling!"
        UNRESOLVED_AGAIN=1
    fi
done

if [ "$UNRESOLVED_AGAIN" -eq 1 ]; then
    echo "⚠️ Warning: Some libraries could not be resolved automatically."
else
    echo "✅ All dependencies successfully bundled."
fi

# --- 32-bit runtime support ---
echo "🔍 Bundling 32-bit libraries..."
for bin in $all_binaries; do
    if file "$APPDIR/usr/bin/$bin" | grep -q "32-bit"; then
        echo "📦 Detected 32-bit binary: $bin"
        deps=$(ldd "$APPDIR/usr/bin/$bin" | awk '/=>/ {print $3}' | grep "^/lib" || true)
        for dep in $deps; do
            if [ -f "$dep" ]; then
                echo "  ↳ Copying dependency: $dep"
                target="$APPDIR/usr/lib32$(dirname "$dep")"
                mkdir -p "$target"
                cp -v --preserve=links "$dep" "$target"/ || true
            fi
        done
        if [ -f "/lib/ld-linux.so.2" ]; then
            echo "  ↳ Copying ld-linux.so.2"
            cp -v /lib/ld-linux.so.2 "$APPDIR/usr/lib32/" || true
        fi
    fi
done

# --- Icon + desktop file ---
ICON_PATH="$SCRIPT_DIR/icons/icon.png"
if [ ! -f "$ICON_PATH" ]; then
  echo "❌ Icon missing: $ICON_PATH"
  exit 1
fi

# linuxdeploy only accepts a fixed set of icon resolutions (8..512px) for -i; the 1024px source fails with
# "invalid x resolution" and linuxdeploy aborts to the fallback path. The hicolor theme also only
# recognizes sizes its own index.theme declares (checked against the system's hicolor/index.theme -
# "1024x1024" isn't one of them, "512x512" is), so QIcon::fromTheme("hybrid") silently finds nothing
# at 1024x1024 regardless of XDG_DATA_DIRS. Both uses share the same 512px downscale.
# ImageMagick 7 (Ubuntu 26.04) is "magick", ImageMagick 6 (Ubuntu 24.04) only has "convert"
if command -v magick >/dev/null; then magick "$ICON_PATH" -resize 512x512 "$APPDIR/hybrid.png"; else convert "$ICON_PATH" -resize 512x512 "$APPDIR/hybrid.png"; fi
cp "$APPDIR/hybrid.png" "$APPDIR/usr/share/icons/hicolor/512x512/apps/hybrid.png"

cat <<EOF > "$APPDIR/usr/share/applications/hybrid.desktop"
[Desktop Entry]
Name=Hybrid
Comment=Video Encoding Tool
Exec=HybridLauncher
Icon=hybrid
Terminal=false
Type=Application
Categories=AudioVideo;Video;
EOF

# --- Launchers ---
cat <<'EOF' > "$APPDIR/usr/bin/HybridLauncher"
#!/usr/bin/env bash
set -euo pipefail
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."

export APP_LIB="$HERE/usr/lib"
export APP_LIB32="$HERE/usr/lib32"

export LD_LIBRARY_PATH="$APP_LIB:$APP_LIB32:${LD_LIBRARY_PATH:-}"

# libwayland comes from the host: the host's Mesa (libEGL_mesa) is built against the host's libwayland-client and fails with the
# bundled one from the build host once that is older ("undefined symbol: wl_display_create_queue_with_name", wayland >= 1.23).
# The bundled copy in wayland-fallback only serves systems without libwayland.
LDCACHE="$( { /sbin/ldconfig -p || /usr/sbin/ldconfig -p || ldconfig -p; } 2>/dev/null || true)"
if ! grep -q "libwayland-client.so.0 (libc6,x86-64)" <<<"$LDCACHE"; then
  export LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$APP_LIB/wayland-fallback"
fi
# libOpenGL.so.0 (libglvnd, needed by the bundled Qt) comes from the host as well, next to the host's libGLdispatch; a fresh Ubuntu
# desktop has libglvnd0, libglx0 and libegl1 but not libopengl0, and Hybrid would not start. The copy in opengl-fallback serves those.
if ! grep -q "libOpenGL.so.0 (libc6,x86-64)" <<<"$LDCACHE"; then
  export LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$APP_LIB/opengl-fallback"
fi

export QT_PLUGIN_PATH="$HERE/usr/lib/qt6/plugins"
export QT_QPA_PLATFORM_PLUGIN_PATH="$HERE/usr/lib/qt6/plugins/platforms"
export QML2_IMPORT_PATH="$HERE/usr/lib/qt6/qml"

export GIO_MODULE_DIR="$HERE/usr/lib/gio/modules"
# unset or empty means these two; without them the Vulkan loader misses the drivers in /usr/share/vulkan
export XDG_DATA_DIRS="$HERE/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"

# Number format "C" for Hybrid and everything it starts (Hybrid sets the same itself, docs 144 section 7.7): Qt switches a process to
# the system locale, and with a decimal comma (de_DE) torch_tensorrt builds broken TensorRT engines. LC_ALL would override LC_NUMERIC,
# so its language moves to LANG.
if [ -n "${LC_ALL:-}" ]; then
  export LANG="$LC_ALL"
  unset LC_ALL
fi
export LC_NUMERIC=C

# Bundled VapourSynth (docs 32); vsconfig-write.py must rerun every launch, the AppImage mount path changes each time (section 2.1).
VS_PYTHON="$HERE/usr/vapoursynth/python"
if [ -x "$VS_PYTHON/bin/python3" ]; then
  export PYTHONHOME="$VS_PYTHON"
  # The torch add-on unpacks into ~/.hybrid/addons/python (Hybrid docs 144): behind the bundle in PYTHONPATH, so bundled packages win,
  # and as user site, where cuda-pathfinder (cupy) looks for the CUDA libraries; the host's ~/.local stays out.
  VS_OVERLAY="$HOME/.hybrid/addons/python"
  export PYTHONPATH="$VS_PYTHON/lib/python3.14/site-packages:$VS_OVERLAY/lib/python3.14/site-packages"
  export PYTHONUSERBASE="$VS_OVERLAY"
  export PATH="$VS_PYTHON/bin:$VS_PYTHON/lib/python3.14/site-packages/vapoursynth:$PATH"
  # A host libvapoursynth.so.4 in LD_LIBRARY_PATH beats the module's RUNPATH; an older one fails vspipe (docs 32, 2.1).
  export LD_LIBRARY_PATH="$VS_PYTHON/lib/python3.14/site-packages/vapoursynth:$LD_LIBRARY_PATH"
  "$VS_PYTHON/bin/python3" \
    "$VS_PYTHON/lib/python3.14/site-packages/vapoursynth/vsconfig-write.py" >/dev/null 2>&1 || true
fi

# Self-register the .desktop entry + icon so GNOME/desktop shells can resolve Hybrid's own icon for
# the dock/taskbar - a bare AppImage isn't "installed" anywhere by default (docs 32, 2.1/2.5).
# $APPIMAGE (set by the AppImage runtime) is the persistent path to the .AppImage file itself, unlike
# $HERE which is the ephemeral mount point - rewritten every launch so a moved AppImage stays correct.
if [ -n "${APPIMAGE:-}" ]; then
  DESKTOP_DIR="$HOME/.local/share/applications"
  ICON_DIR="$HOME/.local/share/icons/hicolor/512x512/apps"
  mkdir -p "$DESKTOP_DIR" "$ICON_DIR"
  cat > "$DESKTOP_DIR/hybrid.desktop" <<DESKTOPEOF
[Desktop Entry]
Name=Hybrid
Comment=Video Encoding Tool
Exec=$APPIMAGE
Icon=hybrid
Terminal=false
Type=Application
Categories=AudioVideo;Video;
DESKTOPEOF
  cp "$HERE/hybrid.png" "$ICON_DIR/hybrid.png" 2>/dev/null || true
fi

# Platform: Wayland when available, else XCB; a platform the caller chose stays (QT_QPA_PLATFORM=offscreen without a display),
# under --headless Hybrid picks offscreen itself
if [ -n "${QT_QPA_PLATFORM:-}" ] || [[ " $* " == *" --headless "* ]]; then
  :
elif [ -n "${WAYLAND_DISPLAY:-}" ] && \
   { [ -f "$HERE/usr/lib/qt6/plugins/platforms/libqwayland.so" ] || [ -f "$HERE/usr/lib/qt6/plugins/platforms/libqwayland-generic.so" ]; }; then
  export QT_QPA_PLATFORM="wayland;xcb"
else
  export QT_QPA_PLATFORM="xcb"
fi

BIN="$HERE/usr/bin/Hybrid"
# Host 'file' without the bundled libmagic: libmagic 5.45 from the build host cannot read a newer host magic.mgc
# ("File 5.45 supports only version 18 magic files").
if env -u LD_LIBRARY_PATH file "$BIN" | grep -q "32-bit"; then
  if [ -x "$APP_LIB32/ld-linux.so.2" ]; then
    exec "$APP_LIB32/ld-linux.so.2" --library-path "$APP_LIB32:$APP_LIB" "$BIN" "$@"
  else
    exec "$BIN" "$@"
  fi
else
  exec "$BIN" "$@"
fi
EOF
chmod +x "$APPDIR/usr/bin/HybridLauncher"

cat <<'EOF' > "$APPDIR/AppRun"
#!/usr/bin/env bash
set -euo pipefail
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

export APP_LIB="$HERE/usr/lib"
export APP_LIB32="$HERE/usr/lib32"

export LD_LIBRARY_PATH="$APP_LIB:$APP_LIB32:${LD_LIBRARY_PATH:-}"

# libwayland comes from the host: the host's Mesa (libEGL_mesa) is built against the host's libwayland-client and fails with the
# bundled one from the build host once that is older ("undefined symbol: wl_display_create_queue_with_name", wayland >= 1.23).
# The bundled copy in wayland-fallback only serves systems without libwayland.
LDCACHE="$( { /sbin/ldconfig -p || /usr/sbin/ldconfig -p || ldconfig -p; } 2>/dev/null || true)"
if ! grep -q "libwayland-client.so.0 (libc6,x86-64)" <<<"$LDCACHE"; then
  export LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$APP_LIB/wayland-fallback"
fi
# libOpenGL.so.0 (libglvnd, needed by the bundled Qt) comes from the host as well, next to the host's libGLdispatch; a fresh Ubuntu
# desktop has libglvnd0, libglx0 and libegl1 but not libopengl0, and Hybrid would not start. The copy in opengl-fallback serves those.
if ! grep -q "libOpenGL.so.0 (libc6,x86-64)" <<<"$LDCACHE"; then
  export LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$APP_LIB/opengl-fallback"
fi

export QT_PLUGIN_PATH="$HERE/usr/lib/qt6/plugins"
export QT_QPA_PLATFORM_PLUGIN_PATH="$HERE/usr/lib/qt6/plugins/platforms"
export QML2_IMPORT_PATH="$HERE/usr/lib/qt6/qml"

export GIO_MODULE_DIR="$HERE/usr/lib/gio/modules"
# unset or empty means these two; without them the Vulkan loader misses the drivers in /usr/share/vulkan
export XDG_DATA_DIRS="$HERE/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"

# Number format "C" for Hybrid and everything it starts (Hybrid sets the same itself, docs 144 section 7.7): Qt switches a process to
# the system locale, and with a decimal comma (de_DE) torch_tensorrt builds broken TensorRT engines. LC_ALL would override LC_NUMERIC,
# so its language moves to LANG.
if [ -n "${LC_ALL:-}" ]; then
  export LANG="$LC_ALL"
  unset LC_ALL
fi
export LC_NUMERIC=C

# Bundled VapourSynth (docs 32); vsconfig-write.py must rerun every launch, the AppImage mount path changes each time (section 2.1).
VS_PYTHON="$HERE/usr/vapoursynth/python"
if [ -x "$VS_PYTHON/bin/python3" ]; then
  export PYTHONHOME="$VS_PYTHON"
  # The torch add-on unpacks into ~/.hybrid/addons/python (Hybrid docs 144): behind the bundle in PYTHONPATH, so bundled packages win,
  # and as user site, where cuda-pathfinder (cupy) looks for the CUDA libraries; the host's ~/.local stays out.
  VS_OVERLAY="$HOME/.hybrid/addons/python"
  export PYTHONPATH="$VS_PYTHON/lib/python3.14/site-packages:$VS_OVERLAY/lib/python3.14/site-packages"
  export PYTHONUSERBASE="$VS_OVERLAY"
  export PATH="$VS_PYTHON/bin:$VS_PYTHON/lib/python3.14/site-packages/vapoursynth:$PATH"
  # A host libvapoursynth.so.4 in LD_LIBRARY_PATH beats the module's RUNPATH; an older one fails vspipe (docs 32, 2.1).
  export LD_LIBRARY_PATH="$VS_PYTHON/lib/python3.14/site-packages/vapoursynth:$LD_LIBRARY_PATH"
  "$VS_PYTHON/bin/python3" \
    "$VS_PYTHON/lib/python3.14/site-packages/vapoursynth/vsconfig-write.py" >/dev/null 2>&1 || true
fi

# Self-register the .desktop entry + icon so GNOME/desktop shells can resolve Hybrid's own icon for
# the dock/taskbar - a bare AppImage isn't "installed" anywhere by default (docs 32, 2.1/2.5).
# $APPIMAGE (set by the AppImage runtime) is the persistent path to the .AppImage file itself, unlike
# $HERE which is the ephemeral mount point - rewritten every launch so a moved AppImage stays correct.
if [ -n "${APPIMAGE:-}" ]; then
  DESKTOP_DIR="$HOME/.local/share/applications"
  ICON_DIR="$HOME/.local/share/icons/hicolor/512x512/apps"
  mkdir -p "$DESKTOP_DIR" "$ICON_DIR"
  cat > "$DESKTOP_DIR/hybrid.desktop" <<DESKTOPEOF
[Desktop Entry]
Name=Hybrid
Comment=Video Encoding Tool
Exec=$APPIMAGE
Icon=hybrid
Terminal=false
Type=Application
Categories=AudioVideo;Video;
DESKTOPEOF
  cp "$HERE/hybrid.png" "$ICON_DIR/hybrid.png" 2>/dev/null || true
fi

# Platform: Wayland when available, else XCB; a platform the caller chose stays (QT_QPA_PLATFORM=offscreen without a display),
# under --headless Hybrid picks offscreen itself
if [ -n "${QT_QPA_PLATFORM:-}" ] || [[ " $* " == *" --headless "* ]]; then
  :
elif [ -n "${WAYLAND_DISPLAY:-}" ] && \
   { [ -f "$HERE/usr/lib/qt6/plugins/platforms/libqwayland.so" ] || [ -f "$HERE/usr/lib/qt6/plugins/platforms/libqwayland-generic.so" ]; }; then
  export QT_QPA_PLATFORM="wayland;xcb"
else
  export QT_QPA_PLATFORM="xcb"
fi

BIN="$HERE/usr/bin/Hybrid"
# Host 'file' without the bundled libmagic: libmagic 5.45 from the build host cannot read a newer host magic.mgc
# ("File 5.45 supports only version 18 magic files").
if env -u LD_LIBRARY_PATH file "$BIN" | grep -q "32-bit"; then
  if [ -x "$APP_LIB32/ld-linux.so.2" ]; then
    exec "$APP_LIB32/ld-linux.so.2" --library-path "$APP_LIB32:$APP_LIB" "$BIN" "$@"
  else
    exec "$BIN" "$@"
  fi
else
  exec "$BIN" "$@"
fi
EOF
chmod +x "$APPDIR/AppRun"

cp "$APPDIR/usr/share/applications/hybrid.desktop" "$APPDIR/"

# --- Download linuxdeploy and appimagetool (unchanged) ---
cd "$DEPLOY_DIR"
wget -q -O linuxdeploy-x86_64.AppImage https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-x86_64.AppImage || true
wget -q -O linuxdeploy-plugin-qt-x86_64.AppImage https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-x86_64.AppImage || true
# appimagetool from its own repo (AppImageKit is deprecated): its static runtime needs no libfuse2, neither here nor in the
# Hybrid AppImage it writes (Ubuntu 24.04 does not install libfuse2t64 by default)
wget -q -O appimagetool-x86_64.AppImage https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage || true
chmod +x linuxdeploy-*.AppImage appimagetool-x86_64.AppImage || true

export LD_LIBRARY_PATH="$APPDIR/usr/lib:$APPDIR/usr/lib32"
# /usr/bin/qmake is qtchooser and resolves to Qt 5 (qtbase5-dev is installed for d2vwitch); the qt plugin then finds no modules
export QMAKE="$(command -v qmake6)"

./linuxdeploy-x86_64.AppImage --appdir "$APPDIR" \
  -e "$APPDIR/usr/bin/Hybrid" \
  -i "$APPDIR/hybrid.png" \
  -d "$APPDIR/usr/share/applications/hybrid.desktop" \
  --plugin qt || echo "⚠️ linuxdeploy failed — fallback will run."

# --- Bundle Qt6 libs (Core + DBus + all essentials) ---
mkdir -p "$APPDIR/usr/lib/qt6/plugins"
# pkg-config resolves the real per-distro path (e.g. /usr/lib/x86_64-linux-gnu on Debian/Ubuntu,
# /usr/lib on Arch) instead of hardcoding one distro's layout - a wrong path here means this whole
# block silently bundles nothing, since every use below is guarded by an existence check.
QT_LIB_DIR="$(pkg-config --variable=libdir Qt6Core 2>/dev/null || echo /usr/lib)"
QT_LIBS=("Qt6Core" "Qt6Gui" "Qt6Widgets" "Qt6Xml" "Qt6Svg" "Qt6Multimedia" \
         "Qt6Network" "Qt6Concurrent" "Qt6OpenGL" "Qt6Qml" "Qt6Quick" \
         "Qt6QuickControls2" "Qt6DBus")

echo "📦 Copying Qt6 libraries..."
mkdir -p "$APPDIR/usr/lib"
for lib in "${QT_LIBS[@]}"; do
    for so in "$QT_LIB_DIR/lib${lib}.so"*; do
        [ -f "$so" ] && cp -v --preserve=links "$so" "$APPDIR/usr/lib/"
    done
done

# --- Copy Qt plugins ---
QT_PLUGIN_DIR="$QT_LIB_DIR/qt6/plugins"
if [ -d "$QT_PLUGIN_DIR" ]; then
    echo "📦 Copying Qt6 plugins..."
    mkdir -p "$APPDIR/usr/lib/qt6/plugins"
    rsync -a "$QT_PLUGIN_DIR/" "$APPDIR/usr/lib/qt6/plugins/"
fi

echo "🔧 Bundling Qt platform plugins..."
QT_PLATFORM_PLUGINS_SRC="$QT_LIB_DIR/qt6/plugins/platforms"
QT_PLATFORM_PLUGINS_DST="$APPDIR/usr/lib/qt6/plugins/platforms"
mkdir -p "$QT_PLATFORM_PLUGINS_DST"

if [ -d "$QT_PLATFORM_PLUGINS_SRC" ]; then
  cp -v --preserve=links "$QT_PLATFORM_PLUGINS_SRC"/libqwayland*.so \
    "$QT_PLATFORM_PLUGINS_DST/" 2>/dev/null || echo "⚠️ Wayland plugins not found on build host"
  cp -v --preserve=links "$QT_PLATFORM_PLUGINS_SRC"/libqxcb.so \
    "$QT_PLATFORM_PLUGINS_DST/" 2>/dev/null || true
fi

# Wayland-Client-Lib
for lib in \
  libQt6WaylandClient.so.6 \
  libQt6WaylandCompositor.so.6 \
  libwayland-client.so.0 \
  libwayland-egl.so.1 \
  libwayland-cursor.so.0; do
  src=$(ldconfig -p | grep "/$lib" | awk '{print $NF}' | head -n1 || true)
  if [ -n "$src" ]; then
    cp -v --preserve=links "$src" "$APPDIR/usr/lib/" || true
  else
    echo "⚠️ $lib not found on build host"
  fi
done


# --- Fix RPATH in Hybrid binary ---
echo "🔧 Patching Hybrid binary RPATH..."
patchelf --set-rpath '$ORIGIN/../lib:$ORIGIN/../lib32' "$APPDIR/usr/bin/Hybrid"

# --- Verify DBus library loads internally ---
echo "🔍 Verifying libQt6DBus.so.6 in AppImage..."
if [ ! -f "$APPDIR/usr/lib/libQt6DBus.so.6" ]; then
    echo "❌ libQt6DBus.so.6 not found in AppDir!"
    exit 1
fi

THEORA_LIB_DIR="/usr/lib/x86_64-linux-gnu"
for lib in theoradec theoraenc; do
    for so in "$THEORA_LIB_DIR/lib${lib}.so."*; do
        [ -f "$so" ] && cp -v --preserve=links "$so" "$APPDIR/usr/lib/"
    done
done

pushd "$APPDIR/usr/lib" >/dev/null
for lib in theoradec theoraenc; do
    if ls lib${lib}.so.1* >/dev/null 2>&1; then
        real=$(ls lib${lib}.so.1*)
        ln -sf "$real" lib${lib}.so.2
        echo "🔧 Created symlink lib${lib}.so.2 → $real"
    fi
done
popd >/dev/null

if [ -f "$QT_LIB_DIR/libQt6DBus.so.6" ]; then
  cp -v --preserve=links "$QT_LIB_DIR/libQt6DBus.so.6"* "$APPDIR/usr/lib/" || true
fi
if [ -f "/lib/x86_64-linux-gnu/libdbus-1.so.3" ]; then
  cp -v --preserve=links /lib/x86_64-linux-gnu/libdbus-1.so.3* "$APPDIR/usr/lib/" || true
fi

# ffplay links libSDL2 dynamically (build-tools.sh installs libsdl2-dev via apt, docs 35); unlike X11/ALSA/Pulse it isn't a base-desktop library guaranteed on the target machine, so the build machine always resolves it and the generic ldd "not found" scan above never catches it.
SDL2_LIB=$(ldconfig -p | grep '/libSDL2-2\.0\.so\.0' | awk '{print $NF}' | head -n1 || true)
if [ -n "$SDL2_LIB" ]; then
  echo "📦 Bundling $SDL2_LIB for ffplay..."
  cp -v --preserve=links "$SDL2_LIB"* "$APPDIR/usr/lib/" || true
else
  echo "⚠️ libSDL2-2.0.so.0 not found on build host — ffplay will be missing it in the AppImage"
fi

# ICU version Qt links against (Ubuntu 24.04: 74, 26.04: 78)
ICU_VERSION=$(ldd "$QT_LIB_DIR/libQt6Core.so.6" | sed -n 's/.*libicuuc\.so\.\([0-9]*\) =>.*/\1/p' | head -n1)
ICU_LIBS=("icui18n" "icuuc" "icudata")
for lib in "${ICU_LIBS[@]}"; do
    src="$QT_LIB_DIR/lib${lib}.so.${ICU_VERSION}"
    if [ -f "$src" ]; then
        cp -v --preserve=links "$src" "$APPDIR/usr/lib/" || true
    else
        echo "⚠️ ICU library missing on this system: $src"
    fi
done

mkdir -p "$APPDIR/usr/lib/gio/modules"

./linuxdeploy-x86_64.AppImage --appdir "$APPDIR" -e "$APPDIR/usr/bin/Hybrid" -i "$APPDIR/hybrid.png" -d "$APPDIR/usr/share/applications/hybrid.desktop" || true

# d2vwitch is a Qt5 program and creates a QGuiApplication even on the command line. linuxdeploy bundles its Qt5 libraries, but no Qt5
# platform plugin, and the launchers point QT_PLUGIN_PATH/QT_QPA_PLATFORM_PLUGIN_PATH at the Qt6 plugins - without a plugin it aborts at
# once with 'Could not find the Qt platform plugin "xcb"' and every MPEG-1/2 index job fails (check_job_runs.py vs-x264-mkv). The wrapper
# runs it on the Qt5 'offscreen' plugin, which needs no display, with its own plugin path; Hybrid keeps starting 'd2vwitch'.
# Done after the last linuxdeploy run, which patches the RUNPATH of the ELF files in usr/bin (the wrapper is not one).
# Only needed for a Qt5 build (dubhater/D2VWitch); Selur/D2VWitch v6 is a Qt6 program whose command line needs no platform plugin, then nothing is wrapped.
if [ -f "$APPDIR/usr/bin/d2vwitch" ] && file "$APPDIR/usr/bin/d2vwitch" | grep -q ELF && readelf -d "$APPDIR/usr/bin/d2vwitch" | grep -q "libQt5Core"; then
  QT5_OFFSCREEN="$(ls /usr/lib/*/qt5/plugins/platforms/libqoffscreen.so /usr/lib/qt5/plugins/platforms/libqoffscreen.so 2>/dev/null | head -n1 || true)"
  if [ -n "$QT5_OFFSCREEN" ]; then
    mkdir -p "$APPDIR/usr/lib/qt5/plugins/platforms"
    cp -v "$QT5_OFFSCREEN" "$APPDIR/usr/lib/qt5/plugins/platforms/"
    mv "$APPDIR/usr/bin/d2vwitch" "$APPDIR/usr/bin/d2vwitch.bin"
    cat > "$APPDIR/usr/bin/d2vwitch" <<'D2VEOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
export QT_PLUGIN_PATH="$HERE/../lib/qt5/plugins"
export QT_QPA_PLATFORM_PLUGIN_PATH="$HERE/../lib/qt5/plugins/platforms"
export QT_QPA_PLATFORM=offscreen
unset QML2_IMPORT_PATH
exec "$HERE/d2vwitch.bin" "$@"
D2VEOF
    chmod +x "$APPDIR/usr/bin/d2vwitch"
  else
    echo "⚠️ Qt5 offscreen platform plugin not found on build host (apt: libqt5gui5) - d2vwitch will not start"
  fi
fi

# libwayland out of usr/lib, the launchers take the host's (see there). After the last linuxdeploy run, which copies it back as a
# dependency of the Qt Wayland plugin, SDL2, GTK and sox; libQt6WaylandClient's RUNPATH would otherwise find it in usr/lib.
mkdir -p "$APPDIR/usr/lib/wayland-fallback"
mv -v "$APPDIR"/usr/lib/libwayland-*.so* "$APPDIR/usr/lib/wayland-fallback/" 2>/dev/null || true

# libOpenGL.so.0 for hosts without libopengl0 (the launchers add opengl-fallback only then): linuxdeploy leaves it out (excludelist),
# so the copy comes from the build host; one that did land in usr/lib moves over, it would hide the host's.
mkdir -p "$APPDIR/usr/lib/opengl-fallback"
mv -v "$APPDIR"/usr/lib/libOpenGL.so* "$APPDIR/usr/lib/opengl-fallback/" 2>/dev/null || true
if [ ! -e "$APPDIR/usr/lib/opengl-fallback/libOpenGL.so.0" ]; then
  HOST_LIBOPENGL="$( { /sbin/ldconfig -p || ldconfig -p; } 2>/dev/null | sed -n 's|.*libOpenGL\.so\.0 (libc6,x86-64) => ||p' | head -n 1)"
  if [ -n "$HOST_LIBOPENGL" ] && [ -e "$HOST_LIBOPENGL" ]; then
    cp -vL "$HOST_LIBOPENGL" "$APPDIR/usr/lib/opengl-fallback/libOpenGL.so.0"
  else
    echo "⚠️ libOpenGL.so.0 not found on build host (apt: libopengl0) - the AppImage will not start on hosts without it"
  fi
fi

# nvencc links libcuda.so.1: a copy linuxdeploy takes from the build host (under WSL a stub) would hide the driver's library
rm -fv "$APPDIR"/usr/lib/libcuda.so*

# Statically linked tools (dovi_tool, hdr10plus_tool) segfault once linuxdeploy has written a RUNPATH into them: after its last run
# the untouched files from tools/ go back.
for tool in "$TOOLS_DIR"/*; do
  [ -f "$tool" ] && [ -f "$APPDIR/usr/bin/$(basename "$tool")" ] || continue
  if file "$tool" | grep -q -E "static-pie linked|statically linked"; then
    cp -fv "$tool" "$APPDIR/usr/bin/$(basename "$tool")"
  fi
done

ARCH=x86_64 ./appimagetool-x86_64.AppImage "$APPDIR" "$OUT_APPIMAGE"

cd "$SCRIPT_DIR"
if [ "$KEEP_APPDIR" -eq 0 ]; then
  rm -rf "$DEPLOY_DIR"
fi

echo "✅ Build completed!"
echo "Output: $OUT_APPIMAGE"

if [ "$COMPRESS" -eq 1 ]; then
  echo "📦 Compressing AppImage with 7z..."
  7z a -m0=lzma2 -mx=9 "Hybrid_${version}.7z" "$OUT_APPIMAGE"
  echo "📦 Created: Hybrid_${version}.7z"
fi
