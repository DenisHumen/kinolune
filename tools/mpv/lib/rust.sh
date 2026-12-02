# SPDX-License-Identifier: MPL-2.0
# libdovi (PLAY-014): the Rust toolchain and the static libdovi for libplacebo.
#
# libdovi is the C API of the dolby_vision crate (dovi_tool, MIT). cargo-c
# builds it as a static library with header <libdovi/rpu_parser.h> and dovi.pc
# into DEPS_PREFIX; libplacebo (-Dlibdovi=enabled) links it, and with
# libplacebo it ends up static inside libmpv. libplacebo then reads the
# per-scene brightness (L1: max/avg PQ) from Dolby Vision RPUs
# (pl_hdr_metadata_from_dovi_rpu), which mpv passes to its tone mapping.
#
# The toolchain is pinned in versions.sh (RUST_VERSION = rust-toolchain.toml)
# and installed into PA_MPV_RUST (default: <build tree>/rust), never into the
# user's ~/.cargo or ~/.rustup. Expects SRC_DIR BUILD_DIR DEPS_PREFIX OUT_DIR
# TARGET and the target variables (T_OS ...) from tools/ffmpeg/lib/targets.sh.

# Build host -> suffix of the pinned rustup/cargo-c hashes in versions.sh.
_rust_host_key() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) echo X86_64_LINUX ;;
        Linux-aarch64) echo AARCH64_LINUX ;;
        Darwin-arm64) echo AARCH64_DARWIN ;;
        *) die "no pinned Rust toolchain for build host $(uname -s)-$(uname -m)" ;;
    esac
}

# Rust target triple of a libmpv target.
rust_triple() {
    case "$1" in
        linux-x86_64) echo x86_64-unknown-linux-gnu ;;
        linux-arm64) echo aarch64-unknown-linux-gnu ;;
        windows-x86_64) echo x86_64-pc-windows-gnu ;;
        android-arm64-v8a) echo aarch64-linux-android ;;
        android-armeabi-v7a) echo armv7-linux-androideabi ;;
        android-x86_64) echo x86_64-linux-android ;;
        macos-arm64) echo aarch64-apple-darwin ;;
        macos-x86_64) echo x86_64-apple-darwin ;;
        ios-arm64) echo aarch64-apple-ios ;;
        ios-sim-arm64) echo aarch64-apple-ios-sim ;;
        tvos-arm64) echo aarch64-apple-tvos ;;
        tvos-sim-arm64) echo aarch64-apple-tvos-sim ;;
        *) die "no Rust target for $1" ;;
    esac
}

# tvOS has no prebuilt Rust standard library (tier 3): std is compiled from
# rust-src of the same pinned toolchain (build-std).
_rust_tier3() { case "$1" in *-apple-tvos|*-apple-tvos-sim) return 0 ;; esac; return 1; }

# ensure_rust: pinned rustc/cargo + cargo-c in PA_MPV_RUST, on PATH.
ensure_rust() {
    : "${PA_MPV_RUST:=$PA_MPV_WORK/rust}"
    export RUSTUP_HOME="$PA_MPV_RUST/rustup" CARGO_HOME="$PA_MPV_RUST/cargo"
    export PATH="$CARGO_HOME/bin:$PATH"
    # Never pick up a toolchain override (rust-toolchain.toml) of a parent dir.
    export RUSTUP_TOOLCHAIN="$RUST_VERSION"
    local host key ver=""
    key="$(_rust_host_key)"
    if [ -x "$CARGO_HOME/bin/rustc" ]; then
        ver="$("$CARGO_HOME/bin/rustc" --version 2>/dev/null | cut -d' ' -f2 || true)"
    fi
    if [ "$ver" != "$RUST_VERSION" ]; then
        case "$key" in
            X86_64_LINUX) host=x86_64-unknown-linux-gnu ;;
            AARCH64_LINUX) host=aarch64-unknown-linux-gnu ;;
            AARCH64_DARWIN) host=aarch64-apple-darwin ;;
        esac
        RUSTUP_INIT_URL="https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/$host/rustup-init"
        RUSTUP_INIT_SHA256="$(pkg_var rustup "SHA256_$key")"
        local init tmp
        # rustup-init has no version in its name: keep it per version in the cache.
        init="$(PA_FF_CACHE="$PA_FF_CACHE/rustup-$RUSTUP_VERSION-$host" fetch rustup_init)"
        tmp="$(mktemp -d)"
        cp "$init" "$tmp/rustup-init" && chmod +x "$tmp/rustup-init"
        log "installing Rust $RUST_VERSION (rustup $RUSTUP_VERSION) into $PA_MPV_RUST"
        # rustup verifies every component against the signed channel manifest.
        "$tmp/rustup-init" -y --quiet --no-modify-path --profile minimal \
            --default-toolchain "$RUST_VERSION" >&2 || die "rustup-init failed"
        rm -rf "$tmp"
    fi
    if ! "$CARGO_HOME/bin/cargo-cinstall" --version 2>/dev/null | grep -qF "$CARGO_C_VERSION"; then
        local archive name
        case "$key" in
            X86_64_LINUX) name=cargo-c-x86_64-unknown-linux-musl.tar.gz ;;
            AARCH64_LINUX) name=cargo-c-aarch64-unknown-linux-musl.tar.gz ;;
            AARCH64_DARWIN) name=cargo-c-macos.zip ;;
        esac
        CARGO_C_URL="https://github.com/lu-zero/cargo-c/releases/download/v$CARGO_C_VERSION/$name"
        CARGO_C_SHA256="$(pkg_var cargo_c "SHA256_$key")"
        archive="$(PA_FF_CACHE="$PA_FF_CACHE/cargo-c-$CARGO_C_VERSION" fetch cargo_c)"
        log "installing cargo-c $CARGO_C_VERSION"
        case "$name" in
            *.zip) unzip -o -q "$archive" -d "$CARGO_HOME/bin" ;;
            *) tar -xzf "$archive" -C "$CARGO_HOME/bin" ;;
        esac
        chmod +x "$CARGO_HOME"/bin/cargo-c*
    fi
    command -v cargo-cinstall >/dev/null || die "cargo-c is not on PATH"
}

# The environment of a cargo build of libdovi for $TARGET.
_libdovi_env() { # <triple> <src>
    local triple="$1" src="$2" up
    up="$(printf '%s' "$triple" | tr 'a-z-' 'A-Z_')"
    # Our own target dir; no host CFLAGS/LDFLAGS leaking into build scripts.
    export CARGO_TARGET_DIR="$BUILD_DIR/libdovi"
    # Panic messages carry source paths: no build paths in the shipped binary.
    export RUSTFLAGS="--remap-path-prefix=$src=dolby_vision-$LIBDOVI_VERSION --remap-path-prefix=$CARGO_HOME=cargo"
    export CARGO_PROFILE_RELEASE_DEBUG=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
    export CARGO_PROFILE_RELEASE_LTO=true CARGO_PROFILE_RELEASE_OPT_LEVEL=3
    # Same minimum OS as the C code of this target (tools/ffmpeg/lib/targets.sh).
    case "$TARGET" in
        macos-*) export MACOSX_DEPLOYMENT_TARGET="$PA_FF_MACOS_MIN" ;;
        ios-*) export IPHONEOS_DEPLOYMENT_TARGET="$PA_FF_IOS_MIN" ;;
        tvos-*) export TVOS_DEPLOYMENT_TARGET="$PA_FF_TVOS_MIN" ;;
    esac
    # A static library needs no target linker; still name the target's C
    # compiler and archiver for any crate that would build C code.
    export "CC_${up}=$CC" "AR_${up}=$AR"
    if _rust_tier3 "$triple"; then
        # build-std on the pinned stable toolchain: cargo and rustc accept the
        # unstable flag with RUSTC_BOOTSTRAP=1 (no nightly toolchain needed).
        export RUSTC_BOOTSTRAP=1 CARGO_UNSTABLE_BUILD_STD=std,panic_abort
    fi
}

build_libdovi() {
    local src triple
    src="$(mpv_unpack libdovi "$SRC_DIR")"
    # The build tree may sit inside a Cargo workspace (our repository root):
    # an empty [workspace] table keeps the crate its own root.
    printf '\n[workspace]\n' >> "$src/Cargo.toml"
    triple="$(rust_triple "$TARGET")"
    ensure_rust
    if _rust_tier3 "$triple"; then
        rustup component add rust-src --toolchain "$RUST_VERSION" >&2 || die "rustup: no rust-src"
    else
        rustup target add "$triple" --toolchain "$RUST_VERSION" >&2 || die "rustup: no target $triple"
    fi
    log "cargo-c: libdovi $LIBDOVI_VERSION for $triple"
    (
        _libdovi_env "$triple" "$src"
        unset CFLAGS CXXFLAGS LDFLAGS
        cd "$src"
        # --locked: exactly the crates (and checksums) of upstream's Cargo.lock.
        cargo cinstall --locked --release --features capi --library-type staticlib \
            --target "$triple" --prefix "$DEPS_PREFIX" --libdir lib --includedir include >&2
    ) || die "libdovi build failed"
    [ -f "$DEPS_PREFIX/lib/pkgconfig/dovi.pc" ] || die "libdovi: no dovi.pc in $DEPS_PREFIX"
    [ -f "$DEPS_PREFIX/include/libdovi/rpu_parser.h" ] || die "libdovi: no rpu_parser.h in $DEPS_PREFIX"
    # Static archive only: a shared libdovi would be linked dynamically.
    find "$DEPS_PREFIX/lib" -maxdepth 1 \( -name 'libdovi.so*' -o -name 'libdovi*.dylib' -o -name '*dovi*.dll' \) -delete
    LIBDOVI_TRIPLE="$triple"
    LIBDOVI_SRC="$src"
    [ "$T_RUNNABLE" = 1 ] && run_check_libdovi
    return 0
}

# check_libdovi.c against the installed static libdovi (native targets only):
# the RPU parser libplacebo calls returns profile and L1 of generated RPUs.
run_check_libdovi() {
    local exe="$BUILD_DIR/check_libdovi" flags
    flags="$(PKG_CONFIG_LIBDIR="$DEPS_PREFIX/lib/pkgconfig" PKG_CONFIG_PATH="" pkg-config --cflags --libs dovi)" \
        || die "pkg-config: no dovi"
    # shellcheck disable=SC2086 # flag lists
    "$CC" $T_CFLAGS "$PA_MPV_ROOT/check_libdovi.c" -o "$exe" $flags $T_LDFLAGS \
        || die "failed to compile check_libdovi.c"
    "$exe" >&2 || die "libdovi check failed"
}

# Licence texts of everything libdovi puts into libmpv: the crate, its normal
# (non-dev, non-build) dependencies for this target, and the Rust standard
# library. Two flat files (bundlers copy share/licenses/* without recursing):
#   libdovi-crates.txt           name version licence, one crate per line
#   libdovi-crates-LICENSES.txt  the licence files of those crates
install_libdovi_licenses() { # <dst-dir>
    local dst="$1" std
    (
        _libdovi_env "$LIBDOVI_TRIPLE" "$LIBDOVI_SRC"
        cargo metadata --locked --format-version 1 --features capi \
            --filter-platform "$LIBDOVI_TRIPLE" --manifest-path "$LIBDOVI_SRC/Cargo.toml"
    ) > "$BUILD_DIR/libdovi-metadata.json" || die "cargo metadata failed for libdovi"
    python3 "$PA_MPV_ROOT/lib/rust_licenses.py" "$BUILD_DIR/libdovi-metadata.json" \
        "$dst/libdovi-crates.txt" "$dst/libdovi-crates-LICENSES.txt" >&2 \
        || die "libdovi: crate licences"
    # The Rust standard library is linked into the static libdovi too: its
    # licence (MIT OR Apache-2.0) and the notices of its own dependencies.
    std="$(rustc --print sysroot)/share/doc/rust"
    [ -f "$std/licenses/MIT.txt" ] && [ -f "$std/COPYRIGHT-library.html" ] \
        || die "no Rust standard library licence texts in $std"
    cp "$std/licenses/MIT.txt" "$dst/rust-std-LICENSE-MIT.txt"
    cp "$std/licenses/Apache-2.0.txt" "$dst/rust-std-LICENSE-Apache-2.0.txt"
    cp "$std/COPYRIGHT-library.html" "$dst/rust-std-COPYRIGHT-library.html"
}
