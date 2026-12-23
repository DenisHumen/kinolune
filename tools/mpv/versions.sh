# SPDX-License-Identifier: MPL-2.0
#
# Pinned upstream sources for the LGPL libmpv build (PLAY-002), on top of the
# FFmpeg sources pinned in tools/ffmpeg/versions.sh. Every tarball is verified
# against its SHA-256 before use. Same format: <PKG>_VERSION, _URL, _SHA256, _LICENSE.
#
# GitHub archive tarballs are used where upstream publishes no release tarball;
# their contents are stable and pinned by hash like any other download.

MPV_VERSION=0.42.0
MPV_URL="https://github.com/mpv-player/mpv/archive/v${MPV_VERSION}/mpv-${MPV_VERSION}.tar.gz"
MPV_SHA256=bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd
# LGPL-2.1-or-later only with -Dgpl=false (the default build is GPL-2.0-or-later).
MPV_LICENSE="LGPL-2.1-or-later"

# mpv 0.42 requires libplacebo >= 7.387.0.
LIBPLACEBO_VERSION=7.387.0
LIBPLACEBO_URL="https://github.com/haasn/libplacebo/archive/v${LIBPLACEBO_VERSION}/libplacebo-${LIBPLACEBO_VERSION}.tar.gz"
LIBPLACEBO_SHA256=f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5
LIBPLACEBO_LICENSE="LGPL-2.1-or-later"

# libplacebo's git submodules (3rdparty/), missing from its archive tarball.
# glad generates the OpenGL loader at build time; jinja2 and markupsafe are
# its Python dependencies (build-time only, nothing of them is shipped);
# fast_float is a header-only library compiled into libplacebo.
GLAD_VERSION=2.0.8
GLAD_URL="https://github.com/Dav1dde/glad/archive/v${GLAD_VERSION}/glad-${GLAD_VERSION}.tar.gz"
GLAD_SHA256=44f06f9195427c7017f5028d0894f57eb216b0a8f7c4eda7ce883732aeb2d0fc
GLAD_LICENSE="MIT (generator); generated loader: CC0-1.0 / Apache-2.0"

JINJA_VERSION=3.1.6
JINJA_URL="https://github.com/pallets/jinja/releases/download/${JINJA_VERSION}/jinja2-${JINJA_VERSION}.tar.gz"
JINJA_SHA256=0137fb05990d35f1275a587e9aee6d56da821fc83491a0fb838183be43f66d6d
JINJA_LICENSE="BSD-3-Clause (build-time only)"

MARKUPSAFE_VERSION=3.0.3
MARKUPSAFE_URL="https://github.com/pallets/markupsafe/releases/download/${MARKUPSAFE_VERSION}/markupsafe-${MARKUPSAFE_VERSION}.tar.gz"
MARKUPSAFE_SHA256=722695808f4b6457b320fdc131280796bdceb04ab50fe1795cd540799ebe1698
MARKUPSAFE_LICENSE="BSD-3-Clause (build-time only)"

FAST_FLOAT_VERSION=8.1.0
FAST_FLOAT_URL="https://github.com/fastfloat/fast_float/archive/v${FAST_FLOAT_VERSION}/fast_float-${FAST_FLOAT_VERSION}.tar.gz"
FAST_FLOAT_SHA256=4bfabb5979716995090ce68dce83f88f99629bc17ae280eae79311c5340143e1
FAST_FLOAT_LICENSE="MIT OR Apache-2.0 OR BSL-1.0"

# Vulkan headers: libplacebo always compiles src/vulkan/stubs.c, which includes
# <vulkan/vulkan.h>, even with -Dvulkan=disabled. Headers only (declarations),
# pinned to the submodule commit of libplacebo v7.387.0 (Vulkan 1.4.345).
VULKAN_HEADERS_VERSION=74d8a6cb930c68ef617b202c3ff3c59d919e086b
VULKAN_HEADERS_URL="https://github.com/KhronosGroup/Vulkan-Headers/archive/${VULKAN_HEADERS_VERSION}/Vulkan-Headers-${VULKAN_HEADERS_VERSION}.tar.gz"
VULKAN_HEADERS_SHA256=75967a8288ff16044a86d1af462b96d2e75c435937efb75f2bb4102ab0382f29
VULKAN_HEADERS_LICENSE="Apache-2.0 OR MIT"

# libdisplay-info (Linux only): mpv's DRM code (needed for vaapi-drm, i.e.
# VA-API without an X11/Wayland display) requires it. Linked statically: the
# distros ship incompatible sonames (.so.1 / .so.2). Its generated PNP ID table
# comes from hwdata's pnp.ids, used under the XFree86-1.0 option of hwdata's
# "GPL-2.0-or-later OR XFree86-1.0" licence.
LIBDISPLAY_INFO_VERSION=0.3.0
LIBDISPLAY_INFO_URL="https://gitlab.freedesktop.org/emersion/libdisplay-info/-/releases/${LIBDISPLAY_INFO_VERSION}/downloads/libdisplay-info-${LIBDISPLAY_INFO_VERSION}.tar.xz"
LIBDISPLAY_INFO_SHA256=6ae77cd937f9cf7d1321d35c116062c4911e8447010a6a713ac4286f7a9d5987
LIBDISPLAY_INFO_LICENSE="MIT (PNP ID data: XFree86-1.0)"

# media_kit's JNI helper (libmediakitandroidhelper.so), loaded by media_kit on
# Android next to libmpv.so. Built from source here so that the whole Android
# .so set comes from this recipe and media_kit's prebuilt libmpv is not needed.
MEDIAKIT_HELPER_VERSION=42054e5d479f39ccbb0ae604862e2bcaf59b74c2
MEDIAKIT_HELPER_URL="https://github.com/media-kit/media-kit-android-helper/archive/${MEDIAKIT_HELPER_VERSION}/media-kit-android-helper-${MEDIAKIT_HELPER_VERSION}.tar.gz"
MEDIAKIT_HELPER_SHA256=53ea71476d1cbc9a5d63d4898c6b027af4ccb6525800c7b42e267e6128652423
MEDIAKIT_HELPER_LICENSE="MIT"

# PLAY-APL-013: Apple targets render with vo=gpu-next over Vulkan (MoltenVK).
# glslang compiles libplacebo's shaders to SPIR-V; linked statically into
# libmpv (on Windows as a part of shaderc, below). Licence: BSD-3/BSD-2/MIT/Apache-2.0 plus the Bison parser skeleton
# under GPL-3.0 *with the Bison exception* (the generated parser may be
# distributed under any terms), see its LICENSE.txt and docs/adr.
GLSLANG_VERSION=16.6.0
GLSLANG_URL="https://github.com/KhronosGroup/glslang/archive/${GLSLANG_VERSION}/glslang-${GLSLANG_VERSION}.tar.gz"
GLSLANG_SHA256=9c09b901149c729df745057dafa815278aaa101b84d2b6e14f16a42de52f97f2
GLSLANG_LICENSE="BSD-3-Clause AND BSD-2-Clause AND MIT AND Apache-2.0 AND GPL-3.0-or-later WITH Bison-exception-2.2"

# PLAY-DSK-003: Windows renders HDR with vo=gpu-next over Direct3D 11. mpv and
# libplacebo compile their GLSL to SPIR-V with shaderc (glslang above, with the
# SPIRV-Tools optimizer) and turn it into HLSL with SPIRV-Cross. All of it is
# static inside libmpv, Windows only. SPIRV-Tools and SPIRV-Headers are the
# commits of shaderc's own DEPS file.
SHADERC_VERSION=2026.5
SHADERC_URL="https://github.com/google/shaderc/archive/v${SHADERC_VERSION}/shaderc-${SHADERC_VERSION}.tar.gz"
SHADERC_SHA256=3fc77a44b18ab866009575675fb0cfd0c2953677d78d78e99b787f898c8b0d4b
SHADERC_LICENSE="Apache-2.0"

SPIRV_TOOLS_VERSION=bae21b0eccf2959ae63addd37723403a30eb1070
SPIRV_TOOLS_URL="https://github.com/KhronosGroup/SPIRV-Tools/archive/${SPIRV_TOOLS_VERSION}/SPIRV-Tools-${SPIRV_TOOLS_VERSION}.tar.gz"
SPIRV_TOOLS_SHA256=a8dc95612d2d8f75b3b5a71030043f3bfb72e5038c446d6ca49a997b50482521
SPIRV_TOOLS_LICENSE="Apache-2.0"

SPIRV_HEADERS_VERSION=fb1379425b16e58dcbdda7be0f8604a7f5cdce78
SPIRV_HEADERS_URL="https://github.com/KhronosGroup/SPIRV-Headers/archive/${SPIRV_HEADERS_VERSION}/SPIRV-Headers-${SPIRV_HEADERS_VERSION}.tar.gz"
SPIRV_HEADERS_SHA256=392a1bdee677e72186fa1bebca50231bc66a3c266ea3288a8aec5f2ff61e0074
SPIRV_HEADERS_LICENSE="MIT (headers)"

SPIRV_CROSS_VERSION=vulkan-sdk-1.4.370.0
SPIRV_CROSS_URL="https://github.com/KhronosGroup/SPIRV-Cross/archive/${SPIRV_CROSS_VERSION}/SPIRV-Cross-${SPIRV_CROSS_VERSION}.tar.gz"
SPIRV_CROSS_SHA256=b18cbcbc564ba21853e2d77956de949157cf70cf50928a7f97a5287e70494093
SPIRV_CROSS_LICENSE="Apache-2.0"

# EGL headers, Windows only (PLAY-DSK-010): mpv takes a decoded frame into the
# app's OpenGL ES (ANGLE's libEGL.dll, loaded at run time) without a copy
# through system memory. Declarations only, nothing of them is linked.
EGL_HEADERS_VERSION=aa39a34729e6d20b0b982e279c351976a5c91075
EGL_HEADERS_URL="https://github.com/KhronosGroup/EGL-Registry/archive/${EGL_HEADERS_VERSION}/EGL-Registry-${EGL_HEADERS_VERSION}.tar.gz"
EGL_HEADERS_SHA256=30de85cedb5be74632ac283c9a645705016e2779845fc4e15d8bea0dd0ad44c4
EGL_HEADERS_LICENSE="Apache-2.0 AND MIT (headers)"

ANGLE_HEADER_VERSION=191ce2f28c96e592534fe14206c32235b356fe47
ANGLE_HEADER_URL="https://raw.githubusercontent.com/google/angle/${ANGLE_HEADER_VERSION}/include/EGL/eglext_angle.h"
ANGLE_HEADER_SHA256=19067ae1c632f194859591f173cb8bc2db562489847b118fc7e61f3ef8831435
ANGLE_HEADER_LICENSE="BSD-3-Clause (header)"

# MoltenVK (Vulkan on Metal), Apple targets only: the static library of the
# official Khronos release (no private APIs), linked into libmpv. Used by
# Apple targets only, but the release tarball itself goes into the
# corresponding-source bundle (`build.sh sources`) like every other input
# recorded in BUILDINFO.txt, so a relink never depends on upstream hosting.
MOLTENVK_VERSION=1.4.2
MOLTENVK_URL="https://github.com/KhronosGroup/MoltenVK/releases/download/v${MOLTENVK_VERSION}/MoltenVK-all.tar"
MOLTENVK_SHA256=562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276
MOLTENVK_LICENSE="Apache-2.0"

# PLAY-014: libdovi (Dolby Vision RPU parser, Rust, crate dolby_vision of
# dovi_tool) as a static library inside libplacebo (-Dlibdovi=enabled): it
# reads the per-scene brightness (L1) of profile 5/8 RPUs for libplacebo's
# tone mapping. The crate tarball carries upstream's Cargo.lock, so every
# Rust dependency is pinned by its crates.io checksum (cargo --locked).
LIBDOVI_VERSION=3.4.0
LIBDOVI_URL="https://static.crates.io/crates/dolby_vision/dolby_vision-${LIBDOVI_VERSION}.crate"
LIBDOVI_SHA256=9a5f4ca7214c0353837ad9f9f7ac48df4da212aa0333b1adf5a515f1bae1e171
LIBDOVI_LICENSE="MIT"

# Build tools for libdovi (not shipped, not part of the source bundle): the
# Rust toolchain of the workspace (rust-toolchain.toml), installed by rustup
# into the build tree, and cargo-c (prebuilt release binaries) for the static
# library, its header and dovi.pc. Hashes per build host.
RUST_VERSION=1.99.0
RUSTUP_VERSION=1.29.3
RUSTUP_SHA256_X86_64_LINUX=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
RUSTUP_SHA256_AARCH64_LINUX=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
RUSTUP_SHA256_AARCH64_DARWIN=63752a1919a3a4793173ec70f8f212621a7ce38ba6a246095984482f4de20f9f
CARGO_C_VERSION=0.10.28
CARGO_C_SHA256_X86_64_LINUX=debde8114216946e3f48cd8ec0c92e79734ec728baacd73e99d2889b56f18b3b
CARGO_C_SHA256_AARCH64_LINUX=8a04c74e5e430a8d508142cdbe6174583b9f268f16904484484d75bbffcb01c0
CARGO_C_SHA256_AARCH64_DARWIN=6fe6bafcf55d357eed1afa7c2114a793d264993898f60d46e4bef4558b2b2ed4

# Packages added by this build (FFmpeg and its deps come from tools/ffmpeg).
PA_MPV_PACKAGES="glad jinja markupsafe fast_float vulkan_headers glslang shaderc spirv_tools spirv_headers spirv_cross egl_headers angle_header libdovi libplacebo libdisplay_info mpv mediakit_helper"
# Binary inputs of Apple targets (not sources; still packed into the source
# bundle, see MOLTENVK_* above).
PA_MPV_APPLE_BINARIES="moltenvk"
