<!-- SPDX-License-Identifier: MPL-2.0 -->
<!-- Сгенерировано: python3 tools/legal/licence_audit.py report — руками не править. -->

# Лицензии зависимостей (сгенерированная таблица)

Политика, чек-лист ассетов и решения — в [`licence-audit.md`](licence-audit.md) (LEGAL-009). Эта таблица — снимок на момент генерации; в каждом релизе свежая версия и тексты лицензий Rust-крейтов кладутся в `kinolune-<версия>-licenses.tar.gz`. Cargo.lock: `f1d0a39a43ca`.

## Сводка

| Группа | Сколько | Лицензии |
|---|---|---|
| Rust: В приложениях (pa-frb, pa-ffi) | 664 | MIT OR Apache-2.0 — 354, MIT — 120, Apache-2.0 OR MIT — 89, Unicode-3.0 — 18, Zlib OR Apache-2.0 OR MIT — 10, MPL-2.0 — 9, Apache-2.0 — 8, Unlicense OR MIT — 6, Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT — 5, BSD-3-Clause — 5, ISC — 5, Apache-2.0 OR ISC OR MIT — 3, MIT OR Apache-2.0 OR Zlib — 3, Unlicense — 3, Zlib — 3, (MIT OR Apache-2.0) AND Unicode-3.0 — 2, BSD-2-Clause OR Apache-2.0 OR MIT — 2, BSD-3-Clause OR MIT OR Apache-2.0 — 2, CDLA-Permissive-2.0 — 2, MIT OR Apache-2.0 OR LGPL-2.1-or-later — 2, (MIT OR Apache-2.0) AND IJG — 1, 0BSD OR MIT OR Apache-2.0 — 1, Apache-2.0 (license-file) — 1, Apache-2.0 AND ISC — 1, Apache-2.0 OR BSL-1.0 — 1, BSD-2-Clause — 1, BSD-2-Clause OR MIT OR Apache-2.0 — 1, CC0-1.0 — 1, CC0-1.0 OR Apache-2.0 OR Apache-2.0 WITH LLVM-exception — 1, CC0-1.0 OR MIT-0 OR Apache-2.0 — 1, MIT OR Apache-2.0 OR BSD-1-Clause — 1, MIT OR BSD-3-Clause — 1, MIT OR Zlib OR Apache-2.0 — 1 |
| Rust: Только в сервере (pa-server) | 12 | MIT OR Apache-2.0 — 7, MIT — 4, MIT AND BSD-3-Clause — 1 |
| Rust: Только сборка, тесты и инструменты | 43 | MIT OR Apache-2.0 — 21, MIT — 13, Apache-2.0 OR MIT — 6, Apache-2.0 — 2, MIT-0 — 1 |
| Dart/Flutter: пакеты pub.dev | 201 | BSD-3-Clause — 137, MIT — 49, Apache-2.0 — 6, Apache-2.0 AND BSD-3-Clause — 3, MPL-2.0 — 2, Apache-2.0 AND MIT AND BSD-3-Clause — 1, BSD-2-Clause — 1, MIT AND BSD-3-Clause — 1, MIT AND Zlib AND BSD-3-Clause — 1 |
| Нативные библиотеки | 33 | Apache-2.0 — 5, LGPL-2.1-or-later — 5, MIT — 4, BSD-2-Clause — 2, BSD-3-Clause — 2, BSD-3-Clause (build-time only) — 2, Apache-2.0 AND MIT (headers) — 1, Apache-2.0 OR MIT — 1, BSD-3-Clause (header) — 1, BSD-3-Clause AND BSD-2-Clause AND MIT AND Apache-2.0 AND GPL-3.0-or-later WITH Bison-exception-2.2 — 1, FTL — 1, GPL-3.0-or-later WITH GCC-exception-3.1 — 1, ISC — 1, LicenseRef-MSVC-Redistributable — 1, MIT (PNP ID data: XFree86-1.0) — 1, MIT (generator); generated loader: CC0-1.0 / Apache-2.0 — 1, MIT (headers) — 1, MIT OR Apache-2.0 OR BSL-1.0 — 1, Zlib — 1 |
| Референсы `LicenseRef-Reference-Only` | 3 | только в `docs/design/references/`, в сборки не входят |

## Нативные библиотеки

| Компонент | Версия | Лицензия | Рецепт | Где поставляется |
|---|---|---|---|---|
| ffmpeg | 9.0.2 | LGPL-2.1-or-later | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| dav1d | 1.5.4 | BSD-2-Clause | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| libass | 0.17.5 | ISC | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| fribidi | 1.0.18 | LGPL-2.1-or-later | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| harfbuzz | 15.1.0 | MIT | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| freetype | 2.15.0 | FTL | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| zlib | 1.4 | Zlib | `tools/ffmpeg/versions.sh` | приложения: Android, Linux, Windows, macOS (FFmpeg и зависимости libmpv); сервер (Docker, только FFmpeg) |
| mpv | 0.42.0 | LGPL-2.1-or-later | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| libplacebo | 7.387.0 | LGPL-2.1-or-later | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| glad | 2.0.8 | MIT (generator); generated loader: CC0-1.0 / Apache-2.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| jinja | 3.1.6 | BSD-3-Clause (build-time only) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| markupsafe | 3.0.3 | BSD-3-Clause (build-time only) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| fast-float | 8.1.0 | MIT OR Apache-2.0 OR BSL-1.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| vulkan-headers | 74d8a6cb930c | Apache-2.0 OR MIT | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| libdisplay-info | 0.3.0 | MIT (PNP ID data: XFree86-1.0) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| mediakit-helper | 42054e5d479f | MIT | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| glslang | 16.6.0 | BSD-3-Clause AND BSD-2-Clause AND MIT AND Apache-2.0 AND GPL-3.0-or-later WITH Bison-exception-2.2 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| shaderc | 2026.5 | Apache-2.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| spirv-tools | bae21b0eccf2 | Apache-2.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| spirv-headers | fb1379425b16 | MIT (headers) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| spirv-cross | vulkan-sdk-1 | Apache-2.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| egl-headers | aa39a34729e6 | Apache-2.0 AND MIT (headers) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| angle-header | 191ce2f28c96 | BSD-3-Clause (header) | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| moltenvk | 1.4.2 | Apache-2.0 | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| libdovi | 3.4.0 | MIT | `tools/mpv/versions.sh` | приложения: Android, Linux, Windows, macOS (libmpv); build-time пакеты не поставляются |
| libsmb2 | 7.0.0 | LGPL-2.1-or-later | `tools/libsmb2/versions.sh` | приложения: все платформы (SMB-источники, загружается в рантайме) |
| media3 | 1.11.1 | Apache-2.0 | `tools/media3-ffmpeg/versions.sh` | Android (Media3 и его FFmpeg-расширение для звука) |
| flutter-engine | — | BSD-3-Clause | `Flutter SDK` | приложения на Flutter (Android, Linux, Windows, macOS) |
| angle | — | BSD-3-Clause | `ANGLE (libEGL.dll, libGLESv2.dll)` | Windows |
| vc-runtime | — | LicenseRef-MSVC-Redistributable | `Microsoft Visual C++ Redistributable` | Windows (условия распространения Microsoft разрешают класть рядом с программой) |
| openh264 | — | BSD-2-Clause | `Alpine (собирается из исходников), tools/ffmpeg/server.sh` | сервер (Docker). Патентная лицензия Cisco на H.264 к этой сборке не относится — решение владельца, ADR-0191 |
| libva, libdrm | — | MIT | `Alpine, tools/ffmpeg/server.sh` | сервер (Docker) |
| libstdc++, libgcc_s | — | GPL-3.0-or-later WITH GCC-exception-3.1 | `Alpine, tools/ffmpeg/server.sh` | сервер (Docker, рантайм OpenH264) |

## Dart и Flutter

Flutter SDK (`flutter`, `flutter_localizations`, `sky_engine` и др.) — BSD-3-Clause; наши пакеты из `clients/flutter/packages` — MPL-2.0 (кроме форков media_kit — MIT, см. `REUSE.toml`).

| Пакет | Версия | Лицензия | Зависимость | Lock-файлы |
|---|---|---|---|---|
| _fe_analyzer_shared | 111.0.0 | BSD-3-Clause | transitive | pa_library |
| analyzer | 14.7.0 | BSD-3-Clause | transitive | pa_library |
| android_file_picker | 2.1.6 | MIT | transitive | app |
| archive | 4.7.1 | MIT AND Zlib AND BSD-3-Clause | transitive | app |
| args | 2.7.0 | BSD-3-Clause | transitive | app, pa_library |
| async | 2.13.1 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| audio_metadata_reader | 1.8.1 | MIT | transitive | app, pa_library |
| boolean_selector | 2.1.2 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| build_cli_annotations | 2.1.1 | MIT | transitive | app, pa_library |
| camera | 0.12.2 | BSD-3-Clause | transitive | app |
| camera_android_camerax | 0.7.6+1 | BSD-3-Clause | transitive | app |
| camera_avfoundation | 0.11.1 | BSD-3-Clause | transitive | app |
| camera_platform_interface | 2.15.0 | BSD-3-Clause | transitive | app |
| camera_web | 0.3.6 | BSD-3-Clause | transitive | app |
| characters | 1.4.1 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| charset | 2.0.1 | Apache-2.0 | transitive | app, pa_library |
| cli_config | 0.2.0 | BSD-3-Clause | transitive | pa_library |
| cli_util | 0.6.0 | BSD-3-Clause | transitive | app, pa_library |
| clock | 1.1.3 | Apache-2.0 | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| code_assets | 2.2.0 | BSD-3-Clause | transitive | app, pa_library |
| collection | 1.19.1 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| connectivity_plus | 7.3.2 | BSD-3-Clause | direct main | app |
| connectivity_plus_platform_interface | 2.1.0 | BSD-3-Clause | transitive | app |
| convert | 3.1.2 | BSD-3-Clause | transitive | pa_library |
| coverage | 1.16.0 | BSD-3-Clause | transitive | pa_library |
| cross_file | 0.3.5+5 | BSD-3-Clause | transitive | app |
| crypto | 3.0.8 | BSD-3-Clause | transitive | app, pa_library |
| cupertino_icons | 1.0.9 | MIT | direct main | app |
| cupertino_ui | 1.1.6 | BSD-3-Clause | direct main | app |
| dbus | 0.8.1 | MPL-2.0 | direct main | app |
| desktop_drop | 0.8.0 | Apache-2.0 | direct main | app |
| equatable | 3.0.0 | MIT | transitive | pa_store_billing_revenuecat |
| fake_async | 1.3.3 | Apache-2.0 | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| ffi | 2.2.0 | BSD-3-Clause | direct main | app, pa_library |
| ffi_leak_tracker | 0.1.2 | BSD-3-Clause | transitive | app |
| file | 7.0.1 | BSD-3-Clause | transitive | app, pa_library |
| file_picker | 13.3.3 | MIT | direct main | app |
| file_picker_darwin | 2.5.1 | MIT | transitive | app |
| file_picker_linux | 2.0.4 | MIT | direct main | app |
| file_picker_platform_interface | 4.2.0 | MIT | direct main | app |
| file_picker_web | 4.2.1 | MIT | transitive | app |
| file_selector_linux | 0.9.4+1 | BSD-3-Clause | direct main | app |
| file_selector_macos | 0.9.5+2 | BSD-3-Clause | transitive | app |
| file_selector_platform_interface | 2.7.0 | BSD-3-Clause | direct main | app |
| file_selector_windows | 0.9.3+6 | BSD-3-Clause | transitive | app |
| fixnum | 1.1.1 | BSD-3-Clause | transitive | app |
| flutter_lints | 6.0.0 | BSD-3-Clause | direct dev | app, pa_store_billing_native, pa_store_billing_revenuecat |
| flutter_local_notifications | 23.0.2 | BSD-3-Clause | direct main | app |
| flutter_local_notifications_linux | 9.0.0 | BSD-3-Clause | transitive | app |
| flutter_local_notifications_platform_interface | 13.0.0 | BSD-3-Clause | transitive | app |
| flutter_local_notifications_web | 2.0.0 | BSD-3-Clause | transitive | app |
| flutter_local_notifications_windows | 4.0.1 | BSD-3-Clause | transitive | app |
| flutter_plugin_android_lifecycle | 2.0.35 | BSD-3-Clause | transitive | app |
| flutter_rust_bridge | 2.13.0 | MIT | direct main | app, pa_library |
| flutter_rust_bridge_hooks | 2.13.0 | MIT | transitive | app, pa_library |
| flutter_secure_storage | 11.2.0 | BSD-3-Clause | direct main | app |
| flutter_secure_storage_darwin | 0.4.3 | BSD-3-Clause | transitive | app |
| flutter_secure_storage_linux | 3.0.3 | BSD-3-Clause | transitive | app |
| flutter_secure_storage_platform_interface | 2.1.1 | BSD-3-Clause | transitive | app |
| flutter_secure_storage_web | 2.1.1 | BSD-3-Clause | transitive | app |
| flutter_secure_storage_windows | 4.2.2 | BSD-3-Clause | transitive | app |
| flutter_svg | 2.4.0 | MIT | direct main | app |
| flutter_zxing | 3.1.1 | MIT | direct main | app |
| frontend_server_client | 4.2.0 | BSD-3-Clause | transitive | pa_library |
| gamepads | 0.1.15 | MIT | direct main | app |
| gamepads_darwin | 0.1.4 | MIT | transitive | app |
| gamepads_linux | 0.1.4 | MIT | transitive | app |
| gamepads_platform_interface | 0.1.4 | MIT | transitive | app |
| gamepads_web | 0.1.3 | MIT | transitive | app |
| gamepads_windows | 0.3.3 | MIT | transitive | app |
| glob | 2.2.0 | BSD-3-Clause | transitive | app, pa_library |
| hooks | 2.2.0 | BSD-3-Clause | transitive | app, pa_library |
| http | 1.6.0 | BSD-3-Clause | transitive | app, pa_library |
| http_multi_server | 3.2.3 | BSD-3-Clause | transitive | pa_library |
| http_parser | 4.1.2 | BSD-3-Clause | transitive | app, pa_library |
| image | 4.12.0 | Apache-2.0 AND MIT AND BSD-3-Clause | transitive | app |
| image_picker | 1.2.4 | Apache-2.0 AND BSD-3-Clause | transitive | app |
| image_picker_android | 0.8.13+25 | Apache-2.0 AND BSD-3-Clause | transitive | app |
| image_picker_for_web | 3.1.1 | BSD-3-Clause | transitive | app |
| image_picker_ios | 0.8.13+15 | Apache-2.0 AND BSD-3-Clause | transitive | app |
| image_picker_linux | 0.2.2 | BSD-3-Clause | transitive | app |
| image_picker_macos | 0.2.2+1 | BSD-3-Clause | transitive | app |
| image_picker_platform_interface | 2.11.2 | BSD-3-Clause | transitive | app |
| image_picker_windows | 0.2.2 | BSD-3-Clause | transitive | app |
| in_app_purchase_platform_interface | 1.4.1 | BSD-3-Clause | direct main | pa_store_billing_native |
| in_app_purchase_storekit | 0.4.17+1 | BSD-3-Clause | direct main | pa_store_billing_native |
| intl | 0.20.3 | BSD-3-Clause | direct main | app, pa_library |
| io | 1.1.0 | BSD-3-Clause | transitive | pa_library |
| jni | 1.1.2 | BSD-3-Clause | transitive | app |
| jni_flutter | 1.0.4+1 | BSD-3-Clause | transitive | app |
| jni_util | 1.0.0 | BSD-3-Clause | transitive | app |
| json_annotation | 4.12.0 | BSD-3-Clause | transitive | pa_store_billing_native |
| leak_tracker | 11.0.2 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| leak_tracker_flutter_testing | 3.0.10 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| leak_tracker_testing | 3.0.2 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| lints | 6.1.0 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| listen | 1.0.1 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| logging | 1.3.0 | BSD-3-Clause | transitive | app, pa_library |
| matcher | 0.12.20 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| material_color_utilities | 0.13.0 | Apache-2.0 | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| material_ui | 1.11.0 | BSD-3-Clause | direct main | app |
| media_kit | 1.2.6 | MIT | transitive | app |
| media_kit_libs_linux | 1.2.1 | MIT | transitive | app |
| meta | 1.19.0 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| mime | 2.1.0 | BSD-3-Clause | transitive | app, pa_library |
| native_toolchain_c | 0.19.6 | BSD-3-Clause | transitive | app, pa_library |
| native_toolchain_rust | 1.0.7 | MIT | transitive | app, pa_library |
| nm | 0.6.0 | MPL-2.0 | transitive | app |
| node_preamble | 2.0.2 | MIT AND BSD-3-Clause | transitive | pa_library |
| objective_c | 9.6.4 | BSD-3-Clause | transitive | app |
| package_config | 3.0.0 | BSD-3-Clause | transitive | app, pa_library |
| package_info_plus | 10.2.2 | BSD-3-Clause | direct main | app |
| package_info_plus_platform_interface | 4.1.0 | BSD-3-Clause | transitive | app |
| path | 1.9.1 | BSD-3-Clause | direct main | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| path_parsing | 1.1.0 | MIT | transitive | app |
| path_provider | 2.1.6 | BSD-3-Clause | direct main | app |
| path_provider_android | 2.3.1 | BSD-3-Clause | transitive | app |
| path_provider_foundation | 2.6.0 | BSD-3-Clause | transitive | app |
| path_provider_linux | 2.2.2 | BSD-3-Clause | transitive | app |
| path_provider_platform_interface | 2.1.3 | BSD-3-Clause | transitive | app |
| path_provider_windows | 2.3.0 | BSD-3-Clause | transitive | app |
| permission_handler | 13.0.2 | MIT | direct main | app |
| permission_handler_android | 14.1.1 | MIT | transitive | app |
| permission_handler_apple | 9.6.5 | MIT | transitive | app |
| permission_handler_html | 0.1.4+1 | MIT | transitive | app |
| permission_handler_platform_interface | 4.4.1 | MIT | transitive | app |
| permission_handler_windows | 0.2.4 | MIT | transitive | app |
| petitparser | 7.1.0 | MIT | transitive | app, pa_library |
| platform | 3.2.0 | BSD-3-Clause | transitive | app, pa_library |
| plugin_platform_interface | 2.1.8 | BSD-3-Clause | transitive | app, pa_store_billing_native |
| pool | 1.5.3 | BSD-3-Clause | transitive | pa_library |
| posix | 6.5.4 | MIT | transitive | app |
| process | 5.0.6 | BSD-3-Clause | transitive | app, pa_library |
| pub_semver | 2.2.1 | BSD-3-Clause | transitive | app, pa_library |
| purchases_flutter | 12.1.0 | MIT | direct main | pa_store_billing_revenuecat |
| qr | 4.0.1 | BSD-3-Clause | direct main | app |
| record_use | 1.1.1 | BSD-3-Clause | transitive | app, pa_library |
| safe_local_storage | 2.0.7 | MIT | transitive | app |
| shelf | 1.4.3 | BSD-3-Clause | transitive | pa_library |
| shelf_packages_handler | 3.0.2 | BSD-3-Clause | transitive | pa_library |
| shelf_static | 1.2.0 | BSD-3-Clause | transitive | pa_library |
| shelf_web_socket | 3.0.0 | BSD-3-Clause | transitive | pa_library |
| source_map_stack_trace | 2.1.2 | BSD-3-Clause | transitive | pa_library |
| source_maps | 0.10.14 | BSD-3-Clause | transitive | pa_library |
| source_span | 1.10.2 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| sqlite3 | 3.9.1 | MIT | transitive | app, pa_library |
| stack_trace | 1.12.2 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| stream_channel | 2.1.4 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| stream_transform | 2.1.2 | BSD-3-Clause | transitive | app |
| string_scanner | 1.4.1 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| sync_http | 0.3.1 | BSD-3-Clause | transitive | app |
| synchronized | 3.6.1+1 | MIT | transitive | app |
| term_glyph | 1.2.2 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| test | 1.33.0 | BSD-3-Clause | direct dev | pa_library |
| test_api | 0.7.14 | BSD-3-Clause | transitive | app, pa_store_billing_native, pa_store_billing_revenuecat |
| test_api | 0.7.15 | BSD-3-Clause | transitive | pa_library |
| test_core | 0.6.21 | BSD-3-Clause | transitive | pa_library |
| timezone | 0.11.2 | BSD-2-Clause | transitive | app |
| toml | 0.18.0 | MIT | transitive | app, pa_library |
| typed_data | 1.4.0 | BSD-3-Clause | transitive | app, pa_library |
| universal_platform | 1.1.0 | MIT | transitive | app |
| uri_parser | 3.0.2 | MIT | transitive | app |
| url_launcher | 6.3.3 | BSD-3-Clause | direct main | app |
| url_launcher_android | 6.3.33 | BSD-3-Clause | transitive | app |
| url_launcher_ios | 6.4.2 | BSD-3-Clause | transitive | app |
| url_launcher_linux | 3.2.3 | BSD-3-Clause | transitive | app |
| url_launcher_macos | 3.2.6 | BSD-3-Clause | transitive | app |
| url_launcher_platform_interface | 2.3.2 | BSD-3-Clause | transitive | app |
| url_launcher_web | 2.4.3 | BSD-3-Clause | transitive | app |
| url_launcher_windows | 3.1.6 | BSD-3-Clause | transitive | app |
| uuid | 4.6.0 | MIT | transitive | app |
| vector_graphics | 1.3.1 | BSD-3-Clause | transitive | app |
| vector_graphics_codec | 1.2.0 | BSD-3-Clause | transitive | app |
| vector_graphics_compiler | 1.3.6 | BSD-3-Clause | transitive | app |
| vector_math | 2.4.3 | BSD-3-Clause | transitive | app |
| vector_math | 2.4.4 | BSD-3-Clause | transitive | pa_store_billing_native, pa_store_billing_revenuecat |
| vm_service | 15.4.0 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_native, pa_store_billing_revenuecat |
| wakelock_plus | 1.8.2 | BSD-3-Clause | transitive | app |
| wakelock_plus_platform_interface | 1.7.0 | BSD-3-Clause | transitive | app |
| watcher | 1.2.1 | BSD-3-Clause | transitive | pa_library |
| web | 1.1.2 | BSD-3-Clause | transitive | app, pa_library, pa_store_billing_revenuecat |
| web_socket | 1.0.1 | BSD-3-Clause | transitive | pa_library |
| web_socket_channel | 3.0.3 | BSD-3-Clause | transitive | pa_library |
| webdriver | 3.2.0 | Apache-2.0 | transitive | app |
| webkit_inspection_protocol | 1.2.1 | BSD-3-Clause | transitive | pa_library |
| webview_flutter | 4.14.1 | BSD-3-Clause | direct main | app |
| webview_flutter_android | 4.14.1 | BSD-3-Clause | direct main | app |
| webview_flutter_platform_interface | 2.15.1 | BSD-3-Clause | direct dev | app |
| webview_flutter_wkwebview | 3.27.2 | BSD-3-Clause | direct main | app |
| webview_windows | 0.4.0 | BSD-3-Clause | direct main | app |
| win32 | 6.4.0 | BSD-3-Clause | transitive | app |
| windows_file_picker | 2.0.2 | MIT | transitive | app |
| workmanager | 0.10.10 | MIT | direct main | app |
| workmanager_android | 0.10.9 | MIT | transitive | app |
| workmanager_apple | 0.9.11 | MIT | transitive | app |
| workmanager_linux | 0.1.1+1 | MIT | transitive | app |
| workmanager_platform_interface | 0.10.5 | MIT | transitive | app |
| workmanager_web | 0.2.0 | MIT | transitive | app |
| xdg_directories | 1.1.0 | BSD-3-Clause | transitive | app |
| xml | 7.0.1 | MIT | transitive | app |
| yaml | 3.1.4 | MIT | transitive | app, pa_library |

## Rust: В приложениях (pa-frb, pa-ffi)

| Крейт | Версия | Лицензия |
|---|---|---|
| addr2line | 0.27.1 | Apache-2.0 OR MIT |
| adler2 | 2.0.1 | 0BSD OR MIT OR Apache-2.0 |
| aead | 0.5.2 | MIT OR Apache-2.0 |
| aead | 0.6.1 | MIT OR Apache-2.0 |
| aes | 0.8.4 | MIT OR Apache-2.0 |
| aes | 0.9.4 | MIT OR Apache-2.0 |
| aes-gcm | 0.10.3 | Apache-2.0 OR MIT |
| aes-gcm | 0.11.1 | Apache-2.0 OR MIT |
| aho-corasick | 1.1.5 | Unlicense OR MIT |
| allo-isolate | 0.1.27 | Apache-2.0 (license-file) |
| allocator-api2 | 0.2.21 | MIT OR Apache-2.0 |
| alsa | 0.9.1 | Apache-2.0 OR MIT |
| alsa-sys | 0.3.1 | MIT |
| android_log-sys | 0.3.2 | MIT OR Apache-2.0 |
| android_logger | 0.15.1 | MIT OR Apache-2.0 |
| android_system_properties | 0.1.6 | MIT OR Apache-2.0 |
| anstream | 1.0.1 | MIT OR Apache-2.0 |
| anstyle | 1.0.14 | MIT OR Apache-2.0 |
| anstyle-parse | 1.0.1 | MIT OR Apache-2.0 |
| anstyle-query | 1.1.6 | MIT OR Apache-2.0 |
| anstyle-wincon | 3.0.12 | MIT OR Apache-2.0 |
| anyhow | 1.0.104 | MIT OR Apache-2.0 |
| apple-native-keyring-store | 1.0.2 | MIT OR Apache-2.0 |
| arc-swap | 1.9.5 | MIT OR Apache-2.0 |
| argon2 | 0.6.0 | MIT OR Apache-2.0 |
| arrayvec | 0.7.9 | MIT OR Apache-2.0 |
| askama | 0.16.1 | MIT OR Apache-2.0 |
| askama_derive | 0.16.1 | MIT OR Apache-2.0 |
| askama_macros | 0.16.1 | MIT OR Apache-2.0 |
| askama_parser | 0.16.1 | MIT OR Apache-2.0 |
| asn1-rs | 0.7.2 | MIT OR Apache-2.0 |
| asn1-rs-derive | 0.6.0 | MIT OR Apache-2.0 |
| asn1-rs-impl | 0.2.0 | MIT OR Apache-2.0 |
| async-broadcast | 0.7.2 | MIT OR Apache-2.0 |
| async-channel | 2.5.0 | Apache-2.0 OR MIT |
| async-compression | 0.4.53 | MIT OR Apache-2.0 |
| async-executor | 1.14.1 | Apache-2.0 OR MIT |
| async-io | 2.6.0 | Apache-2.0 OR MIT |
| async-lock | 3.5.0 | Apache-2.0 OR MIT |
| async-process | 2.5.0 | Apache-2.0 OR MIT |
| async-recursion | 1.2.0 | MIT OR Apache-2.0 |
| async-signal | 0.2.14 | Apache-2.0 OR MIT |
| async-task | 4.7.1 | Apache-2.0 OR MIT |
| async-trait | 0.1.92 | MIT OR Apache-2.0 |
| async_io_stream | 0.3.3 | Unlicense |
| atomic | 0.5.3 | Apache-2.0 OR MIT |
| atomic-waker | 1.1.2 | Apache-2.0 OR MIT |
| backon | 1.7.0 | Apache-2.0 |
| backtrace | 0.3.77 | MIT OR Apache-2.0 |
| base16ct | 1.0.0 | Apache-2.0 OR MIT |
| base64 | 0.22.1 | MIT OR Apache-2.0 |
| base64 | 0.23.1 | MIT OR Apache-2.0 |
| base64ct | 1.8.3 | Apache-2.0 OR MIT |
| basic-toml | 0.1.10 | MIT OR Apache-2.0 |
| bcrypt-pbkdf | 0.11.0 | MIT OR Apache-2.0 |
| bit-vec | 0.9.1 | Apache-2.0 OR MIT |
| bitflags | 1.3.2 | MIT OR Apache-2.0 |
| bitflags | 2.13.2 | MIT OR Apache-2.0 |
| blake2 | 0.11.0 | MIT OR Apache-2.0 |
| blake3 | 1.8.9 | CC0-1.0 OR Apache-2.0 OR Apache-2.0 WITH LLVM-exception |
| block-buffer | 0.10.4 | MIT OR Apache-2.0 |
| block-buffer | 0.12.1 | MIT OR Apache-2.0 |
| block-padding | 0.4.2 | MIT OR Apache-2.0 |
| block2 | 0.6.2 | MIT |
| blocking | 1.7.0 | Apache-2.0 OR MIT |
| blowfish | 0.10.0 | MIT OR Apache-2.0 |
| bumpalo | 3.20.3 | MIT OR Apache-2.0 |
| bytemuck | 1.25.2 | Zlib OR Apache-2.0 OR MIT |
| byteorder | 1.5.0 | Unlicense OR MIT |
| bytes | 1.12.1 | MIT |
| camino | 1.2.6 | MIT OR Apache-2.0 |
| cargo-platform | 0.3.3 | MIT OR Apache-2.0 |
| cargo_metadata | 0.23.1 | MIT |
| cbc | 0.2.1 | MIT OR Apache-2.0 |
| cesu8 | 1.1.0 | Apache-2.0 OR MIT |
| cfg-if | 1.0.5 | MIT OR Apache-2.0 |
| chacha20 | 0.10.2 | MIT OR Apache-2.0 |
| chacha20poly1305 | 0.11.0 | Apache-2.0 OR MIT |
| chrono | 0.4.45 | MIT OR Apache-2.0 |
| cipher | 0.4.4 | MIT OR Apache-2.0 |
| cipher | 0.5.2 | MIT OR Apache-2.0 |
| clap | 4.6.7 | MIT OR Apache-2.0 |
| clap_builder | 4.6.7 | MIT OR Apache-2.0 |
| clap_derive | 4.6.7 | MIT OR Apache-2.0 |
| clap_lex | 1.1.1 | MIT OR Apache-2.0 |
| cmov | 0.5.4 | Apache-2.0 OR MIT |
| cobs | 0.3.0 | MIT OR Apache-2.0 |
| colorchoice | 1.0.6 | MIT OR Apache-2.0 |
| combine | 4.6.9 | MIT |
| compression-codecs | 0.4.48 | MIT OR Apache-2.0 |
| compression-core | 0.4.34 | MIT OR Apache-2.0 |
| concurrent-queue | 2.5.0 | Apache-2.0 OR MIT |
| console_error_panic_hook | 0.1.7 | Apache-2.0 OR MIT |
| const-oid | 0.10.3 | Apache-2.0 OR MIT |
| constant_time_eq | 0.6.2 | CC0-1.0 OR MIT-0 OR Apache-2.0 |
| convert_case | 0.10.0 | MIT |
| cordyceps | 0.3.5 | MIT |
| core-foundation | 0.10.1 | MIT OR Apache-2.0 |
| core-foundation-sys | 0.8.7 | MIT OR Apache-2.0 |
| coreaudio-rs | 0.13.0 | MIT OR Apache-2.0 |
| cpal | 0.16.0 | Apache-2.0 |
| cpubits | 0.1.1 | MIT OR Apache-2.0 |
| cpufeatures | 0.2.17 | MIT OR Apache-2.0 |
| cpufeatures | 0.3.1 | MIT OR Apache-2.0 |
| crc32fast | 1.5.5 | MIT OR Apache-2.0 |
| crossbeam-utils | 0.8.23 | MIT OR Apache-2.0 |
| crypto-bigint | 0.7.11 | Apache-2.0 OR MIT |
| crypto-common | 0.1.7 | MIT OR Apache-2.0 |
| crypto-common | 0.2.2 | MIT OR Apache-2.0 |
| crypto-primes | 0.7.2 | Apache-2.0 OR MIT |
| crypto_secretbox | 0.1.1 | Apache-2.0 OR MIT |
| ctr | 0.10.1 | MIT OR Apache-2.0 |
| ctr | 0.9.2 | MIT OR Apache-2.0 |
| ctutils | 0.4.8 | Apache-2.0 OR MIT |
| curve25519-dalek | 5.1.0 | BSD-3-Clause |
| curve25519-dalek-derive | 0.1.1 | MIT OR Apache-2.0 |
| dart-sys | 4.1.5 | MIT OR Apache-2.0 |
| dashmap | 5.5.3 | MIT |
| dashmap | 6.2.1 | MIT |
| dasp_sample | 0.11.0 | MIT OR Apache-2.0 |
| data-encoding | 2.11.1 | MIT |
| data-encoding-macro | 0.1.21 | MIT |
| data-encoding-macro-internal | 0.1.19 | MIT |
| delegate | 0.13.5 | MIT OR Apache-2.0 |
| delegate-attr | 0.3.1 | MIT |
| der | 0.8.3 | Apache-2.0 OR MIT |
| der-parser | 10.0.0 | MIT OR Apache-2.0 |
| deranged | 0.5.9 | MIT OR Apache-2.0 |
| derive_more | 2.1.1 | MIT |
| derive_more-impl | 2.1.1 | MIT |
| des | 0.9.0 | MIT OR Apache-2.0 |
| diatomic-waker | 0.2.3 | MIT OR Apache-2.0 |
| digest | 0.10.7 | MIT OR Apache-2.0 |
| digest | 0.11.3 | MIT OR Apache-2.0 |
| dirs | 7.0.0 | MIT OR Apache-2.0 |
| dirs-sys | 0.5.0 | MIT OR Apache-2.0 |
| dispatch2 | 0.3.1 | Zlib OR Apache-2.0 OR MIT |
| displaydoc | 0.2.7 | MIT OR Apache-2.0 |
| dlopen2 | 0.8.2 | MIT |
| ecdsa | 0.17.1 | Apache-2.0 OR MIT |
| ed25519 | 3.0.0 | Apache-2.0 OR MIT |
| ed25519-dalek | 3.0.0 | BSD-3-Clause |
| elliptic-curve | 0.14.3 | Apache-2.0 OR MIT |
| embedded-io | 0.4.0 | MIT OR Apache-2.0 |
| embedded-io | 0.6.1 | MIT OR Apache-2.0 |
| endi | 1.1.1 | MIT |
| enum-assoc | 1.4.2 | MIT OR Apache-2.0 |
| enum_dispatch | 0.3.13 | MIT OR Apache-2.0 |
| enumflags2 | 0.7.12 | MIT OR Apache-2.0 |
| enumflags2_derive | 0.7.12 | MIT OR Apache-2.0 |
| env_filter | 0.1.4 | MIT OR Apache-2.0 |
| equivalent | 1.0.3 | Apache-2.0 OR MIT |
| errno | 0.3.15 | MIT OR Apache-2.0 |
| event-listener | 5.4.2 | Apache-2.0 OR MIT |
| event-listener-strategy | 0.5.4 | Apache-2.0 OR MIT |
| fallible-iterator | 0.3.0 | MIT OR Apache-2.0 |
| fallible-streaming-iterator | 0.1.9 | MIT OR Apache-2.0 |
| fastrand | 2.5.0 | Apache-2.0 OR MIT |
| ff | 0.14.0 | MIT OR Apache-2.0 |
| fiat-crypto | 0.3.0 | MIT OR Apache-2.0 OR BSD-1-Clause |
| fixedbitset | 0.5.9 | MIT OR Apache-2.0 |
| flate2 | 1.1.11 | MIT OR Apache-2.0 |
| flume | 0.12.0 | Apache-2.0 OR MIT |
| flutter_rust_bridge | 2.13.0 | MIT |
| flutter_rust_bridge_macros | 2.13.0 | MIT |
| fnv | 1.0.7 | Apache-2.0 OR MIT |
| foldhash | 0.2.0 | Zlib |
| form_urlencoded | 1.2.3 | MIT OR Apache-2.0 |
| fs-err | 3.3.2 | MIT OR Apache-2.0 |
| fs4 | 1.1.1 | MIT OR Apache-2.0 |
| futures | 0.3.34 | MIT OR Apache-2.0 |
| futures-buffered | 0.2.14 | MIT |
| futures-channel | 0.3.34 | MIT OR Apache-2.0 |
| futures-core | 0.3.34 | MIT OR Apache-2.0 |
| futures-executor | 0.3.34 | MIT OR Apache-2.0 |
| futures-io | 0.3.34 | MIT OR Apache-2.0 |
| futures-lite | 2.6.1 | Apache-2.0 OR MIT |
| futures-macro | 0.3.34 | MIT OR Apache-2.0 |
| futures-sink | 0.3.34 | MIT OR Apache-2.0 |
| futures-task | 0.3.34 | MIT OR Apache-2.0 |
| futures-util | 0.3.34 | MIT OR Apache-2.0 |
| generator | 0.8.13 | MIT OR Apache-2.0 |
| generic-array | 0.14.7 | MIT |
| generic-array | 1.4.5 | MIT |
| getrandom | 0.2.17 | MIT OR Apache-2.0 |
| getrandom | 0.3.4 | MIT OR Apache-2.0 |
| getrandom | 0.4.4 | MIT OR Apache-2.0 |
| ghash | 0.5.1 | Apache-2.0 OR MIT |
| ghash | 0.6.0 | Apache-2.0 OR MIT |
| gimli | 0.34.0 | MIT OR Apache-2.0 |
| glob | 0.3.4 | MIT OR Apache-2.0 |
| gloo-timers | 0.4.0 | MIT OR Apache-2.0 |
| goblin | 0.8.2 | MIT |
| group | 0.14.0 | MIT OR Apache-2.0 |
| h2 | 0.4.20 | MIT |
| hashbrown | 0.14.5 | MIT OR Apache-2.0 |
| hashbrown | 0.17.1 | MIT OR Apache-2.0 |
| hashlink | 0.12.2 | MIT OR Apache-2.0 |
| heck | 0.5.0 | MIT OR Apache-2.0 |
| hermit-abi | 0.5.3 | MIT OR Apache-2.0 |
| hex | 0.4.3 | MIT OR Apache-2.0 |
| hex-literal | 1.1.0 | MIT OR Apache-2.0 |
| hkdf | 0.13.0 | MIT OR Apache-2.0 |
| hmac | 0.13.0 | MIT OR Apache-2.0 |
| http | 1.5.0 | MIT OR Apache-2.0 |
| http-body | 1.1.0 | MIT |
| http-body-util | 0.1.5 | MIT |
| httparse | 1.10.1 | MIT OR Apache-2.0 |
| httpdate | 1.0.3 | MIT OR Apache-2.0 |
| hybrid-array | 0.4.15 | MIT OR Apache-2.0 |
| hyper | 1.12.0 | MIT |
| hyper-rustls | 0.27.10 | Apache-2.0 OR ISC OR MIT |
| hyper-util | 0.1.21 | MIT |
| iana-time-zone | 0.1.65 | MIT OR Apache-2.0 |
| iana-time-zone-haiku | 0.1.2 | MIT OR Apache-2.0 |
| icu_collections | 2.4.0 | Unicode-3.0 |
| icu_locale_core | 2.4.0 | Unicode-3.0 |
| icu_normalizer | 2.4.0 | Unicode-3.0 |
| icu_normalizer_data | 2.4.0 | Unicode-3.0 |
| icu_properties | 2.4.0 | Unicode-3.0 |
| icu_properties_data | 2.4.0 | Unicode-3.0 |
| icu_provider | 2.4.0 | Unicode-3.0 |
| identity-hash | 0.1.0 | Apache-2.0 OR MIT |
| idna | 1.1.0 | MIT OR Apache-2.0 |
| idna_adapter | 1.2.2 | Apache-2.0 OR MIT |
| if-addrs | 0.15.0 | MIT OR BSD-3-Clause |
| indexmap | 2.14.2 | Apache-2.0 OR MIT |
| inotify | 0.11.5 | ISC |
| inotify-sys | 0.1.8 | ISC |
| inout | 0.1.4 | MIT OR Apache-2.0 |
| inout | 0.2.6 | MIT OR Apache-2.0 |
| ipconfig | 0.3.4 | MIT OR Apache-2.0 |
| ipnet | 2.12.2 | MIT OR Apache-2.0 |
| iroh | 1.6.0 | MIT OR Apache-2.0 |
| iroh-base | 1.6.0 | MIT OR Apache-2.0 |
| iroh-dns | 1.6.0 | MIT OR Apache-2.0 |
| iroh-metrics | 1.0.3 | MIT OR Apache-2.0 |
| iroh-metrics-derive | 1.0.1 | MIT OR Apache-2.0 |
| iroh-relay | 1.6.0 | MIT OR Apache-2.0 |
| is_terminal_polyfill | 1.70.2 | MIT OR Apache-2.0 |
| itoa | 1.0.19 | MIT OR Apache-2.0 |
| jni | 0.21.1 | MIT OR Apache-2.0 |
| jni | 0.22.4 | MIT OR Apache-2.0 |
| jni-macros | 0.22.4 | MIT OR Apache-2.0 |
| jni-sys | 0.3.1 | MIT OR Apache-2.0 |
| jni-sys | 0.4.1 | MIT OR Apache-2.0 |
| jni-sys-macros | 0.4.1 | MIT OR Apache-2.0 |
| jpeg-encoder | 0.7.1 | (MIT OR Apache-2.0) AND IJG |
| js-sys | 0.3.107 | MIT OR Apache-2.0 |
| keccak | 0.2.2 | Apache-2.0 OR MIT |
| kem | 0.3.0 | Apache-2.0 OR MIT |
| keyring-core | 1.1.0 | MIT OR Apache-2.0 |
| kqueue | 1.2.1 | MIT |
| kqueue-sys | 1.1.2 | MIT |
| lazy-regex | 3.6.2 | MIT |
| lazy-regex-proc_macros | 3.6.2 | MIT |
| lazy_static | 1.5.1 | MIT OR Apache-2.0 |
| libc | 0.2.191 | MIT OR Apache-2.0 |
| libloading | 0.9.1 | ISC |
| libredox | 0.1.25 | MIT |
| libsqlite3-sys | 0.40.0 | MIT |
| linux-raw-sys | 0.12.1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| litemap | 0.8.3 | Unicode-3.0 |
| lock_api | 0.4.14 | MIT OR Apache-2.0 |
| lofty | 0.25.5 | MIT OR Apache-2.0 |
| lofty_attr | 0.13.0 | MIT OR Apache-2.0 |
| log | 0.4.35 | MIT OR Apache-2.0 |
| loom | 0.7.3 | MIT |
| lru | 0.18.5 | MIT |
| lru | 0.19.2 | MIT |
| lru-slab | 0.1.3 | MIT OR Apache-2.0 OR Zlib |
| mac-addr | 0.3.0 | MIT |
| mach2 | 0.4.3 | BSD-2-Clause OR MIT OR Apache-2.0 |
| matchers | 0.2.0 | MIT |
| md-5 | 0.10.6 | MIT OR Apache-2.0 |
| md-5 | 0.11.0 | MIT OR Apache-2.0 |
| md4 | 0.11.0 | MIT OR Apache-2.0 |
| md5 | 0.8.1 | Apache-2.0 OR MIT |
| mdns-sd | 0.21.7 | Apache-2.0 OR MIT |
| memchr | 2.8.3 | Unlicense OR MIT |
| memoffset | 0.9.1 | MIT |
| minimal-lexical | 0.2.1 | MIT OR Apache-2.0 |
| minisign-verify | 0.3.0 | MIT |
| miniz_oxide | 0.9.1 | MIT OR Zlib OR Apache-2.0 |
| mio | 1.2.5 | MIT |
| ml-kem | 0.3.4 | Apache-2.0 OR MIT |
| module-lattice | 0.2.4 | Apache-2.0 OR MIT |
| n0-dns-resolver | 0.1.2 | MIT OR Apache-2.0 |
| n0-error | 1.0.3 | MIT OR Apache-2.0 |
| n0-error-macros | 1.0.3 | MIT OR Apache-2.0 |
| n0-future | 0.3.2 | MIT OR Apache-2.0 |
| n0-watcher | 1.0.1 | MIT OR Apache-2.0 |
| ndk | 0.9.0 | MIT OR Apache-2.0 |
| ndk-context | 0.1.1 | MIT OR Apache-2.0 |
| ndk-sys | 0.6.0+11769913 | MIT OR Apache-2.0 |
| netdev | 0.48.1 | MIT |
| netlink-packet-core | 0.9.0 | MIT |
| netlink-packet-route | 0.33.0 | MIT |
| netlink-proto | 0.13.0 | MIT |
| netlink-sys | 0.9.0 | MIT |
| netwatch | 0.20.3 | MIT OR Apache-2.0 |
| nix | 0.31.3 | MIT |
| nom | 7.1.3 | MIT |
| noq | 1.6.0 | MIT OR Apache-2.0 |
| noq-proto | 1.6.0 | MIT OR Apache-2.0 |
| noq-udp | 1.6.0 | MIT OR Apache-2.0 |
| notify | 8.2.2 | CC0-1.0 |
| notify-types | 2.3.0 | MIT OR Apache-2.0 |
| nu-ansi-term | 0.50.3 | MIT |
| num | 0.4.3 | MIT OR Apache-2.0 |
| num-bigint | 0.4.8 | MIT OR Apache-2.0 |
| num-bigint | 0.5.1 | MIT OR Apache-2.0 |
| num-complex | 0.4.6 | MIT OR Apache-2.0 |
| num-conv | 0.2.2 | MIT OR Apache-2.0 |
| num-derive | 0.4.2 | MIT OR Apache-2.0 |
| num-integer | 0.1.47 | MIT OR Apache-2.0 |
| num-iter | 0.1.46 | MIT OR Apache-2.0 |
| num-rational | 0.4.2 | MIT OR Apache-2.0 |
| num-traits | 0.2.19 | MIT OR Apache-2.0 |
| num_cpus | 1.17.0 | MIT OR Apache-2.0 |
| num_enum | 0.7.6 | BSD-3-Clause OR MIT OR Apache-2.0 |
| num_enum_derive | 0.7.6 | BSD-3-Clause OR MIT OR Apache-2.0 |
| objc2 | 0.6.5 | MIT |
| objc2-audio-toolbox | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-core-audio | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-core-audio-types | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-core-foundation | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-core-services | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-encode | 4.1.0 | MIT |
| objc2-foundation | 0.3.2 | MIT |
| objc2-security | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| objc2-system-configuration | 0.3.2 | Zlib OR Apache-2.0 OR MIT |
| object | 0.40.0 | Apache-2.0 OR MIT |
| ogg_pager | 0.8.0 | MIT OR Apache-2.0 |
| oid-registry | 0.8.1 | MIT OR Apache-2.0 |
| once_cell | 1.21.4 | MIT OR Apache-2.0 |
| once_cell_polyfill | 1.70.2 | MIT OR Apache-2.0 |
| opaque-debug | 0.3.1 | MIT OR Apache-2.0 |
| openssl-probe | 0.2.2 | MIT OR Apache-2.0 |
| option-ext | 0.2.0 | MPL-2.0 |
| ordered-stream | 0.2.0 | MIT OR Apache-2.0 |
| oslog | 0.2.0 | MIT |
| p256 | 0.14.0 | Apache-2.0 OR MIT |
| p384 | 0.14.0 | Apache-2.0 OR MIT |
| p521 | 0.14.1 | Apache-2.0 OR MIT |
| pageant | 0.2.5 | Apache-2.0 |
| papaya | 0.2.5 | MIT |
| parking | 2.2.1 | Apache-2.0 OR MIT |
| parking_lot_core | 0.9.12 | MIT OR Apache-2.0 |
| password-hash | 0.6.1 | MIT OR Apache-2.0 |
| paste | 1.0.15 | MIT OR Apache-2.0 |
| pbkdf2 | 0.13.0 | MIT OR Apache-2.0 |
| pem | 4.0.0 | MIT |
| pem-rfc7468 | 1.0.0 | Apache-2.0 OR MIT |
| percent-encoding | 2.3.2 | MIT OR Apache-2.0 |
| pharos | 0.5.3 | Unlicense |
| phc | 0.6.1 | Apache-2.0 OR MIT |
| pin-project | 1.2.0 | Apache-2.0 OR MIT |
| pin-project-internal | 1.2.0 | Apache-2.0 OR MIT |
| pin-project-lite | 0.2.19 | Apache-2.0 OR MIT |
| piper | 0.2.5 | MIT OR Apache-2.0 |
| pkcs1 | 0.8.0-rc.4 | Apache-2.0 OR MIT |
| pkcs5 | 0.8.1 | Apache-2.0 OR MIT |
| pkcs8 | 0.11.0 | Apache-2.0 OR MIT |
| plain | 0.2.3 | MIT OR Apache-2.0 |
| plist | 1.10.5 | MIT |
| polling | 3.11.0 | Apache-2.0 OR MIT |
| poly1305 | 0.8.0 | Apache-2.0 OR MIT |
| poly1305 | 0.9.1 | Apache-2.0 OR MIT |
| polyval | 0.6.2 | Apache-2.0 OR MIT |
| polyval | 0.7.3 | Apache-2.0 OR MIT |
| portable-atomic | 1.15.0 | Apache-2.0 OR MIT |
| portable-atomic-util | 0.2.8 | Apache-2.0 OR MIT |
| postcard | 1.2.0 | MIT OR Apache-2.0 |
| postcard-derive | 0.2.3 | MIT OR Apache-2.0 |
| potential_utf | 0.1.6 | Unicode-3.0 |
| powerfmt | 0.2.1 | MIT OR Apache-2.0 |
| ppv-lite86 | 0.2.21 | MIT OR Apache-2.0 |
| primal-check | 0.3.4 | MIT OR Apache-2.0 |
| primefield | 0.14.0 | Apache-2.0 OR MIT |
| primeorder | 0.14.0 | Apache-2.0 OR MIT |
| proc-macro-crate | 3.5.0 | MIT OR Apache-2.0 |
| proc-macro2 | 1.0.107 | MIT OR Apache-2.0 |
| quick-xml | 0.42.0 | MIT |
| quote | 1.0.47 | MIT OR Apache-2.0 |
| r-efi | 5.3.0 | MIT OR Apache-2.0 OR LGPL-2.1-or-later |
| r-efi | 7.2.0 | MIT OR Apache-2.0 OR LGPL-2.1-or-later |
| rand | 0.10.3 | MIT OR Apache-2.0 |
| rand | 0.9.5 | MIT OR Apache-2.0 |
| rand_chacha | 0.9.0 | MIT OR Apache-2.0 |
| rand_core | 0.10.1 | MIT OR Apache-2.0 |
| rand_core | 0.9.5 | MIT OR Apache-2.0 |
| rand_pcg | 0.10.3 | MIT OR Apache-2.0 |
| rcgen | 0.14.12 | MIT OR Apache-2.0 |
| realfft | 3.5.1 | MIT |
| redox_syscall | 0.5.18 | MIT |
| redox_users | 0.5.3 | MIT |
| regex | 1.13.2 | MIT OR Apache-2.0 |
| regex-automata | 0.4.19 | MIT OR Apache-2.0 |
| regex-syntax | 0.8.12 | MIT OR Apache-2.0 |
| reloadable-core | 0.1.0 | MIT |
| reloadable-state | 0.1.0 | MIT |
| reqwest | 0.13.5 | MIT OR Apache-2.0 |
| rfc6979 | 0.6.0 | Apache-2.0 OR MIT |
| ring | 0.17.14 | Apache-2.0 AND ISC |
| ringbuf | 0.5.3 | MIT OR Apache-2.0 |
| rsa | 0.10.0-rc.18 | MIT OR Apache-2.0 |
| rsqlite-vfs | 0.2.0 | MIT |
| rubato | 0.16.2 | MIT |
| rusqlite | 0.43.0 | MIT |
| russh | 0.65.1 | Apache-2.0 |
| russh-cryptovec | 0.62.0 | Apache-2.0 |
| russh-sftp | 3.0.1 | Apache-2.0 |
| russh-util | 0.52.0 | Apache-2.0 |
| rustc-demangle | 0.1.28 | MIT OR Apache-2.0 |
| rustc-hash | 2.1.3 | Apache-2.0 OR MIT |
| rustfft | 6.4.1 | MIT OR Apache-2.0 |
| rusticata-macros | 4.1.0 | MIT OR Apache-2.0 |
| rustix | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| rustls | 0.23.49 | Apache-2.0 OR ISC OR MIT |
| rustls-cert-file-reader | 0.4.2 | MIT |
| rustls-cert-read | 0.3.0 | MIT |
| rustls-cert-reloadable-resolver | 0.7.1 | MIT |
| rustls-native-certs | 0.8.5 | Apache-2.0 OR ISC OR MIT |
| rustls-pki-types | 1.16.0 | MIT OR Apache-2.0 |
| rustls-platform-verifier | 0.7.1 | MIT OR Apache-2.0 |
| rustls-platform-verifier-android | 0.2.0 | MIT OR Apache-2.0 |
| rustls-webpki | 0.103.17 | ISC |
| rustversion | 1.0.23 | MIT OR Apache-2.0 |
| rusty-chromaprint | 0.3.0 | MIT |
| ruzstd | 0.9.1 | MIT |
| ryu | 1.0.23 | Apache-2.0 OR BSL-1.0 |
| salsa20 | 0.10.2 | MIT OR Apache-2.0 |
| salsa20 | 0.11.0 | MIT OR Apache-2.0 |
| same-file | 1.0.6 | Unlicense OR MIT |
| schannel | 0.1.30 | MIT |
| scoped-tls | 1.0.1 | MIT OR Apache-2.0 |
| scopeguard | 1.2.0 | MIT OR Apache-2.0 |
| scroll | 0.12.0 | MIT |
| scroll_derive | 0.12.1 | MIT |
| scrypt | 0.12.0 | MIT OR Apache-2.0 |
| sec1 | 0.8.1 | Apache-2.0 OR MIT |
| secret-service | 5.2.0 | MIT OR Apache-2.0 |
| security-framework | 3.7.0 | MIT OR Apache-2.0 |
| security-framework-sys | 2.17.0 | MIT OR Apache-2.0 |
| seize | 0.5.1 | MIT |
| semver | 1.0.28 | MIT OR Apache-2.0 |
| send_wrapper | 0.6.0 | MIT OR Apache-2.0 |
| serde | 1.0.230 | MIT OR Apache-2.0 |
| serde_bytes | 0.11.19 | MIT OR Apache-2.0 |
| serde_core | 1.0.230 | MIT OR Apache-2.0 |
| serde_derive | 1.0.230 | MIT OR Apache-2.0 |
| serde_json | 1.0.157 | MIT OR Apache-2.0 |
| serde_repr | 0.1.21 | MIT OR Apache-2.0 |
| serde_spanned | 1.1.3 | MIT OR Apache-2.0 |
| serdect | 0.4.3 | Apache-2.0 OR MIT |
| sha1 | 0.10.7 | MIT OR Apache-2.0 |
| sha1 | 0.11.0 | MIT OR Apache-2.0 |
| sha1_smol | 1.0.1 | BSD-3-Clause |
| sha2 | 0.11.3 | MIT OR Apache-2.0 |
| sha3 | 0.12.0 | MIT OR Apache-2.0 |
| shake | 0.1.0 | MIT OR Apache-2.0 |
| sharded-slab | 0.1.7 | MIT |
| signal-hook-registry | 1.4.8 | MIT OR Apache-2.0 |
| signature | 3.0.0 | Apache-2.0 OR MIT |
| simd-adler32 | 0.3.10 | MIT |
| simd_cesu8 | 1.2.0 | Apache-2.0 OR MIT |
| simdutf8 | 0.1.5 | MIT OR Apache-2.0 |
| simple-dns | 0.13.1 | MIT |
| siphasher | 1.0.4 | MIT OR Apache-2.0 |
| slab | 0.4.12 | MIT |
| slotmap | 1.1.1 | Zlib |
| smallvec | 1.16.5 | MIT OR Apache-2.0 |
| smawk | 0.3.3 | MIT |
| socket-pktinfo | 0.4.2 | MIT |
| socket2 | 0.6.5 | MIT OR Apache-2.0 |
| spake2 | 0.5.0-pre.0 | MIT OR Apache-2.0 |
| spez | 0.1.2 | BSD-2-Clause |
| spin | 0.10.1 | MIT |
| spin | 0.9.9 | MIT |
| spki | 0.8.1 | Apache-2.0 OR MIT |
| sponge-cursor | 0.1.0 | MIT OR Apache-2.0 |
| sqlite-wasm-rs | 0.6.3 | MIT |
| ssh-cipher | 0.3.0 | Apache-2.0 OR MIT |
| ssh-encoding | 0.3.0 | Apache-2.0 OR MIT |
| ssh-key | 0.7.0-rc.11 | Apache-2.0 OR MIT |
| stable_deref_trait | 1.2.1 | MIT OR Apache-2.0 |
| static_assertions | 1.1.0 | MIT OR Apache-2.0 |
| strength_reduce | 0.2.4 | MIT OR Apache-2.0 |
| strsim | 0.11.1 | MIT |
| strum | 0.28.0 | MIT |
| strum_macros | 0.28.0 | MIT |
| subtle | 2.6.1 | BSD-3-Clause |
| suppaftp | 12.2.1 | MIT OR Apache-2.0 |
| syn | 2.0.119 | MIT OR Apache-2.0 |
| syn | 3.0.10 | MIT OR Apache-2.0 |
| sync_wrapper | 1.0.2 | Apache-2.0 |
| synstructure | 0.13.2 | MIT |
| synstructure | 0.14.0 | MIT |
| system-configuration | 0.8.0 | MIT OR Apache-2.0 |
| system-configuration-sys | 0.6.0 | MIT OR Apache-2.0 |
| tempfile | 3.27.0 | MIT OR Apache-2.0 |
| textwrap | 0.16.4 | MIT |
| thiserror | 1.0.69 | MIT OR Apache-2.0 |
| thiserror | 2.0.21 | MIT OR Apache-2.0 |
| thiserror-impl | 1.0.69 | MIT OR Apache-2.0 |
| thiserror-impl | 2.0.21 | MIT OR Apache-2.0 |
| thread_local | 1.1.10 | MIT OR Apache-2.0 |
| threadpool | 1.8.1 | MIT OR Apache-2.0 |
| time | 0.3.55 | MIT OR Apache-2.0 |
| time-core | 0.1.9 | MIT OR Apache-2.0 |
| time-macros | 0.2.32 | MIT OR Apache-2.0 |
| tinystr | 0.8.5 | Unicode-3.0 |
| tinyvec | 1.13.3 | Zlib OR Apache-2.0 OR MIT |
| tokio | 1.54.1 | MIT |
| tokio-macros | 2.7.2 | MIT |
| tokio-rustls | 0.26.6 | MIT OR Apache-2.0 |
| tokio-rustls-acme | 0.11.0 | Apache-2.0 OR MIT |
| tokio-stream | 0.1.19 | MIT |
| tokio-tungstenite | 0.30.0 | MIT |
| tokio-util | 0.7.20 | MIT |
| tokio-websockets | 0.13.3 | MIT |
| toml | 1.2.3+spec-1.1.0 | MIT OR Apache-2.0 |
| toml_datetime | 1.1.3+spec-1.1.0 | MIT OR Apache-2.0 |
| toml_edit | 0.25.19+spec-1.1.0 | MIT OR Apache-2.0 |
| toml_parser | 1.1.7+spec-1.1.0 | MIT OR Apache-2.0 |
| toml_writer | 1.2.0+spec-1.1.0 | MIT OR Apache-2.0 |
| tower | 0.5.3 | MIT |
| tower-http | 0.6.11 | MIT |
| tower-layer | 0.3.3 | MIT |
| tower-service | 0.3.3 | MIT |
| tracing | 0.1.44 | MIT |
| tracing-attributes | 0.1.31 | MIT |
| tracing-core | 0.1.36 | MIT |
| tracing-log | 0.2.0 | MIT |
| tracing-serde | 0.2.0 | MIT |
| tracing-subscriber | 0.3.23 | MIT |
| transpose | 0.2.3 | MIT OR Apache-2.0 |
| try-lock | 0.2.5 | MIT |
| tungstenite | 0.29.0 | MIT OR Apache-2.0 |
| tungstenite | 0.30.0 | MIT OR Apache-2.0 |
| typenum | 1.20.1 | MIT OR Apache-2.0 |
| uds_windows | 1.2.1 | MIT |
| unicode-ident | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| unicode-normalization | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 |
| unicode-segmentation | 1.13.3 | MIT OR Apache-2.0 |
| unicode-width | 0.2.3 | MIT OR Apache-2.0 |
| unicode-xid | 0.2.6 | MIT OR Apache-2.0 |
| uniffi | 0.32.2 | MPL-2.0 |
| uniffi_bindgen | 0.32.2 | MPL-2.0 |
| uniffi_core | 0.32.2 | MPL-2.0 |
| uniffi_internal_macros | 0.32.2 | MPL-2.0 |
| uniffi_macros | 0.32.2 | MPL-2.0 |
| uniffi_meta | 0.32.2 | MPL-2.0 |
| uniffi_pipeline | 0.32.2 | MPL-2.0 |
| uniffi_udl | 0.32.2 | MPL-2.0 |
| universal-hash | 0.5.1 | MIT OR Apache-2.0 |
| universal-hash | 0.6.1 | MIT OR Apache-2.0 |
| untrusted | 0.9.0 | ISC |
| ureq | 3.5.2 | MIT OR Apache-2.0 |
| ureq-proto | 0.7.2 | MIT OR Apache-2.0 |
| url | 2.5.9 | MIT OR Apache-2.0 |
| utf8-zero | 0.8.1 | MIT OR Apache-2.0 |
| utf8_iter | 1.1.0 | Apache-2.0 OR MIT |
| utf8parse | 0.2.2 | Apache-2.0 OR MIT |
| utf_types | 1.0.0 | Apache-2.0 OR MIT |
| uuid | 1.29.3 | Apache-2.0 OR MIT |
| valuable | 0.1.1 | MIT |
| walkdir | 2.5.0 | Unlicense OR MIT |
| want | 0.3.2 | MIT |
| wasi | 0.11.1+wasi-snapshot-preview1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| wasip2 | 1.0.4+wasi-0.2.12 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| wasm-bindgen | 0.2.130 | MIT OR Apache-2.0 |
| wasm-bindgen-futures | 0.4.80 | MIT OR Apache-2.0 |
| wasm-bindgen-macro | 0.2.130 | MIT OR Apache-2.0 |
| wasm-bindgen-macro-support | 0.2.130 | MIT OR Apache-2.0 |
| wasm-bindgen-shared | 0.2.130 | MIT OR Apache-2.0 |
| wasm-streams | 0.5.0 | MIT OR Apache-2.0 |
| web-sys | 0.3.107 | MIT OR Apache-2.0 |
| web-time | 1.1.0 | MIT OR Apache-2.0 |
| webpki-root-certs | 1.0.12 | CDLA-Permissive-2.0 |
| webpki-roots | 1.0.12 | CDLA-Permissive-2.0 |
| weedle2 | 5.0.0 | MIT |
| widestring | 1.2.1 | MIT OR Apache-2.0 |
| winapi | 0.3.9 | MIT OR Apache-2.0 |
| winapi-i686-pc-windows-gnu | 0.4.0 | MIT OR Apache-2.0 |
| winapi-util | 0.1.11 | Unlicense OR MIT |
| winapi-x86_64-pc-windows-gnu | 0.4.0 | MIT OR Apache-2.0 |
| windows | 0.54.0 | MIT OR Apache-2.0 |
| windows | 0.62.2 | MIT OR Apache-2.0 |
| windows-collections | 0.3.2 | MIT OR Apache-2.0 |
| windows-core | 0.100.0 | MIT OR Apache-2.0 |
| windows-core | 0.54.0 | MIT OR Apache-2.0 |
| windows-core | 0.62.2 | MIT OR Apache-2.0 |
| windows-future | 0.3.2 | MIT OR Apache-2.0 |
| windows-implement | 0.100.0 | MIT OR Apache-2.0 |
| windows-implement | 0.60.2 | MIT OR Apache-2.0 |
| windows-interface | 0.100.0 | MIT OR Apache-2.0 |
| windows-interface | 0.59.3 | MIT OR Apache-2.0 |
| windows-link | 0.100.0 | MIT OR Apache-2.0 |
| windows-link | 0.101.0 | MIT OR Apache-2.0 |
| windows-link | 0.2.1 | MIT OR Apache-2.0 |
| windows-native-keyring-store | 1.1.0 | MIT OR Apache-2.0 |
| windows-numerics | 0.3.1 | MIT OR Apache-2.0 |
| windows-registry | 0.6.1 | MIT OR Apache-2.0 |
| windows-result | 0.1.2 | MIT OR Apache-2.0 |
| windows-result | 0.100.0 | MIT OR Apache-2.0 |
| windows-result | 0.4.1 | MIT OR Apache-2.0 |
| windows-strings | 0.100.0 | MIT OR Apache-2.0 |
| windows-strings | 0.5.1 | MIT OR Apache-2.0 |
| windows-sys | 0.101.0 | MIT OR Apache-2.0 |
| windows-sys | 0.45.0 | MIT OR Apache-2.0 |
| windows-sys | 0.52.0 | MIT OR Apache-2.0 |
| windows-sys | 0.61.2 | MIT OR Apache-2.0 |
| windows-targets | 0.42.2 | MIT OR Apache-2.0 |
| windows-targets | 0.52.6 | MIT OR Apache-2.0 |
| windows-threading | 0.2.1 | MIT OR Apache-2.0 |
| windows_aarch64_gnullvm | 0.42.2 | MIT OR Apache-2.0 |
| windows_aarch64_gnullvm | 0.52.6 | MIT OR Apache-2.0 |
| windows_aarch64_msvc | 0.42.2 | MIT OR Apache-2.0 |
| windows_aarch64_msvc | 0.52.6 | MIT OR Apache-2.0 |
| windows_i686_gnu | 0.42.2 | MIT OR Apache-2.0 |
| windows_i686_gnu | 0.52.6 | MIT OR Apache-2.0 |
| windows_i686_gnullvm | 0.52.6 | MIT OR Apache-2.0 |
| windows_i686_msvc | 0.42.2 | MIT OR Apache-2.0 |
| windows_i686_msvc | 0.52.6 | MIT OR Apache-2.0 |
| windows_x86_64_gnu | 0.42.2 | MIT OR Apache-2.0 |
| windows_x86_64_gnu | 0.52.6 | MIT OR Apache-2.0 |
| windows_x86_64_gnullvm | 0.42.2 | MIT OR Apache-2.0 |
| windows_x86_64_gnullvm | 0.52.6 | MIT OR Apache-2.0 |
| windows_x86_64_msvc | 0.42.2 | MIT OR Apache-2.0 |
| windows_x86_64_msvc | 0.52.6 | MIT OR Apache-2.0 |
| winnow | 1.0.5 | MIT |
| wit-bindgen | 0.57.1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT |
| wmi | 0.18.4 | MIT OR Apache-2.0 |
| wnaf | 0.14.1 | Apache-2.0 OR MIT |
| writeable | 0.6.4 | Unicode-3.0 |
| ws_stream_wasm | 0.7.5 | Unlicense |
| x25519-dalek | 3.0.0 | BSD-3-Clause |
| x509-parser | 0.18.1 | MIT OR Apache-2.0 |
| yasna | 0.6.0 | MIT OR Apache-2.0 |
| yoke | 0.8.4 | Unicode-3.0 |
| yoke-derive | 0.8.4 | Unicode-3.0 |
| zbus | 5.19.2 | MIT |
| zbus-secret-service-keyring-store | 1.0.1 | MIT OR Apache-2.0 |
| zbus_macros | 5.19.2 | MIT |
| zbus_names | 4.3.5 | MIT |
| zcheapstr | 1.2.0 | MIT |
| zerocopy | 0.8.63 | BSD-2-Clause OR Apache-2.0 OR MIT |
| zerocopy-derive | 0.8.63 | BSD-2-Clause OR Apache-2.0 OR MIT |
| zerofrom | 0.1.8 | Unicode-3.0 |
| zerofrom-derive | 0.1.8 | Unicode-3.0 |
| zeroize | 1.9.2 | Apache-2.0 OR MIT |
| zeroize_derive | 1.5.0 | Apache-2.0 OR MIT |
| zerotrie | 0.2.5 | Unicode-3.0 |
| zerovec | 0.11.9 | Unicode-3.0 |
| zerovec-derive | 0.11.7 | Unicode-3.0 |
| zlib-rs | 0.6.8 | Zlib |
| zmij | 1.0.23 | MIT |
| zune-core | 0.5.3 | MIT OR Apache-2.0 OR Zlib |
| zune-jpeg | 0.5.15 | MIT OR Apache-2.0 OR Zlib |
| zvariant | 5.15.2 | MIT |
| zvariant_derive | 5.15.1 | MIT |
| zvariant_utils | 4.2.1 | MIT |

## Rust: Только в сервере (pa-server)

| Крейт | Версия | Лицензия |
|---|---|---|
| axum | 0.8.9 | MIT |
| axum-core | 0.5.6 | MIT |
| matchit | 0.8.4 | MIT AND BSD-3-Clause |
| mime | 0.3.18 | MIT OR Apache-2.0 |
| pastey | 0.2.3 | MIT OR Apache-2.0 |
| qrcodegen | 1.8.0 | MIT |
| serde_path_to_error | 0.1.20 | MIT OR Apache-2.0 |
| serde_urlencoded | 0.7.1 | MIT OR Apache-2.0 |
| tokio-tungstenite | 0.29.0 | MIT |
| utoipa | 6.0.0 | MIT OR Apache-2.0 |
| utoipa-axum | 0.3.0 | MIT OR Apache-2.0 |
| utoipa-gen | 6.0.1 | MIT OR Apache-2.0 |

## Rust: Только сборка, тесты и инструменты

| Крейт | Версия | Лицензия |
|---|---|---|
| ahash | 0.8.12 | MIT OR Apache-2.0 |
| autocfg | 1.5.1 | Apache-2.0 OR MIT |
| bit-set | 0.11.1 | Apache-2.0 OR MIT |
| bit-set | 0.8.0 | Apache-2.0 OR MIT |
| bit-vec | 0.10.2 | Apache-2.0 OR MIT |
| bit-vec | 0.8.0 | Apache-2.0 OR MIT |
| borrow-or-share | 0.2.4 | MIT-0 |
| borsh | 1.8.1 | MIT OR Apache-2.0 |
| borsh-derive | 1.8.1 | Apache-2.0 |
| build-target | 0.4.0 | MIT |
| bytecount | 0.6.9 | Apache-2.0 OR MIT |
| cc | 1.11.2 | MIT OR Apache-2.0 |
| cfg_aliases | 0.2.2 | MIT |
| core_detect | 1.0.0 | MIT OR Apache-2.0 |
| email_address | 0.2.9 | MIT |
| fancy-regex | 0.20.2 | MIT |
| find-msvc-tools | 0.1.15 | MIT OR Apache-2.0 |
| fluent-uri | 0.4.1 | MIT |
| fraction | 0.17.0 | MIT OR Apache-2.0 |
| jsonschema | 0.61.2 | MIT |
| jsonschema-regex | 0.61.2 | MIT |
| jsonschema-value | 0.61.2 | MIT |
| micromap | 0.3.0 | MIT |
| num-cmp | 0.1.0 | MIT OR Apache-2.0 |
| outref | 0.5.2 | MIT |
| parking_lot | 0.12.5 | MIT OR Apache-2.0 |
| pkg-config | 0.3.34 | MIT OR Apache-2.0 |
| proptest | 1.12.0 | MIT OR Apache-2.0 |
| quick-error | 1.2.3 | MIT OR Apache-2.0 |
| rand_xorshift | 0.5.0 | MIT OR Apache-2.0 |
| ref-cast | 1.0.27 | MIT OR Apache-2.0 |
| ref-cast-impl | 1.0.27 | MIT OR Apache-2.0 |
| referencing | 0.61.2 | MIT |
| rustc_version | 0.4.1 | MIT OR Apache-2.0 |
| rusty-fork | 0.3.1 | MIT OR Apache-2.0 |
| shlex | 2.0.1 | MIT OR Apache-2.0 |
| unarray | 0.1.4 | MIT OR Apache-2.0 |
| unicode-general-category | 1.1.0 | Apache-2.0 |
| uuid-simd | 0.8.0 | MIT |
| vcpkg | 0.2.15 | MIT OR Apache-2.0 |
| version_check | 0.9.5 | MIT OR Apache-2.0 |
| vsimd | 0.8.0 | MIT |
| wait-timeout | 0.2.1 | MIT OR Apache-2.0 |
