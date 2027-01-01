#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Build native ZONOS3-Mini C++/ggml bridge libraries for ReaderQ mobile targets.
# Targets:
#   android     -> flutter_app/packages/readerq_ffi/android/src/main/jniLibs/arm64-v8a/libzonos3_bridge.so
#   ios         -> flutter_app/packages/readerq_ffi/ios/Frameworks/libzonos3_bridge_ios.a
#   ios-sim     -> flutter_app/packages/readerq_ffi/ios/Frameworks/libzonos3_bridge_iossim.a
#   macos-test  -> flutter_app/native/zonos3_bridge/build-macos/libzonos3_bridge.dylib
#   all-mobile  -> android + ios + ios-sim
# ==============================================================================

PINNED_COMMIT="9d9dfaae33f8b8303f22966e7b047fb976f261b2"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FLUTTER_APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
UPSTREAM_DIR="$FLUTTER_APP_DIR/third_party/zonos3_upstream"
BRIDGE_SRC_DIR="$FLUTTER_APP_DIR/native/zonos3_bridge"
ANDROID_OUT_DIR="$FLUTTER_APP_DIR/packages/readerq_ffi/android/src/main/jniLibs/arm64-v8a"
IOS_FW_DIR="$FLUTTER_APP_DIR/packages/readerq_ffi/ios/Frameworks"
NCPU="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"

ensure_upstream() {
  if [[ ! -d "$UPSTREAM_DIR/.git" ]]; then
    mkdir -p "$(dirname "$UPSTREAM_DIR")"
    echo "==> Cloning Zyphra/ZONOS3-Mini..."
    git clone --depth 1 https://github.com/Zyphra/ZONOS3-Mini.git "$UPSTREAM_DIR"
  fi
  local cur_sha
  cur_sha="$(git -C "$UPSTREAM_DIR" rev-parse HEAD)"
  if [[ "$cur_sha" != "$PINNED_COMMIT" ]]; then
    echo "==> Note: upstream HEAD is $cur_sha (pinned $PINNED_COMMIT)"
  fi
  if [[ ! -f "$UPSTREAM_DIR/servers/ggml/ggml/CMakeLists.txt" ]]; then
    echo "==> Initializing ggml submodule..."
    git -C "$UPSTREAM_DIR" submodule update --init --depth 1 servers/ggml/ggml
  fi
  # Ensure iOS 15.0 compatibility: avoid ACCELERATE_NEW_LAPACK (iOS 16.4+ only) on iOS targets.
  local zac_cpp="$UPSTREAM_DIR/servers/ggml/src/zac.cpp"
  if [[ -f "$zac_cpp" ]] && grep -q '^#define ACCELERATE_NEW_LAPACK$' "$zac_cpp"; then
    python3 - "$zac_cpp" <<'PY'
import sys
p = sys.argv[1]
txt = open(p, "r", encoding="utf-8").read()
old = "#define ACCELERATE_NEW_LAPACK\n#include <Accelerate/Accelerate.h>"
new = "#include <TargetConditionals.h>\n#if !TARGET_OS_IPHONE\n#define ACCELERATE_NEW_LAPACK\n#endif\n#include <Accelerate/Accelerate.h>"
if old in txt:
    open(p, "w", encoding="utf-8").write(txt.replace(old, new, 1))
    print("  ✓ Patched zac.cpp for iOS 15.0 Accelerate compatibility")
PY
  fi
}

resolve_ndk() {
  local sdk_root="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  local ndk_home=""
  if [[ -d "$sdk_root/ndk/27.0.12077973" ]]; then
    ndk_home="$sdk_root/ndk/27.0.12077973"
  elif [[ -n "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_NDK_HOME:-}" ]]; then
    ndk_home="$ANDROID_NDK_HOME"
  elif [[ -d "$sdk_root/ndk" ]]; then
    ndk_home="$(ls -1d "$sdk_root/ndk/"* | sort | tail -n 1)"
  fi
  [[ -d "$ndk_home" ]] || { echo "ERROR: Android NDK not found" >&2; exit 1; }
  echo "$ndk_home"
}

merge_ios_archives() {
  local build_dir="$1"
  local out_archive="$2"
  mkdir -p "$(dirname "$out_archive")"
  local libs=()
  while IFS= read -r -d '' f; do
    libs+=("$f")
  done < <(find "$build_dir" -name '*.a' \
    ! -name 'libzonos3_bridge_ios*.a' \
    -print0 | sort -z)
  if [[ ${#libs[@]} -eq 0 ]]; then
    echo "ERROR: No static archives found in $build_dir" >&2
    exit 1
  fi
  echo "==> Merging ${#libs[@]} archives -> $out_archive"
  libtool -static -o "$out_archive" "${libs[@]}"
  echo "  ✓ $(basename "$out_archive"): $(du -h "$out_archive" | awk '{print $1}')"
}

build_android() {
  ensure_upstream
  local ndk_home
  ndk_home="$(resolve_ndk)"
  local build_dir="$BRIDGE_SRC_DIR/build-android-arm64"
  echo "==> Building ZONOS3-Mini bridge for Android arm64-v8a (NDK: $ndk_home)..."
  local cmake_gen_args=()
  if command -v ninja >/dev/null 2>&1; then
    cmake_gen_args=(-G Ninja)
  fi
  cmake -S "$BRIDGE_SRC_DIR" -B "$build_dir" "${cmake_gen_args[@]}" \
    -DCMAKE_TOOLCHAIN_FILE="$ndk_home/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI=arm64-v8a \
    -DANDROID_PLATFORM=android-26 \
    -DANDROID_STL=c++_static \
    -DCMAKE_BUILD_TYPE=Release \
    -DZONOS3_UPSTREAM_DIR="$UPSTREAM_DIR" \
    -DZONOS3_BRIDGE_SHARED=ON \
    -DGGML_OPENMP=OFF \
    -DGGML_NATIVE=OFF \
    -DGGML_LLAMAFILE=OFF \
    -DGGML_CPU_KLEIDIAI=OFF
  cmake --build "$build_dir" --target zonos3_bridge -j "$NCPU"

  mkdir -p "$ANDROID_OUT_DIR"
  local src_so="$build_dir/libzonos3_bridge.so"
  local dst_so="$ANDROID_OUT_DIR/libzonos3_bridge.so"
  local prebuilt_dir
  prebuilt_dir="$(ls -1d "$ndk_home"/toolchains/llvm/prebuilt/* 2>/dev/null | head -n 1 || true)"
  local strip_bin="${prebuilt_dir:+$prebuilt_dir/bin/llvm-strip}"
  local readelf_bin="${prebuilt_dir:+$prebuilt_dir/bin/llvm-readelf}"
  cp "$src_so" "$dst_so"
  if [[ -n "$strip_bin" && -x "$strip_bin" ]]; then
    "$strip_bin" --strip-unneeded "$dst_so"
  fi
  echo "  ✓ $dst_so ($(du -h "$dst_so" | awk '{print $1}'))"
  if [[ -n "$readelf_bin" && -x "$readelf_bin" ]]; then
    echo "==> Verifying 16 KB ELF LOAD alignment..."
    "$readelf_bin" -l "$dst_so" | awk '/LOAD/{print "  LOAD align=" $NF}'
  fi
}

build_ios() {
  ensure_upstream
  local build_dir="$BRIDGE_SRC_DIR/build-ios-arm64"
  echo "==> Building ZONOS3-Mini bridge for iOS device arm64 (Metal embedded + Accelerate)..."
  cmake -S "$BRIDGE_SRC_DIR" -B "$build_dir" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
    -DCMAKE_OSX_SYSROOT=iphoneos \
    -DCMAKE_BUILD_TYPE=Release \
    -DZONOS3_UPSTREAM_DIR="$UPSTREAM_DIR" \
    -DZONOS3_BRIDGE_SHARED=OFF \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_BLAS=OFF \
    -DGGML_ACCELERATE=ON \
    -DGGML_OPENMP=OFF \
    -DGGML_NATIVE=OFF \
    -DGGML_LLAMAFILE=OFF \
    -DGGML_CPU_KLEIDIAI=OFF
  cmake --build "$build_dir" --target zonos3_bridge -j "$NCPU"
  merge_ios_archives "$build_dir" "$IOS_FW_DIR/libzonos3_bridge_ios.a"
}

build_ios_sim() {
  ensure_upstream
  local build_dir="$BRIDGE_SRC_DIR/build-ios-sim-arm64"
  echo "==> Building ZONOS3-Mini bridge for iOS Simulator arm64 (CPU + Accelerate)..."
  cmake -S "$BRIDGE_SRC_DIR" -B "$build_dir" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
    -DCMAKE_OSX_SYSROOT=iphonesimulator \
    -DCMAKE_BUILD_TYPE=Release \
    -DZONOS3_UPSTREAM_DIR="$UPSTREAM_DIR" \
    -DZONOS3_BRIDGE_SHARED=OFF \
    -DGGML_METAL=OFF \
    -DGGML_BLAS=OFF \
    -DGGML_ACCELERATE=ON \
    -DGGML_OPENMP=OFF \
    -DGGML_NATIVE=OFF \
    -DGGML_LLAMAFILE=OFF \
    -DGGML_CPU_KLEIDIAI=OFF
  cmake --build "$build_dir" --target zonos3_bridge -j "$NCPU"
  merge_ios_archives "$build_dir" "$IOS_FW_DIR/libzonos3_bridge_iossim.a"
}

build_macos_test() {
  ensure_upstream
  local build_dir="$BRIDGE_SRC_DIR/build-macos"
  echo "==> Building ZONOS3-Mini bridge for macOS test host..."
  cmake -S "$BRIDGE_SRC_DIR" -B "$build_dir" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DZONOS3_UPSTREAM_DIR="$UPSTREAM_DIR" \
    -DZONOS3_BRIDGE_SHARED=ON \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_ACCELERATE=ON \
    -DGGML_OPENMP=OFF
  cmake --build "$build_dir" --target zonos3_bridge -j "$NCPU"
  echo "  ✓ $build_dir/libzonos3_bridge.dylib"
}

TARGET="${1:-all-mobile}"
case "$TARGET" in
  android)     build_android ;;
  ios)         build_ios ;;
  ios-sim)     build_ios_sim ;;
  macos-test)  build_macos_test ;;
  all-mobile)  build_android; build_ios; build_ios_sim ;;
  *)
    echo "Usage: $0 [android|ios|ios-sim|macos-test|all-mobile]" >&2
    exit 1
    ;;
esac
