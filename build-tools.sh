#!/bin/bash
set -e

MAKEFLAGS="-j4"
# Same FFmpeg master commit as Hybrid's Windows ffmpeg.exe; FFMPEG_VERSION is the string `ffmpeg -version` reports.
FFMPEG_COMMIT="56e11dfd4ee14ee9984f8bce58006dc173835445"
FFMPEG_VERSION="N-130109-g56e11dfd4e"
# Same commits as Hybrid's Windows tools (media-autobuild_suite checkouts of 2026-12-12)
KVAZAAR_COMMIT="96aa3ed05a9a86b422d307b8618c91d12919bc73"
LAME_VERSION="4.1"
FAAC_COMMIT="1f432dff621966fa995231c83caf2d954c470b5a"
SOX_NG_COMMIT="a6409ba5ea18dcb76c0f288530cfecccb2e48b85"
OPUS_COMMIT="4e56a2e244036a11f341c2b72739f4840ee91f88"
LIBOPUSENC_COMMIT="3c65f440baff6220872ec11b0cbde37ef7a48f78"
OPUSFILE_COMMIT="6dfd29e7adb87f2e193575fc3fa88cbf1a0b27df"
OPUSTOOLS_COMMIT="41105874ca3003e179404d2d81b6b30cc0cf5242"
GPAC_COMMIT="2eb4054f9c8b23ab4a88f312e50de409cebb8067"
LIBVPX_COMMIT="f2402125d41c2438ee20c07f2ad33dace80eda13"
AOM_COMMIT="97f01dc470d4a5b2821168cad22e2f3274fa5b4c"
VVENC_COMMIT="3f5cf333acc67265447b15a5a907c238063155e8"
X265_COMMIT="03b580390cc9dd42cdf98bde0d29bd2022087e8c"
SVTAV1_COMMIT="11eab0ff868c9f6ea9bb55dcb9e017623d7e87a2"
# libvmaf for aomenc --tune=vmaf (static, model vmaf_v0.6.1.json goes next to the program)
VMAF_VERSION="v3.0.0"

base_dir=$(pwd)/tools/

# Shallow clone of FFMPEG_COMMIT into $1; FF_VERSION restores the version string a shallow clone cannot describe.
clone_ffmpeg () {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 https://github.com/FFmpeg/FFmpeg "$FFMPEG_COMMIT"
  git -C "$1" checkout -q FETCH_HEAD
  echo "$FFMPEG_VERSION" > "$1/FF_VERSION"
}

# Shallow clone of commit $3 of repository $1 into $2
clone_commit () {
  git init -q "$2"
  git -C "$2" fetch -q --depth 1 "$1" "$3"
  git -C "$2" checkout -q FETCH_HEAD
}

# Full clone of repository $1 into $2 at commit $3, so 'git describe' finds the release tag
clone_commit_full () {
  git clone -q "$1" "$2"
  git -C "$2" checkout -q "$3"
}

build_nasm () {
  # The system nasm (Ubuntu 26.04: 3.01) is new enough; 2.14.02 no longer compiles with GCC 15 (C23: "#typedef", bool).
  if command -v nasm >/dev/null; then
    cp "$(command -v nasm)" nasm
    return
  fi
  ver="2.14.02"
  wget https://www.nasm.us/pub/nasm/releasebuilds/$ver/nasm-${ver}.tar.xz
  tar xf nasm-${ver}.tar.xz
  cd nasm-$ver
  ./configure
  make $MAKEFLAGS
  cp nasm ..
  cd ..
  rm -rf nasm-$ver nasm-${ver}.tar.xz
}

# GCC 15's libstdc++ no longer pulls in <cstdint> indirectly; json11 (HDR10+) uses uint8_t without it
x265_cstdint_fix () {
  grep -q '#include <cstdint>' "$1/source/dynamicHDR10/json11/json11.cpp" || sed -i '1i #include <cstdint>' "$1/source/dynamicHDR10/json11/json11.cpp"
}

build_ffdep() {
    local dep="$1"
    local buildsystem="${2:-meson}"
    local extra="${3:-}"

    echo "=== Building dependency: $dep (buildsystem=$buildsystem) ==="
    cd "$dep" || return 1

    # Default-Install-Pfad
    : "${TARGET:=$top/libs}"

    case "$buildsystem" in
        meson)
            # Meson akzeptiert nur --prefix, nicht -Dprefix
            meson setup build --prefix="$TARGET" $extra
            ninja -C build install
            ;;
        cmake)
            cmake -B build -DCMAKE_INSTALL_PREFIX="$TARGET" $extra
            cmake --build build -j"$(nproc)"
            cmake --install build
            ;;
        autotools)
            if [ ! -f configure ]; then
                if [ -f autogen.sh ]; then
                    ./autogen.sh
                else
                    autoreconf -i
                fi
            fi
            ./configure --prefix="$TARGET" $extra
            make $MAKEFLAGS
            make install
            ;;
        none)
            if [ -f meson.build ]; then
                meson setup build --prefix="$TARGET" $extra
                ninja -C build install
            elif [ -f CMakeLists.txt ]; then
                cmake -B build -DCMAKE_INSTALL_PREFIX="$TARGET" $extra
                cmake --build build -j"$(nproc)"
                cmake --install build
            elif [ -f configure ] || [ -f autogen.sh ]; then
                [ -f autogen.sh ] && ./autogen.sh || autoreconf -if
                ./configure --prefix="$TARGET" --disable-shared --enable-static $extra
                make $MAKEFLAGS
                make install
            else
                echo "Unknown project type: $dep"
                cd ..
                return 1
            fi
            ;;
        *)
            echo "Unknown buildsystem: $buildsystem"
            cd ..
            return 1
            ;;
    esac

    cd ..
}

set -e
set -x

if [ $# -eq 0 ]; then
  args="all"
else
  args="$*"
fi

# System packages come from setup-root.sh (the only step with sudo); here they are only checked.
if [ -x "/usr/bin/apt" ]; then
  source "$(dirname "${BASH_SOURCE[0]}")/apt-packages.sh"
  require_packages "${BUILD_PACKAGES[@]}"
fi

mkdir -p tools
cd tools

### downloads only ###

### DivX265
if echo "$args" | grep -q -i -w -E 'all|divx265'
then
  echo "Downloading DivX265,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  wget -O DivX265 http://download.divx.com/hevc/DivX265_1_5_8
  chmod a+x DivX265
  cp -f DivX265 "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### neroAac
if echo "$args" | grep -q -i -w -E 'all|neroaac|neroaacenc'
then
  echo "Downloading NeroAAC,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  url="https://www.videohelp.com/download/NeroAACCodec-1.5.4.zip"
  wget --referer $url $url
  unzip NeroAACCodec-1.5.4.zip
  chmod a+x linux/neroAacEnc
  cp -f linux/neroAacEnc "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### 7zz (7-Zip 25.01, unpacks Hybrid's add-on archives; version and SHA-256 pinned like the macOS bundle)
if echo "$args" | grep -q -i -w -E 'all|7zz'
then
  echo "Downloading 7-Zip,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  wget -O 7z2501-linux-x64.tar.xz https://github.com/ip7z/7zip/releases/download/25.01/7z2501-linux-x64.tar.xz
  echo "4ca3b7c6f2f67866b92622818b58233dc70367be2f36b498eb0bdeaaa44b53f4  7z2501-linux-x64.tar.xz" | sha256sum -c -
  tar xf 7z2501-linux-x64.tar.xz 7zz
  chmod a+x 7zz
  cp -f 7zz "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### fast builds ###

### tsMuxeR
if echo "$args" | grep -q -i -w -E 'all|tsmuxer'
then
  echo "downloading tsMuxeR,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  # teaching-droid fork (3.x): CLI from the newest release (needs GLIBC_2.34, runs on 24.04 and 26.04)
  tsm_repo=https://github.com/teaching-droid/tsMuxer
  tsm_tag=$(curl -sfI "$tsm_repo/releases/latest" | sed -n 's|^[Ll]ocation: .*/releases/tag/\([^[:space:]]*\).*|\1|p')
  if [ -z "$tsm_tag" ]; then
    echo "tsMuxeR: no latest release found"
    exit 1
  fi
  tsm_zip="tsMuxeR-${tsm_tag#v}-linux-x64.zip"
  curl -sfL -o "$tsm_zip" "$tsm_repo/releases/download/$tsm_tag/$tsm_zip"
  curl -sfL -o "$tsm_zip.sha256" "$tsm_repo/releases/download/$tsm_tag/$tsm_zip.sha256"
  sha256sum -c "$tsm_zip.sha256"
  unzip -o -q "$tsm_zip" tsMuxeR
  chmod a+x tsMuxeR
  mv -f tsMuxeR "$base_dir"
  cd "$base_dir"

  cat <<EOL >tsMuxeR-sources.txt
$tsm_repo/releases/tag/$tsm_tag
$(cut -d' ' -f1 "build/$tsm_zip.sha256")  $tsm_zip
EOL
  rm -rf build
fi

### FlacGPU
if echo "$args" | grep -q -i -w -E 'all|flacgpu'
then
  echo "downloading FlacGPU,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  # Selur/FlacGPU: CLI from the newest release (built on Ubuntu 22.04, needs GLIBC_2.34); OpenCL is loaded at run time
  fg_repo=Selur/FlacGPU
  curl -sfL -o release.json "https://api.github.com/repos/$fg_repo/releases/latest"
  fg_tag=$(jq -r .tag_name release.json)
  case "$(uname -m)" in
    x86_64) fg_arch=x64 ;;
    aarch64) fg_arch=arm64 ;;
    *) fg_arch=$(uname -m) ;;
  esac
  fg_zip="flacgpu-${fg_tag}-linux-${fg_arch}.zip"
  fg_sha=$(jq -r --arg n "$fg_zip" '.assets[] | select(.name == $n) | .digest' release.json | sed 's/^sha256://')
  if [ -z "$fg_tag" ] || [ -z "$fg_sha" ] || [ "$fg_sha" = "null" ]; then
    echo "FlacGPU: no $fg_zip in the latest release"
    exit 1
  fi
  curl -sfL -o "$fg_zip" "https://github.com/$fg_repo/releases/download/$fg_tag/$fg_zip"
  echo "$fg_sha  $fg_zip" | sha256sum -c
  unzip -o -q "$fg_zip" flacgpu
  chmod a+x flacgpu
  mv -f flacgpu "$base_dir"
  cd "$base_dir"

  cat <<EOL >flacgpu-sources.txt
https://github.com/$fg_repo/releases/tag/$fg_tag
$fg_sha  $fg_zip
EOL
  rm -rf build
fi

### nvencc
if echo "$args" | grep -q -i -w -E 'all|nvencc|nvenc'
then
  echo "downloading nvencc,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  # rigaya's release package (built on Ubuntu 20.04, needs glibc 2.31 and the driver's libcuda.so.1): one binary for 24.04 and 26.04
  nvenc_repo=https://github.com/rigaya/NVEnc
  nvenc_tag=$(curl -sfI "$nvenc_repo/releases/latest" | sed -n 's|^[Ll]ocation: .*/releases/tag/\([^[:space:]]*\).*|\1|p')
  if [ -z "$nvenc_tag" ]; then
    echo "nvencc: no latest release found"
    exit 1
  fi
  nvenc_deb="nvencc_${nvenc_tag}_amd64.deb"
  curl -sfL -o "$nvenc_deb" "$nvenc_repo/releases/download/$nvenc_tag/$nvenc_deb"
  dpkg-deb --fsys-tarfile "$nvenc_deb" | tar -xO ./usr/bin/nvencc > nvencc
  chmod a+x nvencc
  mv -f nvencc "$base_dir"
  cd "$base_dir"

  cat <<EOL >nvencc-sources.txt
$nvenc_repo/releases/tag/$nvenc_tag
$(sha256sum "build/$nvenc_deb" | cut -d' ' -f1)  $nvenc_deb
EOL
  rm -rf build
fi

### dovi_tool and hdr10plus_tool
# not built: the static musl builds of quietvoid's releases (no glibc dependency, one binary for 24.04 and 26.04), pinned by release and SHA-256
fetch_quietvoid_tool() {
  local name="$1" version="$2" sha256="$3"
  local repo="https://github.com/quietvoid/$name"
  local archive="$name-$version-x86_64-unknown-linux-musl.tar.gz"
  echo "downloading $name $version,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  curl -sfL -o "$archive" "$repo/releases/download/$version/$archive"
  echo "$sha256  $archive" | sha256sum -c - || exit 1
  tar -xzf "$archive"
  chmod a+x "$name"
  mv -f "$name" "$base_dir"
  cd "$base_dir"
  cat <<EOL >"$name-sources.txt"
$repo/releases/tag/$version
$sha256  $archive
EOL
  rm -rf build
}
if echo "$args" | grep -q -i -w -E 'all|dovi_tool'
then
  fetch_quietvoid_tool dovi_tool 2.3.4 1844258e13c26607b32224bf1fa82b595d3b35949f5467405fda560daad32b3f
fi
if echo "$args" | grep -q -i -w -E 'all|hdr10plus_tool'
then
  fetch_quietvoid_tool hdr10plus_tool 1.7.2 06385f37a639d61ba21d4be3150c863846933bc3b58110e094d8fc8f1c2249f2
fi

### telxcc
if echo "$args" | grep -q -i -w -E 'all|telxcc'
then
  echo "building telxcc,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/kanongil/telxcc build
  gcc -O3 build/telxcc.c -o telxcc -s
  cat <<EOL >telxcc-sources.txt
https://github.com/kanongil/telxcc
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### FLVExtractCL
if echo "$args" | grep -q -i -w -E 'all|flvextract|flvextractcl'
then
  echo "building FLVExtractCL,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  wget http://www.moitah.net/download/latest/FLVExtractCL_cpp.zip
  unzip FLVExtractCL_cpp.zip
  # Boost >= 1.89 has no libboost_system any more (header-only)
  sed -i 's/ *-lboost_system//g' Makefile
  make
  strip FLVExtractCL
  cp -f FLVExtractCL "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### FrameCounter
if echo "$args" | grep -q -i -w -E 'all|framecounter'
then
  echo "building FrameCounter,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/Selur/FrameCounter build
  cd build
  qmake6
  make
  strip FrameCounter
  cp -f FrameCounter "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### IdxSubCutter
if echo "$args" | grep -q -i -w -E 'all|idxsubcutter'
then
  echo "building IdxSubCutter,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/Selur/IdxSubCutter build
  cd build
  qmake6
  make
  strip IdxSubCutter
  cp -f IdxSubCutter "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### vsViewer
if echo "$args" | grep -q -i -w -E 'all|vsviewer'
then
  echo "building vsViewer,..."
  cd "$base_dir"
  rm -rf build
  git clone https://github.com/Selur/vsViewer build
  cd build
  git clone https://github.com/vapoursynth/vapoursynth vapoursynth-git
  cd vapoursynth-git
  git checkout $(git tag | grep '^R72' | sort -V | tail -1)
  export LD_LIBRARY_PATH="$PWD/include"
  export CPPFLAGS="-I$PWD/include"
  echo "INCLUDEPATH += $PWD/include" >> ../vsViewer.pro
  cd ..
  qmake6 vsViewer.pro -spec linux-g++ CONFIG+=release
  make $MAKEFLAGS
  strip build/release-64bit-gcc/vsViewer
  cp -f build/release-64bit-gcc/vsViewer "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### lsdvd
if echo "$args" | grep -q -i -w -E 'all|lsdvd'
then
  echo "building lsdvd,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://git.code.sf.net/p/lsdvd/git build
  cd build
  autoreconf -if
  ./configure
  make
  strip lsdvd
  cp -f lsdvd "$base_dir"
  cd "$base_dir"
  cat <<EOL >lsdvd-sources.txt
https://git.code.sf.net/p/lsdvd/git
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### ffdcaenc
if echo "$args" | grep -q -i -w -E 'all|ffdcaenc|dcaenc'
then
  echo "building ffdcaenc,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/filler56789/ffdcaenc-2 build
  cd build
  autoreconf -if
  ./configure --disable-shared
  make
  strip ffdcaenc
  cp -f ffdcaenc "$base_dir"
  cd "$base_dir"
  cat <<EOL >ffdcaenc-sources.txt
https://github.com/filler56789/ffdcaenc-2
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### kvazaar
if echo "$args" | grep -q -i -w -E 'all|kvazaar'
then
  echo "building Kvazaar,..."
  cd "$base_dir"
  rm -rf build
  git clone https://github.com/ultravideo/kvazaar build
  cd build
  git checkout "$KVAZAAR_COMMIT"
  ./autogen.sh
  # default bit depths 8, 10 and 12 in one binary
  ./configure --disable-shared
  make $MAKEFLAGS
  strip src/kvazaar
  cp -f src/kvazaar "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### lame
if echo "$args" | grep -q -i -w -E 'all|lame'
then
  echo "building Lame,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  ver="$LAME_VERSION"
  echo "Using Lame version: $ver"
  wget https://sourceforge.net/projects/lame/files/lame/$ver/lame-${ver}.tar.gz
  tar xf lame-${ver}.tar.gz
  cd lame-${ver}
  ./configure --disable-shared --enable-nasm --disable-rpath --disable-gtktest
  make $MAKEFLAGS
  strip frontend/lame
  cp -f frontend/lame "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### faac
if echo "$args" | grep -q -i -w -E 'all|faac'
then
  echo "building FAAC,..."
  cd "$base_dir"
  rm -rf build
  # faac 3 lives in FreewareAdvancedAudio/faac (knik0/faac is deprecated) and is untagged master, like the Windows build; meson only
  clone_commit https://github.com/FreewareAdvancedAudio/faac build "$FAAC_COMMIT"
  cd build
  meson setup out --buildtype=release -Ddecoder=false -Dmuxer=false -Dresampler=false -Dfrontend-static=true
  # only the faac target: the always-built frontend tests (test_rf64_input) miss the dependency on the generated git_version.h
  ninja -C out frontend/faac
  strip out/frontend/faac
  cp -f out/frontend/faac "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### flac
if echo "$args" | grep -q -i -w -E 'all|flac'
then
  echo "building FLAC,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/xiph/flac build
  cd build
  git checkout $(git tag --list | sort -V | tail -1)
  ./autogen.sh
  ./configure --disable-shared --disable-rpath
  make $MAKEFLAGS
  strip src/flac/flac src/metaflac/metaflac
  cp -f src/flac/flac src/metaflac/metaflac "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### aften
if echo "$args" | grep -q -i -w -E 'all|aften'
then
  echo "building Aften,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://git.code.sf.net/p/aften/code build
  # Fix CMake >= 4.x compatibility everywhere
  find . -name CMakeLists.txt -print0 | xargs -0 sed -i -E 's/cmake_minimum_required\s*\(VERSION\s*[0-9.]+\)/cmake_minimum_required(VERSION 3.5)/Ig'
  mkdir -p build/build
  cd build/build
  cmake .. -DCMAKE_BUILD_TYPE=Release -DSHARED=OFF
  make $MAKEFLAGS
  strip aften
  cp -f aften "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### sox (sox_ng, the maintained fork; Hybrid looks for sox_ng before sox)
# TODO: build static deps?
if echo "$args" | grep -q -i -w -E 'all|sox|sox_ng'
then
  echo "building sox_ng,..."
  cd "$base_dir"
  rm -rf build
  git clone https://codeberg.org/sox_ng/sox_ng.git build
  cd build
  git checkout "$SOX_NG_COMMIT"  # same commit on Windows, Linux and macOS
  autoreconf -if
  ./configure --disable-shared
  make $MAKEFLAGS
  strip src/sox_ng
  cp -f src/sox_ng "$base_dir"
  rm -f "$base_dir/sox"
  cd "$base_dir"
  rm -rf build
fi

### delaycut
if echo "$args" | grep -q -i -w -E 'all|delaycut'
then
  echo "building DelayCut,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/Selur/delaycut build
  cd build
  git checkout $(git tag --list | sort -V | tail -1)
  qmake6
  make $MAKEFLAGS
  strip delaycut
  cp -f delaycut "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### not so fast builds ###

### BDSup2SubPlusPlus
if echo "$args" | grep -q -i -w -E 'all|bdsup2sub++|bdsup2subplusplus|bdsup2sub'
then
  echo "building BDSub2Sup++,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/Selur/BDSup2SubPlusPlus build
  cd build
  qmake6 src/bdsup2sub++.pro
  make clean
  make $MAKEFLAGS
  strip bdsup2sub++
  cp -f bdsup2sub++ "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### fdkaac
if echo "$args" | grep -q -i -w -E 'all|fdkaac|fdk-aac|aac-enc'
then
  echo "building FDKAAC,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  # libfdk-aac from upstream, static: Ubuntu's libfdk-aac2 (2.0.2-3~ubuntu5) has no SBR/PS, fdkaac then refuses HE-AAC and HE-AAC v2
  git clone https://github.com/mstorsjo/fdk-aac
  git clone --depth 1 https://github.com/nu774/fdkaac.git

  cd fdk-aac
  git checkout $(git tag --list 'v*' | sort -V | tail -1)
  autoreconf -fi
  ./configure --prefix="$PWD/.." --disable-shared --enable-static --with-pic
  make $MAKEFLAGS
  make install

  cd ../fdkaac
  autoreconf -i
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" CPPFLAGS="-I$PWD/../include" LDFLAGS="-L$PWD/../lib" LIBS="-lm" ./configure
  make $MAKEFLAGS
  strip fdkaac
  if ldd fdkaac | grep -q libfdk-aac; then
    echo "fdkaac still links a shared libfdk-aac"
    exit 1
  fi
  cp -f fdkaac "$base_dir"
  cd "$base_dir"

  cat <<EOL >fdkaac-sources.txt
https://github.com/mstorsjo/fdk-aac
$(cd build/fdk-aac && git rev-parse HEAD)

https://github.com/nu774/fdkaac
$(cd build/fdkaac && git rev-parse HEAD)
EOL
  rm -rf build
fi

### oggenc
if echo "$args" | grep -q -i -w -E 'all|oggenc'
then
  echo "building OGGEnc,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  git clone --depth 1 https://github.com/xiph/ogg
  git clone --depth 1 https://github.com/xiph/vorbis
  git clone --depth 1 https://github.com/xiph/vorbis-tools

  cd ogg
  git checkout $(git tag --list | sort -V | tail -1)
  ./autogen.sh
  ./configure --prefix="$PWD/.." --disable-shared
  make
  make install

  cd ../vorbis
  git checkout $(git tag --list | sort -V | tail -1)
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" ./configure --prefix="$PWD/.." --disable-shared
  make $MAKEFLAGS
  make install

  cd ../vorbis-tools
  git checkout $(git tag --list | sort -V | tail -1)
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" ./configure
  make $MAKEFLAGS -C share
  make $MAKEFLAGS -C oggenc

  strip oggenc/oggenc
  cp -f oggenc/oggenc "$base_dir"
  cd "$base_dir"

  cat <<EOL >oggenc-sources.txt
https://github.com/xiph/ogg
$(cd build/ogg && git rev-parse HEAD)

https://github.com/xiph/vorbis
$(cd build/vorbis && git rev-parse HEAD)

https://github.com/xiph/vorbis-tools
$(cd build/vorbis-tools && git rev-parse HEAD)
EOL
  rm -rf build
fi

### opusenc
if echo "$args" | grep -q -i -w -E 'all|opusenc'
then
  echo "building OpusEnc,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  git clone https://github.com/xiph/opus
  git clone https://github.com/xiph/libopusenc
  git clone https://github.com/xiph/opusfile
  git clone https://github.com/xiph/opus-tools

  cd opus
  git checkout "$OPUS_COMMIT"
  ./autogen.sh
  ./configure --prefix="$PWD/.." \
    --disable-shared \
    --disable-doc \
    --disable-extra-programs
  make $MAKEFLAGS
  make install

  cd ../libopusenc
  git checkout "$LIBOPUSENC_COMMIT"
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" \
  ./configure \
    --prefix="$PWD/.." \
    --disable-shared \
    --disable-doc \
    --disable-examples
  make
  make install

  cd ../opusfile
  git checkout "$OPUSFILE_COMMIT"
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" \
  ./configure \
    --prefix="$PWD/.." \
    --disable-shared \
    --disable-doc \
    --disable-examples \
    --disable-http
  make
  make install

  cd ../opus-tools
  # not the newest tag: v0.2 has no --channels, which Hybrid writes for opusUncoupled (same as HybridMacOSTools)
  git checkout "$OPUSTOOLS_COMMIT"
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../lib/pkgconfig" \
  ./configure \
    --prefix="$PWD/.." \
    --disable-shared \
    --disable-assertions
  make $MAKEFLAGS

  strip opusenc
  cp -f opusenc "$base_dir"
  cd "$base_dir"

  cat <<EOL >opusenc-sources.txt
https://github.com/xiph/opus
$(cd build/opus && git rev-parse HEAD)

https://github.com/xiph/libopusenc
$(cd build/libopusenc && git rev-parse HEAD)

https://github.com/xiph/opusfile
$(cd build/opusfile && git rev-parse HEAD)

https://github.com/xiph/opus-tools
$(cd build/opus-tools && git rev-parse HEAD)
EOL
  rm -rf build
fi

### MP4Box
if echo "$args" | grep -q -i -w -E 'all|mp4box'
then
  echo "building MP4Box,..."
  cd "$base_dir"
  rm -rf build
  clone_commit_full https://github.com/gpac/gpac build "$GPAC_COMMIT"
  cd build
  ./configure --static-bin \
    --disable-alsa \
    --disable-jack \
    --disable-pulseaudio \
    --disable-x11 \
    --disable-ssl \
    --use-faad=no \
    --use-mad=no \
    --use-xvid=no \
    --use-ffmpeg=no \
    --use-ogg=no \
    --use-vorbis=no \
    --use-theora=no \
    --use-openjpeg=no \
    --use-a52=no
  make $MAKEFLAGS || true
  strip bin/gcc/MP4Box
  cp -f bin/gcc/MP4Box "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### mp4fpsmod
if echo "$args" | grep -q -i -w -E 'all|mp4fpsmod'
then
  echo "building MP4FPSmod,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/nu774/mp4fpsmod build
  cd build
  git checkout $(git tag --list | sort -V | tail -1)
  ./bootstrap.sh
  ./configure
  make $MAKEFLAGS
  strip mp4fpsmod
  cp -f mp4fpsmod "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### vpxenc
if echo "$args" | grep -q -i -w -E 'all|vpxenc'
then
  echo "building VPXEnc,..."
  cd "$base_dir"
  rm -rf build
  clone_commit https://chromium.googlesource.com/webm/libvpx build "$LIBVPX_COMMIT"
  cd build
  ./configure \
    --disable-docs \
    --disable-unit-tests \
    --enable-vp8 \
    --enable-vp9 \
    --enable-vp9-highbitdepth \
    --enable-postproc \
    --enable-vp9-postproc \
    --enable-runtime-cpu-detect
  make $MAKEFLAGS
  strip vpxenc
  cp -f vpxenc "$base_dir"
  cd "$base_dir"

  cat <<EOL >vpxenc-sources.txt
https://chromium.googlesource.com/webm/libvpx
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### slow builds ###
if echo "$args" | grep -q -i -w -E 'all|xvid'
then
   echo "building XviD,..."
   cd "$base_dir"
   rm -rf build
   mkdir build
   cd build
   git clone --depth 1 https://github.com/m-ab-s/xvid.git
   cd xvid/xvidcore/build/generic
   ./bootstrap.sh
   # GCC 15 defaults to C23, xvid typedefs bool
   ./configure --enable-static --disable-shared CC="gcc -std=gnu17"
   make $MAKEFLAGS
   cd ../../examples
   make $MAKEFLAGS
   strip xvid_encraw
   cp -f xvid_encraw "$base_dir"
   cd "$base_dir"
   rm -rf build
fi

### rav1e
if echo "$args" | grep -q -i -w -E 'all|rav1e'
then
  echo "building rav1e,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/xiph/rav1e build
  cd build

  if [ ! -x "$HOME/.cargo/bin/cargo" ]; then
    wget -O rustup-init.sh https://sh.rustup.rs
    sh ./rustup-init.sh -y
  fi
  "$HOME/.cargo/bin/rustup" update || true

  build_nasm
  PATH="$PWD:$PATH" "$HOME/.cargo/bin/cargo" build --release
  strip target/release/rav1e
  cp -f target/release/rav1e "$base_dir"
  cd "$base_dir"
  cat <<EOL >rav1e-sources.txt
https://github.com/xiph/rav1e
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### aomenc
if echo "$args" | grep -q -i -w -E 'all|aomenc'
then
  echo "building aomenc,..."
  cd "$base_dir"
  rm -rf build
  clone_commit https://aomedia.googlesource.com/aom build "$AOM_COMMIT"
  # webmenc.cc gives every snprintf() the whole buffer size, _FORTIFY_SOURCE aborts WebM output; drop once fixed (aomedia.issues.chromium.org/issues/575506670, docs 32, 1)
  sed -i 's/snprintf(cur, total_size, /snprintf(cur, total_size - static_cast<size_t>(cur - result), /' build/common/webmenc.cc
  # --tune=vmaf: static libvmaf; Hybrid passes the model next to the program (--vmaf-model-path)
  git clone --depth 1 -b "$VMAF_VERSION" https://github.com/Netflix/vmaf build/vmaf
  meson setup build/vmaf/libvmaf/build build/vmaf/libvmaf --prefix="$base_dir/build/vmaf-install" --libdir=lib \
    --buildtype=release --default-library=static -Denable_tests=false -Denable_docs=false -Dbuilt_in_models=false
  ninja -C build/vmaf/libvmaf/build install
  mkdir -p build/build-aom
  cd build/build-aom
  PKG_CONFIG_PATH="$base_dir/build/vmaf-install/lib/pkgconfig" cmake .. -DCMAKE_BUILD_TYPE=Release -DCONFIG_SHARED=0 -DCONFIG_TUNE_VMAF=1
  make $MAKEFLAGS aomenc
  strip aomenc
  cp -f aomenc "$base_dir"
  cp -f ../vmaf/model/vmaf_v0.6.1.json "$base_dir"
  cd "$base_dir"
  cat <<EOL >aomenc-sources.txt
https://aomedia.googlesource.com/aom
$(cd build && git rev-parse HEAD)
https://github.com/Netflix/vmaf
$VMAF_VERSION
EOL
  rm -rf build
fi

### vvencapp
if echo "$args" | grep -q -i -w -E 'all|vvenc'
then
  echo "building vvencapp,..."
  cd "$base_dir"
  rm -rf build
  # master, not a release tag: 1.14.0 rejects --refreshtype idr_no_radl (docs 51)
  clone_commit https://github.com/fraunhoferhhi/vvenc.git build "$VVENC_COMMIT"
  cd build
  cmake -S . -B build-vvenc -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DVVENC_ENABLE_LINK_TIME_OPT=ON
  cmake --build build-vvenc --target vvencapp -j"$(nproc)"
  strip bin/release-static/vvencapp 2>/dev/null || true
  cp -f "$(find . -name vvencapp -type f -perm -u+x | head -n1)" "$base_dir/vvencapp"
  cd "$base_dir"
  cat <<EOL >vvencapp-sources.txt
https://github.com/fraunhoferhhi/vvenc
$(cd build && git rev-parse HEAD)
EOL
  rm -rf build
fi

### mediainfo
if echo "$args" | grep -q -i -w -E 'all|mediainfo'
then
  echo "building mediainfo,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  ver=$(wget -q -O - "https://mediaarea.net/en/MediaInfo/Download/Source" | \
    grep -o 'MediaInfo_CLI_.*_GNU_FromSource\.tar\.xz' | \
    sed 's,MediaInfo_CLI_,,; s,_GNU_FromSource\.tar\.xz,,')
  wget https://mediaarea.net/download/binary/mediainfo/$ver/MediaInfo_CLI_${ver}_GNU_FromSource.tar.xz
  tar xf MediaInfo_CLI_${ver}_GNU_FromSource.tar.xz
  cd MediaInfo_CLI_GNU_FromSource
  ./CLI_Compile.sh
  strip MediaInfo/Project/GNU/CLI/mediainfo
  cp -f MediaInfo/Project/GNU/CLI/mediainfo "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### x265
if echo "$args" | grep -q -i -w -E 'all|x265'
then
  echo "building x265,..."
  cd "$base_dir"
  rm -rf x265
  # full clone: Version.cmake reads the last release tag and the distance to it
  git clone -q https://github.com/Multicorewareinc/x265.git x265
  git -C x265 checkout -q "$X265_COMMIT"
  x265_cstdint_fix x265
  mv x265 build

  mkdir -p build/build-x265
  cd build/build-x265

  build_nasm

  mkdir 8bit 10bit 12bit
  cd 12bit
  cmake ../../source \
    -DNASM_EXECUTABLE=../nasm \
    -DEXPORT_C_API=OFF \
    -DHIGH_BIT_DEPTH=ON \
    -DENABLE_SHARED=OFF \
    -DENABLE_HDR10_PLUS=ON \
    -DENABLE_CLI=OFF \
    -DMAIN12=ON
  make $MAKEFLAGS

  cd ../10bit
  cmake ../../source \
    -DNASM_EXECUTABLE=../nasm \
    -DEXPORT_C_API=OFF \
    -DHIGH_BIT_DEPTH=ON \
    -DENABLE_SHARED=OFF \
    -DENABLE_HDR10_PLUS=ON \
    -DENABLE_CLI=OFF
  make $MAKEFLAGS

  cd ../8bit
  cp ../10bit/libx265.a libx265_main10.a
  cp ../12bit/libx265.a libx265_main12.a
  cmake ../../source \
    -DNASM_EXECUTABLE=../nasm \
    -DENABLE_SHARED=OFF \
    -DENABLE_HDR10_PLUS=ON \
    -DEXTRA_LIB="x265_main10.a;x265_main12.a;-ldl" \
    -DEXTRA_LINK_FLAGS="-L. -s" \
    -DLINKED_10BIT=ON \
    -DLINKED_12BIT=ON
  make $MAKEFLAGS
  cp -f x265 "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

### d2vwitch
if echo "$args" | grep -q -i -w -E 'all|d2vwitch'
then
  echo "building d2vwitch,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build

  top="$PWD"
  export PATH="$top:$PATH"
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig"

  # Selur/D2VWitch version 6: Qt 6, FFmpeg >= 7, VapourSynth API 4 (only VapourSynth4.h is needed), meson only. Its command line does not create a
  # QApplication, so it runs without a display and without a Qt platform plugin (the Qt5 based dubhater/D2VWitch needed one).
  git clone --depth 1 https://github.com/Selur/D2VWitch
  clone_ffmpeg FFmpeg
  git clone --depth 1 --branch R82 https://github.com/vapoursynth/vapoursynth

  build_nasm

  cd FFmpeg
  ./configure --prefix="$top/libs" \
    --enable-gpl \
    --enable-version3 \
    --disable-encoders \
    --disable-muxers \
    --disable-outdevs \
    --disable-programs \
    --disable-doc \
    --disable-debug \
    --disable-xlib \
    --disable-sdl2 \
    --extra-cflags="-ffunction-sections -fdata-sections"
  make $MAKEFLAGS
  make install

  cd ../D2VWitch
  LDFLAGS="-Wl,--gc-sections" meson setup build -Dvapoursynth_includedir="$top/vapoursynth/include"
  ninja -C build
  strip build/d2vwitch
  cp -f build/d2vwitch "$base_dir"
  cd "$base_dir"

  cat <<EOL >d2vwitch-sources.txt
https://github.com/Selur/D2VWitch
$(cd build/D2VWitch && git rev-parse HEAD)

https://github.com/FFmpeg/FFmpeg
$(cd build/FFmpeg && git rev-parse HEAD)

https://github.com/vapoursynth/vapoursynth
$(cd build/vapoursynth && git rev-parse HEAD)
EOL
  cd "$base_dir"
  rm -rf build
fi

### x264
if echo "$args" | grep -q -i -w -E 'all|x264'
then
  echo "building x264,..."
  cd "$base_dir"
  rm -rf build
  mkdir build
  cd build
  top="$PWD"
  export PATH="$top:$PATH"
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig"

  # full history: x264's version.sh counts the commits for the build number (0.165.3223)
  git clone https://code.videolan.org/videolan/x264.git
  # l-smash upstream was emptied (master and dev hold one commit 'empty', HEAD is gh-pages): fetch the last source commit by
  # its SHA; should GitHub stop serving it, the fork vimeo/l-smash still has the sources
  LSMASH_COMMIT=18a9ed25c7ff79a7f4f4bf850c345c72179b8998
  mkdir l-smash
  (cd l-smash && git init -q && git remote add origin https://github.com/l-smash/l-smash \
    && git fetch -q --depth 1 origin "$LSMASH_COMMIT" && git checkout -q FETCH_HEAD)
  git clone --depth 1 https://github.com/FFMS/ffms2
  clone_ffmpeg FFmpeg

  build_nasm

  cd FFmpeg
  ./configure --prefix="$top/libs" \
    --enable-gpl \
    --enable-version3 \
    --disable-encoders \
    --disable-muxers \
    --disable-outdevs \
    --disable-programs \
    --disable-doc \
    --disable-debug \
    --disable-xlib \
    --disable-sdl2 \
    --extra-cflags="-ffunction-sections -fdata-sections"
  make $MAKEFLAGS
  make install

  cd ../ffms2
  mkdir -p src/config
  autoreconf -if
  ./configure --prefix="$top/libs" --disable-shared
  make $MAKEFLAGS
  make install

  cd ../l-smash
  ./configure --prefix="$top/libs" --extra-cflags="-O2"
  make $MAKEFLAGS lib
  make install-lib

  cd ../x264
  ./configure --enable-strip --disable-gpac --extra-ldflags="$(pkg-config --static --libs ffms2) -Wl,--gc-sections"
  make $MAKEFLAGS
  cp -f x264 "$base_dir"
  
  # Create sources file properly
  cd "$base_dir"
  cat <<EOL >x264-sources.txt
https://code.videolan.org/videolan/x264.git
$(cd build/x264 && git rev-parse HEAD)

https://github.com/l-smash/l-smash
$(cd build/l-smash && git rev-parse HEAD)

https://github.com/FFMS/ffms2
$(cd build/ffms2 && git rev-parse HEAD)

https://github.com/FFmpeg/FFmpeg
$(cd build/FFmpeg && git rev-parse HEAD)
EOL
  rm -rf build
fi

### mkvtoolnix
if echo "$args" | grep -q -i -w -E 'all|mkvmerge|mkvextract|mkvinfo|mkvtoolnix'
then
  echo "building MKVToolnix,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://codeberg.org/mbunkus/mkvtoolnix.git build
  cd build
  git checkout $(git tag --list | sort -V | tail -1)
  git submodule init
  git submodule update
  #export CXX=g++-7
  ./autogen.sh
  ./configure --disable-qt --enable-appimage
  rake $MAKEFLAGS
  strip src/{mkvextract,mkvinfo,mkvmerge}
  cp -f src/{mkvextract,mkvinfo,mkvmerge} "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

## SVT HEVC
if echo "$args" | grep -q -i -w -E 'all|svthevc'
then
  echo "building SVT-HEVC,..."
  cd "$base_dir"
  rm -rf build
  git clone --depth 1 https://github.com/OpenVisualCloud/SVT-HEVC.git build
  mkdir -p build/build
  cd build/build
  cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
  make $MAKEFLAGS
  echo "$PWD"
  strip ../Bin/Release/SvtHevcEncApp
  cp -f ../Bin/Release/SvtHevcEncApp "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

## SVT-AV1
if echo "$args" | grep -q -i -w -E 'all|svtav1'
then
  echo "building SVT-AV1,..."
  cd "$base_dir"
  rm -rf build
  clone_commit https://github.com/AOMediaCodec/SVT-AV1 build "$SVTAV1_COMMIT"
  mkdir -p build/build
  cd build/build
  cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
  make $MAKEFLAGS
  echo "$PWD"
  strip ../Bin/Release/SvtAv1EncApp
  cp -f ../Bin/Release/SvtAv1EncApp "$base_dir"
  cd "$base_dir"
  rm -rf build
fi

## SVT-AV1-HDR (juliobbv-p fork of SVT-AV1, 4.3.2, installed as SvtAv1EncApp-HDR; Hybrid docs 97)
if echo "$args" | grep -q -i -w -E 'all|svtav1hdr'
then
  echo "building SVT-AV1-HDR,..."
  SVTAV1HDR_COMMIT=d0b7bb6092628e8c3f2f13cf2abe485ec77c6cb4
  LIBDOVI_TAG=libdovi-3.4.0
  LIBHDR10PLUS_TAG=libhdr10plus-2.1.5
  cd "$base_dir"
  rm -rf build
  mkdir -p build
  cd build
  top="$PWD"
  if [ ! -x "$HOME/.cargo/bin/cargo" ]; then
    wget -O rustup-init.sh https://sh.rustup.rs
    sh ./rustup-init.sh -y
  fi
  "$HOME/.cargo/bin/rustup" update || true
  export PATH="$HOME/.cargo/bin:$PATH"
  # cargo-c builds libdovi and hdr10plus-rs as static C libraries; vendored OpenSSL, so no libssl-dev
  cargo cinstall --version >/dev/null 2>&1 || cargo install cargo-c --locked --features vendored-openssl || exit 1
  git clone --depth 1 -b "$LIBDOVI_TAG" https://github.com/quietvoid/dovi_tool dovi_tool
  git clone --depth 1 -b "$LIBHDR10PLUS_TAG" https://github.com/quietvoid/hdr10plus_tool hdr10plus_tool
  (cd dovi_tool/dolby_vision && cargo cinstall --release --library-type=staticlib --prefix="$top/prefix" --libdir=lib) || exit 1
  (cd hdr10plus_tool/hdr10plus && cargo cinstall --release --library-type=staticlib --prefix="$top/prefix" --libdir=lib) || exit 1
  git init -q svt
  git -C svt fetch -q --depth 1 https://github.com/juliobbv-p/SVT-AV1-HDR.git "$SVTAV1HDR_COMMIT"
  git -C svt checkout -q FETCH_HEAD
  # both Rust libraries carry their own copy of the Rust std (same toolchain): allow the duplicate symbols;
  # no EXT_LIB_STATIC, it would force the system libraries of the Rust libraries (gcc_s) static as well;
  # --gc-sections drops the unused process code of the Rust std (pidfd_spawnp: GLIBC_2.39 on the 24.04 build)
  PKG_CONFIG_PATH="$top/prefix/lib/pkgconfig" cmake -S svt -B svt/build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DLIBDOVI_FOUND=1 -DLIBHDR10PLUS_RS_FOUND=1 \
    -DCMAKE_EXE_LINKER_FLAGS="-L$top/prefix/lib -Wl,--allow-multiple-definition -Wl,--gc-sections"
  make -C svt/build $MAKEFLAGS SvtAv1EncApp || exit 1
  strip svt/Bin/Release/SvtAv1EncApp
  cp -f svt/Bin/Release/SvtAv1EncApp "$base_dir/SvtAv1EncApp-HDR"
  cd "$base_dir"
  cat <<EOL >SvtAv1EncApp-HDR-sources.txt
https://github.com/juliobbv-p/SVT-AV1-HDR $SVTAV1HDR_COMMIT
https://github.com/quietvoid/dovi_tool $LIBDOVI_TAG
https://github.com/quietvoid/hdr10plus_tool $LIBHDR10PLUS_TAG
EOL
  rm -rf build
fi

### ffmpeg
if echo "$args" | grep -q -i -w -E 'all|ffmpeg'; then
  echo "building FFmpeg,..."
  cd "$base_dir"
  rm -rf build
  mkdir -p build
  cd build

  top="$PWD"
  export PATH="$top:$PATH"
  export PKG_CONFIG_PATH="$LIBS/lib/pkgconfig:$PKG_CONFIG_PATH"

  # Clone sources
  clone_ffmpeg ffmpeg-src
  git clone --depth 1 https://github.com/fribidi/fribidi
  git clone --depth 1 https://github.com/harfbuzz/harfbuzz
  cd harfbuzz
  git fetch --depth 1 origin 30485ee8c3d43c553afb9d78b9924cb71c8d2f19
  git checkout 30485ee8c3d43c553afb9d78b9924cb71c8d2f19
  cd ..
  git clone --depth 1 https://github.com/ultravideo/kvazaar
  git clone --depth 1 https://github.com/libass/libass
  git clone --depth 1 https://code.videolan.org/videolan/libbluray.git
  git clone --depth 1 https://code.videolan.org/videolan/libdvdread.git
  git clone --depth 1 https://code.videolan.org/videolan/libdvdnav.git
  git clone --depth 1 https://github.com/xiph/ogg
  git clone --depth 1 https://github.com/xiph/vorbis
  git clone --depth 1 https://github.com/xiph/theora
  git clone --depth 1 https://github.com/xiph/flac
  git clone --depth 1 https://github.com/georgmartius/vid.stab.git
  git clone --depth 1 https://code.videolan.org/videolan/dav1d.git
  git clone --depth 1 --recurse-submodules https://github.com/sekrit-twc/zimg
  git clone --depth 1 https://chromium.googlesource.com/webm/libvpx
  git clone --depth 1 https://chromium.googlesource.com/webm/libwebp
  git clone --depth 1 https://code.videolan.org/videolan/x264.git
  git clone --depth 1 -b n12.2.72.0 https://github.com/FFmpeg/nv-codec-headers
  git clone --depth 1 https://git.code.sf.net/p/opencore-amr/code opencore-amr
  git clone --depth 1 https://git.code.sf.net/p/opencore-amr/vo-amrwbenc
  git clone --depth 1 https://github.com/xiph/opus
  git clone --depth 1 https://github.com/xiph/libopusenc
  git clone --depth 1 https://github.com/xiph/opusfile
  # soxr: high quality resampler (aresample=resampler=soxr); Hybrid moves resampling from sox to ffmpeg when ffmpeg has it
  git clone --depth 1 https://git.code.sf.net/p/soxr/code soxr
  svn checkout https://svn.code.sf.net/p/lame/svn/trunk/lame
  git clone --depth 1 https://github.com/Multicorewareinc/x265.git x265
  x265_cstdint_fix x265

  # Build tools
  build_nasm

  # --- FFmpeg Dependencies ---

  # Fribidi (Meson)
  old_mkflags="$MAKEFLAGS"; MAKEFLAGS="-j1"
  build_ffdep fribidi meson "-Ddocs=false -Dlibdir=lib -Ddefault_library=static"
  MAKEFLAGS="$old_mkflags"

  # Harfbuzz (Autotools)
  build_ffdep harfbuzz autotools "--with-glib=no --disable-shared"

  # libbluray (Meson)
  cd libbluray && git submodule init && git submodule update && cd ..
  build_ffdep libbluray meson "-Dbdj_jar=disabled -Denable_docs=false -Dlibdir=lib -Ddefault_library=static"

  # libdvdread (Meson, no autotools upstream) - needed by libdvdnav and ffmpeg's dvdvideo demuxer; -Dlibdir=lib keeps dvdread.pc visible to PKG_CONFIG_PATH below instead of Meson's Debian-multiarch libdir, which would make pkg-config silently fall back to the system package.
  build_ffdep libdvdread meson "-Ddefault_library=static -Dlibdir=lib -Dlibdvdcss=disabled -Denable_docs=false"
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig:$PKG_CONFIG_PATH"

  # libdvdnav (Meson, no autotools upstream) - needs libdvdread's dvdread.pc via PKG_CONFIG_PATH
  build_ffdep libdvdnav meson "-Ddefault_library=static -Dlibdir=lib -Denable_docs=false -Denable_examples=false"

  # kvazaar (Autotools)
  build_ffdep kvazaar autotools "--disable-shared"

  # libass (Autotools)
  build_ffdep libass autotools "--disable-shared"

  # Ogg (Autotools)
  build_ffdep ogg autotools "--disable-shared"

  # FLAC (Autotools)
  build_ffdep flac autotools "--disable-shared"

  # Vorbis (Autotools)
  build_ffdep vorbis autotools "--disable-shared"

  # Theora (Autotools)
  build_ffdep theora autotools "--disable-shared"

  # dav1d (Meson, static) - AV1 software decoder for ffmpeg (libdav1d); ffmpeg's own av1 decoder only works with hardware acceleration
  build_ffdep dav1d meson "-Ddefault_library=static -Dlibdir=lib -Denable_tools=false -Denable_tests=false"

  # vid.stab (CMake, static, OpenMP) - vidstabdetect/vidstabtransform for Hybrid's vidstab; libdir=lib keeps vidstab.pc in PKG_CONFIG_PATH
  build_ffdep vid.stab cmake "-DBUILD_SHARED_LIBS=OFF -DUSE_OMP=ON -DCMAKE_INSTALL_LIBDIR=lib"

  # zimg (Autotools, static) - zscale for Hybrid's useFFToneMap (needs zscale and tonemap)
  build_ffdep zimg autotools "--disable-shared"

  # soxr (CMake, static, no OpenMP so the static ffmpeg needs no libgomp); its CMakeLists asks for CMake 3.1, CMake 4 needs the policy floor
  build_ffdep soxr cmake "-DBUILD_SHARED_LIBS=OFF -DWITH_OPENMP=OFF -DBUILD_TESTS=OFF -DWITH_LSR_BINDINGS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_POLICY_VERSION_MINIMUM=3.5"

  # --- Opus (Autotools) ---
  cd opus
  git fetch --tags
  opus_ver=$(git describe --tags --abbrev=0 2>/dev/null || git rev-parse --short HEAD)
  ./autogen.sh
  ./configure --prefix="$PWD/.." --disable-shared --disable-doc --disable-extra-programs
  make $MAKEFLAGS
  make install

  # Update opus.pc Version dynamisch
  pc_file="../libs/lib/pkgconfig/opus.pc"
  if [ -f "$pc_file" ]; then
      sed -i "s/^Version: .*/Version: $opus_ver/" "$pc_file"
  fi

  # Export PKG_CONFIG_PATH damit libopusenc opus findet
  export PKG_CONFIG_PATH="$PWD/../libs/lib/pkgconfig:$PKG_CONFIG_PATH"
  echo "opus version found by pkg-config: $(pkg-config --modversion opus)"

  cd ../libopusenc
  ./autogen.sh
  PKG_CONFIG_PATH="$PWD/../libs/lib/pkgconfig" \
  ./configure --prefix="$PWD/.." --disable-shared --disable-doc --disable-examples CFLAGS=-fPIC
  make $MAKEFLAGS
  make install

  # libwebp (Autotools)
  cd "$top/libwebp" || exit 1  # kein extra /build

  # Configure mit lokalem Prefix
  ./autogen.sh
  ./configure --prefix="$top/libs" --disable-shared
  make $MAKEFLAGS
  make install

  # Sicherstellen, dass pkg-config libwebp findet
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig:$PKG_CONFIG_PATH"

  # Back to the build folder
  cd "$top" || exit 1


  # libvpx (Autotools)
  build_ffdep libvpx autotools "--enable-vp9-highbitdepth --disable-unit-tests --disable-examples --disable-tools --disable-docs"

  # LAME (Autotools)
  build_ffdep lame autotools "--disable-gtktest --disable-decoder --disable-frontend"

  # opencore-amr (Autotools)
  build_ffdep opencore-amr autotools ""

  # vo-amrwbenc (Autotools)
  build_ffdep vo-amrwbenc autotools ""

  # --- x264 build ---
  cd "$top/x264"

  # Configure mit lokalem Prefix, statisch, keine CLI
  ./configure \
    --prefix="$top/libs" \
    --enable-static \
    --disable-shared \
    --disable-cli \
    --disable-swscale \
    --disable-lavf \
    --disable-ffms \
    --disable-gpac \
    --disable-lsmash

  make $MAKEFLAGS
  make install  # erzeugt auch die x264.pc in $top/libs/lib/pkgconfig

  # PKG_CONFIG_PATH updaten, damit FFmpeg x264 findet
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig:$PKG_CONFIG_PATH"

  # Optional: check that pkg-config finds x264
  echo "x264 version found by pkg-config: $(pkg-config --modversion x264 2>/dev/null || echo 'not found')"

    # --- x265 build ---
  cd "$top/x265/build/linux"

  # Multilib-Build (8/10/12bit in einem Rutsch)
  MAKEFLAGS="$MAKEFLAGS" ./multilib.sh

  # Merge the libraries (libx265_main, libx265_main10, libx265_main12 -> libx265.a)
  cd 8bit
  ar -M <<EOF
CREATE libx265.a
ADDLIB libx265.a
ADDLIB ../10bit/libx265.a
ADDLIB ../12bit/libx265.a
SAVE
END
EOF

  # Installieren nach $top/libs
  cp -f libx265.a "$top/libs/lib"
  cp -f "$top/x265/source/x265.h" "$top/x265/build/linux/8bit/x265_config.h" "$top/libs/include"

  # pkg-config-Datei erzeugen
  mkdir -p "$top/libs/lib/pkgconfig"

  # Version robust ermitteln
  x265_version=$(grep -Po '(?<=set$X265_VERSION ).*' "$top/x265/source/CMakeLists.txt" 2>/dev/null | tr -d ')')
  if [ -z "$x265_version" ]; then
      # Fallback: aus x265.h
      x265_version=$(grep -Po '(?<=#define X265_BUILD\s)[0-9]+' "$top/x265/source/x265.h" 2>/dev/null || echo "unknown")
  fi

  cat <<EOF >"$top/libs/lib/pkgconfig/x265.pc"
prefix=$top/libs
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: x265
Description: H.265/HEVC video encoder (8bit/10bit/12bit combined)
Version: $x265_version
Libs: -L\${libdir} -lx265 -lstdc++ -lm -lrt -ldl -lnuma
Cflags: -I\${includedir}
EOF

  # PKG_CONFIG_PATH updaten
  export PKG_CONFIG_PATH="$top/libs/lib/pkgconfig:$PKG_CONFIG_PATH"

  # Test, ob pkg-config x265 findet
  echo "x265 version found by pkg-config: \$(pkg-config --modversion x265 2>/dev/null || echo 'not found')"

  # nv-codec-headers — install into local libs tree (generates ffnvcodec.pc for pkg-config)
  cd "$top/nv-codec-headers"
  make PREFIX="$top/libs" install
  cd "$top"

  # Always enable NVENC/NVDEC — loaded via dlopen at runtime, no GPU needed at build time
  nvflags="--enable-ffnvcodec --enable-nvdec --enable-nvenc --enable-cuvid"
  extra_ldflags=""

  # FFmpeg build
  cd "$top/ffmpeg-src"
  ./configure \
    --disable-debug \
    --pkg-config-flags="--static" \
    --extra-cflags="-O3 -ffunction-sections -fdata-sections -I$top/libs/include" \
    --extra-ldflags="-Wl,--gc-sections -pthread -L$top/libs/lib" \
    --ld="g++" \
    --enable-gpl \
    --enable-version3 \
    --enable-sdl2 \
    --disable-ffprobe \
    --disable-doc \
    $nvflags \
    --enable-libass \
    --enable-libbluray \
    --enable-libdav1d \
    --enable-libdvdread \
    --enable-libdvdnav \
    --enable-libfontconfig \
    --enable-libfreetype \
    --enable-libfribidi \
    --enable-libmp3lame \
    --enable-libopencore-amrnb \
    --enable-libopencore-amrwb \
    --enable-libopus \
    --enable-libsoxr \
    --enable-libtheora \
    --enable-libvidstab \
    --enable-libvo-amrwbenc \
    --enable-libvorbis \
    --enable-libvpx \
    --enable-libwebp \
    --enable-libx264 \
    --enable-libx265 \
    --enable-libzimg \
    --enable-libxcb \
    --enable-libxcb-shm \
    --enable-libxcb-xfixes \
    --enable-libxcb-shape \
    --enable-vaapi \
    --enable-vdpau \
    --enable-openal \
    --enable-libpulse \
    --disable-libjack
  make $MAKEFLAGS
  cp ffmpeg "$base_dir"
  cp ffplay "$base_dir"

  # Versions-Log
  cd "$base_dir"
  cat <<EOL >ffmpeg-sources.txt
https://github.com/FFmpeg/FFmpeg
$(cd build/ffmpeg-src && git rev-parse HEAD)

https://github.com/fribidi/fribidi
$(cd build/fribidi && git rev-parse HEAD)

https://github.com/harfbuzz/harfbuzz
$(cd build/harfbuzz && git rev-parse HEAD)

https://github.com/libass/libass
$(cd build/libass && git rev-parse HEAD)

https://code.videolan.org/videolan/libbluray.git
$(cd build/libbluray && git rev-parse HEAD)

https://code.videolan.org/videolan/libdvdread.git
$(cd build/libdvdread && git rev-parse HEAD)

https://code.videolan.org/videolan/libdvdnav.git
$(cd build/libdvdnav && git rev-parse HEAD)

libsdl2-dev (apt): $(dpkg -s libsdl2-dev 2>/dev/null | grep '^Version:' | cut -d' ' -f2)

https://github.com/xiph/ogg
$(cd build/ogg && git rev-parse HEAD)

https://github.com/xiph/vorbis
$(cd build/vorbis && git rev-parse HEAD)

https://github.com/xiph/theora
$(cd build/theora && git rev-parse HEAD)

https://code.videolan.org/videolan/dav1d.git
$(cd build/dav1d && git rev-parse HEAD)

https://github.com/georgmartius/vid.stab
$(cd build/vid.stab && git rev-parse HEAD)

https://github.com/sekrit-twc/zimg
$(cd build/zimg && git rev-parse HEAD)

https://github.com/xiph/flac
$(cd build/flac && git rev-parse HEAD)

https://chromium.googlesource.com/webm/libvpx
$(cd build/libvpx && git rev-parse HEAD)

https://chromium.googlesource.com/webm/libwebp
$(cd build/libwebp && git rev-parse HEAD)

https://code.videolan.org/videolan/x264.git
$(cd build/x264 && git rev-parse HEAD)

https://github.com/FFmpeg/nv-codec-headers
$(cd build/nv-codec-headers && git rev-parse HEAD)

opencore-amr: https://git.code.sf.net/p/opencore-amr/code
$(cd build/opencore-amr && git rev-parse HEAD)

https://git.code.sf.net/p/opencore-amr/vo-amrwbenc
$(cd build/vo-amrwbenc && git rev-parse HEAD)

git clone --depth 1 https://github.com/xiph/opus
$(cd build/opus && git rev-parse HEAD)

https://github.com/xiph/libopusenc
$(cd build/libopusenc && git rev-parse HEAD)

https://github.com/xiph/opusfile
$(cd build/opusfile && git rev-parse HEAD)

https://git.code.sf.net/p/soxr/code
$(cd build/soxr && git rev-parse HEAD)

https://svn.code.sf.net/p/lame/svn/trunk/lame
revision $(cd build/lame && svn info | grep '^Revision:' | cut -d' ' -f2)

https://github.com/Multicorewareinc/x265
$(cd build/x265 && git rev-parse HEAD)
EOL
  cd "$base_dir"
  rm -rf build

  exit 0
fi

