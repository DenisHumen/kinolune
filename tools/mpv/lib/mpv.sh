# SPDX-License-Identifier: MPL-2.0
# libplacebo and mpv build steps and the mpv meson flags (single source of truth).
#
# Licence policy (docs/research/02 §2.2, §3.1; ADR-0003): libmpv MUST be built
# with -Dgpl=false, which makes it LGPL-2.1-or-later. mpv itself refuses to
# enable its GPL-only parts (X11, DVD, CDDA, DVB, JACK, OSS, caca, direct3d)
# in that mode; we additionally reject any of them here and in check-license.sh.
#
# Expects (from build.sh): SRC_DIR BUILD_DIR DEPS_PREFIX OUT_DIR MESON_CROSS
# and the target variables from tools/ffmpeg/lib/targets.sh.

# Licence switch, kept separate so the checker and a reviewer can see it.
MPV_LICENSE_FLAGS="-Dgpl=false"

# auto_features=disabled: like FFmpeg's --disable-autodetect, only what is
# enabled explicitly below gets in, never whatever the build host happens to have.
MPV_COMMON_FLAGS="\
-Dauto_features=disabled \
-Dlibmpv=true -Dcplayer=false -Dtests=false -Dfuzzers=false \
-Dbuild-date=false -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled \
-Dlua=disabled -Djavascript=disabled -Dcplugins=disabled \
-Dlibavdevice=disabled -Dzlib=enabled -Dvector=enabled \
-Dgl=enabled -Dplain-gl=enabled"

# mpv features that are GPL (or link GPL libraries). Their presence in the
# options, in config.h or in the embedded feature list fails the build.
# Matching is on whole feature names (see check-license.sh).
MPV_FORBIDDEN_FEATURES="gpl cdda dvbin dvda dvdnav jack oss-audio caca direct3d x11 xv \
x11-clipboard gl-x11 egl-x11 vdpau-gl-x11 vaapi-x11 rubberband"

# Libraries that must never be linked (GPL or nonfree); scanned in the binaries.
MPV_FORBIDDEN_LIBS_RE='lib(rubberband|cdio|cdio_paranoia|dvdnav|dvdread|jack|caca|x264|x265|xvidcore|fdk-aac|vidstab|postproc)[.-]'

# Per-target features: platform video/audio outputs and hardware decoding.
mpv_target_flags() {
    case "$T_OS" in
        linux)
            # Render API (media_kit, ADR-0009 texture path) over EGL, VA-API
            # interop, PulseAudio and ALSA. X11 is GPL in mpv and stays off.
            # Vulkan draws HDR films into a Wayland surface of the app
            # (gpu-context=waylandembed, our patch 0009, PLAY-DSK-003); mpv's
            # own Wayland window is not needed for that.
            echo "-Dvulkan=enabled -Diconv=enabled -Degl=enabled -Ddrm=enabled \
-Dvaapi=enabled -Dvaapi-drm=enabled -Dpulse=enabled -Dalsa=enabled" ;;
        android)
            # media_kit draws into an Android Surface: EGL + MediaCodec.
            echo "-Degl-android=enabled -Dandroid-media-ndk=enabled \
-Daudiotrack=enabled -Daaudio=enabled -Dopensles=enabled" ;;
        windows)
            echo "-Dwin32-threads=enabled -Dgl-win32=enabled -Dgl-dxinterop=enabled \
-Dd3d-hwaccel=enabled -Dwasapi=enabled -Diconv=disabled \
-Dshaderc=enabled -Dspirv-cross=enabled -Dd3d11=enabled -Degl-angle=enabled" ;;
        darwin)
            # No Swift (cocoa-cb) and no Cocoa window: the render API serves
            # media_kit (macOS), and vo=gpu-next draws over Vulkan (MoltenVK)
            # into the embedder's CAMetalLayer (gpu-context=moltenvk, our
            # patch; AlphaPlayerKit, PLAY-APL-013). VideoToolbox frames go
            # to libplacebo without a copy (videotoolbox-pl).
            local vk="-Dvulkan=enabled -Dvideotoolbox-pl=enabled"
            case "$TARGET" in
                # The render API draws in OpenGL: the same without a copy
                # (videotoolbox-gl, our patch 0006, PLAY-DSK-011).
                macos-*) echo "-Dswift-build=disabled -Dcoreaudio=enabled \
-Dvideotoolbox-gl=enabled $vk" ;;
                # iOS/tvOS have no CoreAudio HAL: AudioUnit (RemoteIO) output.
                *) echo "-Dswift-build=disabled -Daudiounit=enabled $vk" ;;
            esac ;;
        *) die "no mpv flags for os $T_OS" ;;
    esac
}

assert_mpv_lgpl_flags() {
    local args=" $* " f
    case "$args" in *" -Dgpl=false "*) ;; *) die "mpv options must contain -Dgpl=false" ;; esac
    case "$args" in *" -Dgpl=true "*) die "forbidden (GPL) mpv option -Dgpl=true" ;; esac
    for f in $MPV_FORBIDDEN_FEATURES; do
        [ "$f" = gpl ] && continue
        case "$args" in *" -D$f=enabled "*|*" -D$f=auto "*)
            die "forbidden (GPL) mpv option -D$f in: $*" ;;
        esac
    done
}

# Static libraries in DEPS_PREFIX are linked into libmpv. Their .pc files list
# transitive libraries under Libs.private / Requires.private, which pkg-config
# only reports with --static; mpv's meson does not ask for that, so merge them
# into Libs / Requires (our prefix has no shared versions anyway).
flatten_static_pc() {
    local pc
    for pc in "$DEPS_PREFIX"/lib/pkgconfig/*.pc; do
        [ -e "$pc" ] || continue
        awk '
            /^Libs:/          { libs = libs " " substr($0, 6); next }
            /^Libs.private:/  { libs = libs " " substr($0, 14); next }
            /^Requires:/      { req = req (req ? ", " : "") substr($0, 10); next }
            /^Requires.private:/ { req = req (req ? ", " : "") substr($0, 18); next }
            { print }
            END { print "Libs:" libs; if (req) print "Requires: " req }
        ' "$pc" > "$pc.tmp"
        mv "$pc.tmp" "$pc"
    done
}

# Like tools/ffmpeg's unpack, but takes patches from tools/mpv/patches.
mpv_unpack() {
    PA_FF_ROOT="$PA_MPV_ROOT" unpack "$@"
}

_mpv_meson() { # <pkg> <src> <default_library> <prefix> args...
    local pkg="$1" src="$2" kind="$3" prefix="$4"; shift 4
    local bdir="$BUILD_DIR/$pkg" cross=()
    rm -rf "$bdir"
    if [ -n "$MESON_CROSS" ]; then
        cross=(--cross-file "$MESON_CROSS")
        [ -n "${MPV_MACHINE_EXTRA:-}" ] && cross+=(--cross-file "$MPV_MACHINE_EXTRA")
    elif [ -n "${MPV_MACHINE_EXTRA:-}" ]; then
        cross=(--native-file "$MPV_MACHINE_EXTRA")
    fi
    log "meson: $pkg"
    meson setup "$bdir" "$src" "${cross[@]}" \
        --prefix "$prefix" --libdir lib \
        --buildtype release --default-library "$kind" \
        -Db_pie=false -Db_staticpic=true \
        --wrap-mode nodownload \
        "$@" >&2 || { tail -n 60 "$bdir/meson-logs/meson-log.txt" >&2 || true; die "meson setup failed for $pkg"; }
    ninja -C "$bdir" -j "$(jobs)" >&2 || die "build failed for $pkg"
    ninja -C "$bdir" install >&2 || die "install failed for $pkg"
}

build_libplacebo() {
    local src third pkg file
    src="$(mpv_unpack libplacebo "$SRC_DIR")"
    third="$src/3rdparty"
    # Submodules missing from the archive: unpack the pinned tarballs in place.
    local dir
    for pkg in glad jinja markupsafe fast_float vulkan_headers; do
        file="$(fetch "$pkg")"
        dir="$pkg"; [ "$pkg" = vulkan_headers ] && dir=Vulkan-Headers
        rm -rf "${third:?}/$dir"; mkdir -p "$third/$dir"
        tar -xf "$file" -C "$third/$dir" --strip-components=1
    done
    # OpenGL: that is what the libmpv render API (media_kit) uses. Windows adds
    # D3D11 for the HDR output in full screen (PLAY-DSK-003). Dolby Vision: RPU
    # reshaping is libplacebo's own code (-Ddovi); libdovi (-Dlibdovi, PLAY-014,
    # built by build_libdovi) parses the raw RPU for the per-scene brightness
    # used by the tone mapping.
    # MinGW: libplacebo builds a UCRT math import library with dlltool, which
    # meson looks up by its generic name unless the cross file names it.
    if [ "$T_OS" = windows ]; then
        MPV_MACHINE_EXTRA="$BUILD_DIR/libplacebo-tools.ini"
        printf "[binaries]\ndlltool = '%s'\n" "${WINDRES%windres}dlltool" >"$MPV_MACHINE_EXTRA"
    fi
    # Apple (PLAY-APL-013): Vulkan too, over MoltenVK linked directly
    # (vk-proc-addr), with glslang for SPIR-V; both found in DEPS_PREFIX
    # (static glslang through vulkan-sdk, patches/libplacebo/0001).
    local vk="-Dvulkan=disabled -Dglslang=disabled"
    if [ "$T_OS" = darwin ]; then
        vk="-Dvulkan=enabled -Dvk-proc-addr=enabled -Dglslang=enabled -Dvulkan-sdk=$DEPS_PREFIX"
        MPV_MACHINE_EXTRA="$BUILD_DIR/libplacebo-deps.ini"
        write_deps_search_file "$MPV_MACHINE_EXTRA"
    fi
    # Linux (PLAY-DSK-003): the same, with vulkan_dlopen.c for the loader.
    if [ "$T_OS" = linux ]; then
        vk="-Dvulkan=enabled -Dvk-proc-addr=enabled -Dglslang=enabled -Dvulkan-sdk=$DEPS_PREFIX"
        MPV_MACHINE_EXTRA="$BUILD_DIR/libplacebo-deps.ini"
        write_deps_search_file "$MPV_MACHINE_EXTRA"
    fi
    local d3d="-Dd3d11=disabled -Dshaderc=disabled"
    [ "$T_OS" = windows ] && d3d="-Dd3d11=enabled -Dshaderc=enabled"
    # shellcheck disable=SC2086 # $vk and $d3d are flag lists
    _mpv_meson libplacebo "$src" static "$DEPS_PREFIX" \
        $vk $d3d -Dopengl=enabled -Dgl-proc-addr=enabled -Dlcms=disabled \
        -Ddovi=enabled -Dlibdovi=enabled -Dunwind=disabled -Dxxhash=disabled \
        -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
    MPV_MACHINE_EXTRA=""
    # libplacebo's .pc does not name the static glslang inside it; the linker
    # wants it after libplacebo.
    if [ "$T_OS" = linux ]; then
        sed -i "s|^Libs:.*|& -L$DEPS_PREFIX/lib -lglslang -lSPIRV -lglslang-default-resource-limits|" \
            "$DEPS_PREFIX/lib/pkgconfig/libplacebo.pc"
    fi
    case " $(libplacebo_features) " in
        *" libdovi "*) ;;
        *) die "libplacebo was configured without libdovi" ;;
    esac
    # libplacebo only warns about it, and then no Vulkan device opens.
    case "$T_OS: $(libplacebo_features) " in
        linux:*" glslang "* | darwin:*" glslang "*) ;;
        linux:* | darwin:*) die "libplacebo was configured without glslang" ;;
    esac
}

# Optional components of the installed libplacebo (PL_HAVE_* in its config.h),
# e.g. "opengl dovi libdovi".
libplacebo_features() {
    sed -n 's/^#define PL_HAVE_\([A-Z0-9_]*\) 1$/\1/p' "$DEPS_PREFIX/include/libplacebo/config.h" \
        | tr 'A-Z_' 'a-z-' | tr '\n' ' ' | sed 's/ $//'
}

# The SDK path from T_CFLAGS (-isysroot <path>) of an Apple target.
apple_sysroot() {
    local prev="" w
    for w in $T_CFLAGS; do
        [ "$prev" = -isysroot ] && { printf '%s' "$w"; return; }
        prev="$w"
    done
    die "no -isysroot in T_CFLAGS"
}

# Built-in options that add DEPS_PREFIX to the compiler and linker search
# paths (libplacebo finds glslang with find_library, not pkg-config).
write_deps_search_file() { # <file>
    local w c="" l=""
    for w in $T_CFLAGS "-I$DEPS_PREFIX/include"; do c="$c'$w', "; done
    for w in $T_LDFLAGS "-L$DEPS_PREFIX/lib"; do l="$l'$w', "; done
    {
        echo "[built-in options]"
        echo "c_args = [${c%, }]"
        echo "cpp_args = [${c%, }]"
        echo "c_link_args = [${l%, }]"
        echo "cpp_link_args = [${l%, }]"
    } > "$1"
}

# Apple: what Vulkan rendering needs before libplacebo (PLAY-APL-013).
#  - Vulkan-Headers (the copy pinned for libplacebo) into DEPS_PREFIX/include;
#  - libMoltenVK.a (Khronos release, Apache-2.0) for this platform and a
#    vulkan.pc standing in for the Vulkan loader: libplacebo and mpv call
#    vkGetInstanceProcAddr of MoltenVK directly, linked statically into libmpv;
#  - glslang (static, without the SPIRV-Tools optimizer) for libplacebo's shaders.
build_apple_vulkan() {
    [ "$T_OS" = darwin ] || return 0
    local hdr mvk xcf slice ver ui=UIKit
    hdr="$(mpv_unpack vulkan_headers "$SRC_DIR")"
    mkdir -p "$DEPS_PREFIX/include" "$DEPS_PREFIX/lib/pkgconfig"
    cp -R "$hdr/include/." "$DEPS_PREFIX/include/"
    ver="$(sed -n 's/^#define VK_HEADER_VERSION \([0-9][0-9]*\)$/\1/p' "$hdr/include/vulkan/vulkan_core.h")"
    [ -n "$ver" ] || die "no VK_HEADER_VERSION in Vulkan-Headers"

    mvk="$(mpv_unpack moltenvk "$SRC_DIR")"
    xcf="$mvk/MoltenVK/static/MoltenVK.xcframework"
    # Slice directory of the static xcframework for this target.
    local d want
    case "$TARGET" in
        macos-*) want=macos ;; ios-sim-*) want=ios-sim ;; ios-*) want=ios ;;
        tvos-sim-*) want=tvos-sim ;; tvos-*) want=tvos ;; *) die "no MoltenVK slice for $TARGET" ;;
    esac
    slice=""
    for d in "$xcf"/*/; do
        d="$(basename "$d")"
        case "$d" in *maccatalyst*) continue ;; esac
        case "$want:$d" in
            macos:macos-*|ios-sim:ios-*-simulator|tvos-sim:tvos-*-simulator) slice="$d" ;;
            ios:ios-*|tvos:tvos-*) case "$d" in *simulator*) ;; *) slice="$d" ;; esac ;;
        esac
    done
    [ -f "$xcf/$slice/libMoltenVK.a" ] || die "no libMoltenVK.a for $TARGET in $xcf"
    cp "$xcf/$slice/libMoltenVK.a" "$DEPS_PREFIX/lib/"
    log "MoltenVK $MOLTENVK_VERSION: $slice"
    case "$TARGET" in macos-*) ui="AppKit -Wl,-framework,IOKit" ;; esac
    # shellcheck disable=SC2016 # ${prefix} and friends are pkg-config variables
    {
        echo "prefix=$DEPS_PREFIX"
        echo 'libdir=${prefix}/lib'
        echo 'includedir=${prefix}/include'
        echo
        echo "Name: Vulkan-Loader"
        echo "Description: Vulkan over Metal: static MoltenVK $MOLTENVK_VERSION, no loader"
        echo "Version: 1.4.$ver"
        echo "Libs: -L\${libdir} -lMoltenVK -lc++ -Wl,-framework,Metal -Wl,-framework,IOSurface \
-Wl,-framework,QuartzCore -Wl,-framework,CoreGraphics -Wl,-framework,Foundation -Wl,-framework,$ui"
        echo 'Cflags: -I${includedir}'
    } > "$DEPS_PREFIX/lib/pkgconfig/vulkan.pc"
    build_glslang
}

# Linux: the Vulkan headers and a stand-in for the loader that opens
# libvulkan.so.1 on first use (vulkan_dlopen.c, PLAY-DSK-003), and glslang.
build_linux_vulkan() {
    [ "$T_OS" = linux ] || return 0
    local hdr ver
    hdr="$(mpv_unpack vulkan_headers "$SRC_DIR")"
    mkdir -p "$DEPS_PREFIX/include" "$DEPS_PREFIX/lib/pkgconfig"
    cp -R "$hdr/include/." "$DEPS_PREFIX/include/"
    ver="$(sed -n 's/^#define VK_HEADER_VERSION \([0-9][0-9]*\)$/\1/p' "$hdr/include/vulkan/vulkan_core.h")"
    [ -n "$ver" ] || die "no VK_HEADER_VERSION in Vulkan-Headers"
    # shellcheck disable=SC2086 # flag list
    "${CC:-cc}" $T_CFLAGS -O2 -fPIC -Wall -Werror -I"$DEPS_PREFIX/include" \
        -c "$PA_MPV_ROOT/vulkan_dlopen.c" -o "$BUILD_DIR/vulkan_dlopen.o" >&2 \
        || die "vulkan_dlopen.c did not compile"
    "${AR:-ar}" rcs "$DEPS_PREFIX/lib/libvulkan_dlopen.a" "$BUILD_DIR/vulkan_dlopen.o"
    # shellcheck disable=SC2016 # ${prefix} and friends are pkg-config variables
    {
        printf 'prefix=%s\nlibdir=${prefix}/lib\nincludedir=${prefix}/include\n\n' "$DEPS_PREFIX"
        printf 'Name: Vulkan-Loader\nDescription: opens libvulkan.so.1 on first use\n'
        printf 'Version: 1.4.%s\nLibs: -L${libdir} -lvulkan_dlopen -ldl\n' "$ver"
        printf 'Cflags: -I${includedir}\n'
    } > "$DEPS_PREFIX/lib/pkgconfig/vulkan.pc"
    build_glslang
}

build_glslang() {
    local src bdir="$BUILD_DIR/glslang" sysroot apple=()
    src="$(mpv_unpack glslang "$SRC_DIR")"
    rm -rf "$bdir"
    log "cmake: glslang"
    # Target, SDK and minimum OS come from T_CFLAGS (-target ... -isysroot);
    # CMake would add the host -arch: name the target one (same as -target).
    if [ "$T_OS" = darwin ]; then
        sysroot="$(apple_sysroot)"
        export SDKROOT="$sysroot"
        apple=(-DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB"
            -DCMAKE_OSX_SYSROOT="$sysroot" -DCMAKE_OSX_ARCHITECTURES="$T_CPU" -DCMAKE_OSX_DEPLOYMENT_TARGET="")
    fi
    cmake -S "$src" -B "$bdir" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$DEPS_PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_C_COMPILER="${CC:-cc}" -DCMAKE_CXX_COMPILER="${CXX:-c++}" \
        -DCMAKE_C_FLAGS="$T_CFLAGS" -DCMAKE_CXX_FLAGS="$T_CFLAGS" \
        -DCMAKE_EXE_LINKER_FLAGS="$T_LDFLAGS" ${apple[@]+"${apple[@]}"} \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF \
        -DENABLE_OPT=OFF -DENABLE_HLSL=OFF -DENABLE_GLSLANG_BINARIES=OFF -DENABLE_PCH=OFF \
        -DGLSLANG_TESTS=OFF -DBUILD_EXTERNAL=OFF -DGLSLANG_ENABLE_INSTALL=ON >&2 \
        || die "cmake configure failed for glslang"
    unset SDKROOT
    cmake --build "$bdir" -j "$(jobs)" >&2 || die "build failed for glslang"
    cmake --install "$bdir" >&2 || die "install failed for glslang"
}

# CMake for the MinGW cross build, installed statically into DEPS_PREFIX.
_mingw_cmake() { # <pkg> <src> args...
    local pkg="$1" src="$2" bdir; shift 2
    bdir="$BUILD_DIR/$pkg"
    rm -rf "$bdir"
    log "cmake: $pkg"
    cmake -S "$src" -B "$bdir" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$DEPS_PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_RC_COMPILER="$WINDRES" \
        -DCMAKE_AR="$(command -v "$AR")" -DCMAKE_RANLIB="$(command -v "$RANLIB")" \
        -DCMAKE_C_FLAGS="$T_CFLAGS" -DCMAKE_CXX_FLAGS="$T_CFLAGS" \
        -DBUILD_SHARED_LIBS=OFF "$@" >&2 || die "cmake configure failed for $pkg"
    cmake --build "$bdir" -j "$(jobs)" >&2 || die "build failed for $pkg"
    cmake --install "$bdir" >&2 || die "install failed for $pkg"
}

# Windows: the shader compilers of the Direct3D 11 renderer (PLAY-DSK-003).
# mpv and libplacebo look for "shaderc" and "spirv-cross-c-shared"; both names
# get a .pc file of our static libraries here. The static libstdc++ comes with
# the link of libmpv (build_mpv); naming it here brings its DLL in as well.
build_windows_d3d11() {
    [ "$T_OS" = windows ] || return 0
    local src cross pkg file dir pc="$DEPS_PREFIX/lib/pkgconfig"
    src="$(mpv_unpack shaderc "$SRC_DIR")"
    for pkg in glslang spirv_tools spirv_headers; do
        file="$(fetch "$pkg")"
        dir="$src/third_party/${pkg//_/-}"
        rm -rf "$dir"; mkdir -p "$dir"
        tar -xf "$file" -C "$dir" --strip-components=1
    done
    _mingw_cmake shaderc "$src" \
        -DSHADERC_SKIP_TESTS=ON -DSHADERC_SKIP_EXAMPLES=ON -DSHADERC_SKIP_EXECUTABLES=ON \
        -DSHADERC_SKIP_COPYRIGHT_CHECK=ON -DENABLE_GLSLANG_BINARIES=OFF -DENABLE_PCH=OFF \
        -DGLSLANG_TESTS=OFF -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_SKIP_TESTS=ON -DSPIRV_WERROR=OFF
    cross="$(mpv_unpack spirv_cross "$SRC_DIR")"
    _mingw_cmake spirv_cross "$cross" \
        -DSPIRV_CROSS_SHARED=OFF -DSPIRV_CROSS_STATIC=ON -DSPIRV_CROSS_CLI=OFF \
        -DSPIRV_CROSS_ENABLE_TESTS=OFF
    mkdir -p "$pc"
    # shellcheck disable=SC2016 # ${prefix} and friends are pkg-config variables
    {
        printf 'prefix=%s\nlibdir=${prefix}/lib\nincludedir=${prefix}/include\n\n' "$DEPS_PREFIX"
        printf 'Name: shaderc\nDescription: static shaderc with glslang and SPIRV-Tools\n'
        printf 'Version: %s\nLibs: -L${libdir} -lshaderc_combined\n' "$SHADERC_VERSION"
        printf 'Cflags: -I${includedir}\n'
    } > "$pc/shaderc.pc"
    # shellcheck disable=SC2016
    {
        printf 'prefix=%s\nlibdir=${prefix}/lib\nincludedir=${prefix}/include/spirv_cross\n\n' "$DEPS_PREFIX"
        printf 'Name: spirv-cross-c-shared\nDescription: static C API of SPIRV-Cross\n'
        printf 'Version: %s\nLibs: -L${libdir}' "$(sed -n 's/^Version: //p' "$pc/spirv-cross-c.pc" | head -n 1)"
        printf ' -lspirv-cross-%s' c hlsl msl cpp reflect glsl core
        printf '\nCflags: -I${includedir}\n'
    } > "$pc/spirv-cross-c-shared.pc"
}

# The EGL headers for mpv's d3d11-egl (PLAY-DSK-010).
install_egl_headers() {
    [ "$T_OS" = windows ] || return 0
    local src inc="$DEPS_PREFIX/include"
    src="$(mpv_unpack egl_headers "$SRC_DIR")"
    mkdir -p "$inc/EGL" "$inc/KHR"
    cp "$src"/api/EGL/*.h "$inc/EGL/"
    cp "$src"/api/KHR/*.h "$inc/KHR/"
    cp "$(fetch angle_header)" "$inc/EGL/eglext_angle.h"
}

build_libdisplay_info() {
    [ "$T_OS" = linux ] || return 0
    local src
    src="$(mpv_unpack libdisplay_info "$SRC_DIR")"
    _mpv_meson libdisplay_info "$src" static "$DEPS_PREFIX"
}

# check_dop.c against the header our patch 0010 adds (native targets only).
run_check_dop() { # <mpv source>
    local exe="$BUILD_DIR/check_dop"
    # T_CFLAGS names the SDK on macOS: without it clang has no <stdio.h> there.
    # shellcheck disable=SC2086 # intentional word splitting of flag lists
    "$CC" $T_CFLAGS -I"$1" "$PA_MPV_ROOT/check_dop.c" -o "$exe" || die "failed to compile check_dop.c"
    "$exe" >&2 || die "DoP check failed"
}

build_mpv() {
    local src
    src="$(mpv_unpack mpv "$SRC_DIR")"
    [ "$T_RUNNABLE" = 1 ] && run_check_dop "$src"
    # shellcheck disable=SC2206 # intentional word splitting of flag lists
    local flags=($MPV_LICENSE_FLAGS $MPV_COMMON_FLAGS $(mpv_target_flags) ${PA_MPV_EXTRA_FLAGS:-})
    assert_mpv_lgpl_flags "${flags[@]}"
    MPV_FLAGS="${flags[*]}"
    MPV_MACHINE_EXTRA="$BUILD_DIR/mpv-link.ini"
    write_mpv_link_file "$MPV_MACHINE_EXTRA"
    # mpv asks TOOLS/macos-sdk-version.py for "the macOS SDK" and links its
    # Objective-C with -isysroot <that SDK>: give it the target's SDK, so
    # iOS/tvOS builds never link against macOS (same path on macOS).
    # mpv defaults to b_lundef=false, which on Apple appends -undefined
    # dynamic_lookup after our flags: unresolved symbols (glslang,
    # PLAY-APL-013) linked "fine" and were NULL at run time.
    local lundef=()
    if [ "$T_OS" = darwin ]; then
        MACOS_SDK="$(apple_sysroot)"
        export MACOS_SDK
        lundef=(-Db_lundef=true)
    fi
    _mpv_meson mpv "$src" shared "$OUT_DIR" "${flags[@]}" ${lundef[@]+"${lundef[@]}"}
    MPV_MACHINE_EXTRA=""
    # Fail on the configured tree too (config.h), not only on our flag list.
    "$PA_MPV_ROOT/check-license.sh" --config "$BUILD_DIR/mpv" || die "licence check failed on configured mpv"
}

# media_kit's JNI helper for Android (MIT): one C++ file, built with the NDK
# like the upstream CMake project (log + android, 16 KB pages, static libc++).
build_android_helper() {
    [ "$T_OS" = android ] || return 0
    local src
    src="$(mpv_unpack mediakit_helper "$SRC_DIR")"
    log "build: libmediakitandroidhelper.so"
    # shellcheck disable=SC2086 # flag lists
    "$CXX" $T_CFLAGS -std=c++17 -shared \
        -o "$OUT_DIR/lib/libmediakitandroidhelper.so" "$src/app/src/main/cpp/native-lib.cpp" \
        $T_LDFLAGS -Wl,-soname,libmediakitandroidhelper.so -Wl,--no-undefined \
        -static-libstdc++ -llog -landroid >&2 || die "media_kit android helper build failed"
}

# Extra link arguments for libmpv, written to an additional meson machine file
# (it overrides c_link_args of the cross file / LDFLAGS).
write_mpv_link_file() { # <file>
    local args="$T_LDFLAGS"
    case "$T_OS" in
        # The library looks for the FFmpeg libraries next to itself. The C++
        # runtime for libplacebo's C++ parts (its static .pc does not list it):
        # system libstdc++ on Linux, static on MinGW, libc++ on macOS.
        # --exclude-libs: the static libass/freetype/harfbuzz/fribidi/libplacebo
        # stay private to libmpv. Exported, they would interpose the system
        # copies used by GTK, pango and fontconfig in the same process (PLAY-006).
        linux) args="$args -Wl,-rpath,\$ORIGIN -Wl,--no-undefined -Wl,--exclude-libs,ALL -lstdc++" ;;
        windows) args="$args -Wl,-Bstatic -lstdc++ -Wl,-Bdynamic" ;;
        # Apple: libplacebo's .pc does not carry the static glslang it was
        # built with (PLAY-APL-013), so name it here; -undefined,error makes a
        # missing symbol fail the link instead of a NULL call at run time.
        darwin) args="$args -L$DEPS_PREFIX/lib -lglslang -lSPIRV -lglslang-default-resource-limits \
-lc++ -Wl,-undefined,error"
            # ao_audiounit (iOS/tvOS) uses AVAudioSession, but mpv's meson
            # only links AudioToolbox and Foundation for it.
            case "$TARGET" in ios-*|tvos-*) args="$args -Wl,-framework,AVFoundation" ;; esac ;;
        # Unresolved symbols must fail the link, not the dlopen() on a phone.
        # libplacebo has C++ parts: link the NDK's static libc++ into libmpv.
        # --exclude-libs: the Rust runtime inside the static libdovi stays
        # private, not interposed with the app's own Rust library (pa-frb).
        android) args="$args -Wl,--no-undefined -Wl,--exclude-libs,libdovi.a -lc++_static -lc++abi" ;;
    esac
    local out="" w cflags=""
    for w in $args; do out="$out'$w', "; done
    {
        # mpv enables Objective-C on macOS (add_languages('objc')): the cross
        # file must name the compiler, with the same target and sysroot.
        if [ "$T_OS" = darwin ]; then
            for w in $T_CFLAGS; do cflags="$cflags'$w', "; done
            printf "[binaries]\nobjc = '%s'\n\n" "$CC"
        fi
        printf '[built-in options]\nc_link_args = [%s]\n' "${out%, }"
        if [ "$T_OS" = darwin ]; then
            printf 'objc_args = [%s]\nobjc_link_args = [%s]\n' "${cflags%, }" "${out%, }"
            printf 'cpp_link_args = [%s]\n' "${out%, }"
        fi
        # The EGL headers are not a package: mpv's checks need the path.
        if [ "$T_OS" = windows ]; then
            for w in $T_CFLAGS "-I$DEPS_PREFIX/include"; do cflags="$cflags'$w', "; done
            printf 'c_args = [%s]\n' "${cflags%, }"
        fi
    } > "$1"
}
