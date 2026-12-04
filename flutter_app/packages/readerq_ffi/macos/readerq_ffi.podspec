Pod::Spec.new do |s|
  s.name             = 'readerq_ffi'
  s.version          = '2.0.3'
  s.summary          = 'ReaderQ Rust Core FFI Bridge for macOS'
  s.description      = 'Links libreaderq_core static archive for macOS (arm64 & x86_64).'
  s.homepage         = 'https://github.com/qxk2005/readerq'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'ReaderQ Team' => 'dev@readerq.app' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '12.0'

  s.script_phase = {
    :name => 'Build ReaderQ Rust Core (macOS)',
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
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/compression.rs',
      '$(PODS_TARGET_SRCROOT)/../../../rust/src/tts_engine.rs'
    ],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/readerq_rust/libreaderq_core_univ.a'],
    :script => <<-SCRIPT
      set -e
      export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
      REAL_POD_DIR="$(cd "$PODS_TARGET_SRCROOT" && pwd -P)"
      RUST_DIR="$(cd "$REAL_POD_DIR/../../../rust" && pwd -P)"
      RUST_MANIFEST="$RUST_DIR/Cargo.toml"
      OUT_DIR="${BUILT_PRODUCTS_DIR}/readerq_rust"
      mkdir -p "$OUT_DIR"
      LIBS=""
      for ARCH in $ARCHS; do
        if [ "$ARCH" = "x86_64" ]; then
          TARGET="x86_64-apple-darwin"
        else
          TARGET="aarch64-apple-darwin"
        fi
        env -i HOME="$HOME" USER="${USER:-root}" PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" cargo build --release --manifest-path "$RUST_MANIFEST" --target "$TARGET"
        LIBS="$LIBS $RUST_DIR/target/${TARGET}/release/libreaderq_core.a"
      done
      TMP_LIB="$OUT_DIR/libreaderq_core_univ.a.tmp"
      DST_LIB="$OUT_DIR/libreaderq_core_univ.a"
      lipo -create $LIBS -output "$TMP_LIB"
      LIB_HASH="$(shasum -a 256 "$TMP_LIB" | awk '{print $1}')"
      ANCHOR_C="$REAL_POD_DIR/Classes/readerq_ffi.c"
      WANTED_LINE="void readerq_ffi_macos_rust_${LIB_HASH}(void) {}"
      if [ ! -f "$DST_LIB" ] || ! cmp -s "$TMP_LIB" "$DST_LIB"; then
        mv "$TMP_LIB" "$DST_LIB"
      else
        rm -f "$TMP_LIB"
      fi
      if ! grep -q "$WANTED_LINE" "$ANCHOR_C" 2>/dev/null; then
        echo "$WANTED_LINE" > "$ANCHOR_C"
      fi
    SCRIPT
  }

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'OTHER_LDFLAGS' => '-force_load "$(BUILT_PRODUCTS_DIR)/readerq_rust/libreaderq_core_univ.a" -liconv -lresolv -framework Security -framework SystemConfiguration'
  }
  s.swift_version = '5.0'
end
