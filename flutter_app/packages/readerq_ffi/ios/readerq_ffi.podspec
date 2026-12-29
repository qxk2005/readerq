Pod::Spec.new do |s|
  s.name             = 'readerq_ffi'
  s.version          = '2.0.6'
  s.summary          = 'ReaderQ Rust Core FFI Bridge for iOS & iPadOS'
  s.description      = 'Links libreaderq_core static archive for iPhone and iPad.'
  s.homepage         = 'https://github.com/qxk2005/readerq'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'ReaderQ Team' => 'dev@readerq.app' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  s.script_phase = {
    :name => 'Build ReaderQ Rust Core (iOS/iPadOS)',
    :execution_position => :before_compile,
    :always_out_of_date => '1',
    :output_files => [
      '$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libreaderq_core.a',
      '$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libzonos3_bridge.a'
    ],
    :script => <<-SCRIPT
      set -e
      export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
      REAL_POD_DIR="$(cd "$PODS_TARGET_SRCROOT" && pwd -P)"
      RUST_DIR="$(cd "$REAL_POD_DIR/../../../rust" && pwd -P)"
      RUST_MANIFEST="$RUST_DIR/Cargo.toml"
      OUT_DIR="${BUILT_PRODUCTS_DIR}/readerq_rust_ios"
      mkdir -p "$OUT_DIR"
      if [ "$PLATFORM_NAME" = "iphonesimulator" ]; then
        TARGET="aarch64-apple-ios-sim"
        ZONOS_SCRIPT_TARGET="ios-sim"
        ZONOS_SRC_LIB="$REAL_POD_DIR/Frameworks/libzonos3_bridge_iossim.a"
      else
        TARGET="aarch64-apple-ios"
        ZONOS_SCRIPT_TARGET="ios"
        ZONOS_SRC_LIB="$REAL_POD_DIR/Frameworks/libzonos3_bridge_ios.a"
      fi
      if [ ! -f "$ZONOS_SRC_LIB" ]; then
        "$REAL_POD_DIR/../../../scripts/build_zonos3_native.sh" "$ZONOS_SCRIPT_TARGET"
      fi
      DST_ZONOS="$OUT_DIR/libzonos3_bridge.a"
      if [ ! -f "$DST_ZONOS" ] || ! cmp -s "$ZONOS_SRC_LIB" "$DST_ZONOS"; then
        cp "$ZONOS_SRC_LIB" "$DST_ZONOS"
      fi
      env -i HOME="$HOME" USER="${USER:-root}" PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" cargo rustc --release --lib --crate-type staticlib --features zonos_ios_static --manifest-path "$RUST_MANIFEST" --target "$TARGET"
      SRC_LIB="$RUST_DIR/target/${TARGET}/release/libreaderq_core.a"
      DST_LIB="$OUT_DIR/libreaderq_core.a"
      LIB_HASH="$(shasum -a 256 "$SRC_LIB" | awk '{print $1}')"
      ZONOS_HASH="$(shasum -a 256 "$DST_ZONOS" | awk '{print $1}')"
      ANCHOR_C="$REAL_POD_DIR/Classes/readerq_ffi.c"
      WANTED_LINE="void readerq_ffi_ios_rust_${LIB_HASH}_${ZONOS_HASH}(void) {}"
      if [ ! -f "$DST_LIB" ] || ! cmp -s "$SRC_LIB" "$DST_LIB"; then
        cp "$SRC_LIB" "$DST_LIB"
      fi
      if ! grep -q "$WANTED_LINE" "$ANCHOR_C" 2>/dev/null; then
        echo "$WANTED_LINE" > "$ANCHOR_C"
      fi
    SCRIPT
  }

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    'OTHER_LDFLAGS' => '-force_load "$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libreaderq_core.a" -force_load "$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libzonos3_bridge.a" -lc++ -liconv -lresolv -framework Accelerate -framework Metal -framework MetalKit -framework Security -framework SystemConfiguration'
  }
  s.swift_version = '5.0'
end
