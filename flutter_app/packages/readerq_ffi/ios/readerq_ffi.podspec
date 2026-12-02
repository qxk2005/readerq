Pod::Spec.new do |s|
  s.name             = 'readerq_ffi'
  s.version          = '2.0.0'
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
    :input_files => [
      '$(PODS_TARGET_SRCROOT)/../../../rust/Cargo.toml',
      '$(PODS_TARGET_SRCROOT)/../../../rust/Cargo.lock',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/lib.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/db.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/sync_ai.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/oss_vault.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/models.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/html_ast.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/fsrs_zen.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/compression.rs'
    ],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libreaderq_core.a'],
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
      else
        TARGET="aarch64-apple-ios"
      fi
      cargo build --release --manifest-path "$RUST_MANIFEST" --target "$TARGET"
      SRC_LIB="$RUST_DIR/target/${TARGET}/release/libreaderq_core.a"
      DST_LIB="$OUT_DIR/libreaderq_core.a"
      FRAMEWORK_BIN="${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}"
      if [ ! -f "$DST_LIB" ] || ! cmp -s "$SRC_LIB" "$DST_LIB"; then
        cp "$SRC_LIB" "$DST_LIB"
        touch "$REAL_POD_DIR/Classes/readerq_ffi.c"
        if [ -n "${TARGET_BUILD_DIR}" ] && [ -n "${EXECUTABLE_PATH}" ]; then
          rm -f "$FRAMEWORK_BIN"
        fi
      elif [ -n "${TARGET_BUILD_DIR}" ] && [ -n "${EXECUTABLE_PATH}" ] && [ -f "$FRAMEWORK_BIN" ] && [ "$DST_LIB" -nt "$FRAMEWORK_BIN" ]; then
        rm -f "$FRAMEWORK_BIN"
      fi
    SCRIPT
  }

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    'OTHER_LDFLAGS' => '-force_load "$(BUILT_PRODUCTS_DIR)/readerq_rust_ios/libreaderq_core.a" -liconv -lresolv -framework Security -framework SystemConfiguration'
  }
  s.swift_version = '5.0'
end
