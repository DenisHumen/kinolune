// SPDX-License-Identifier: MPL-2.0

// BUG-068: the Linux runner's GPU workarounds live in C++
// (linux/runner/linux_gpu.cc), which no Dart test runs. These guards fail
// when a workaround or its wiring is removed by accident. Checked live on
// NVIDIA: see the BUG-068 entry in docs/ROADMAP.md.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final gpu = File('linux/runner/linux_gpu.cc').readAsStringSync();
  final main = File('linux/runner/main.cc').readAsStringSync();
  final cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();

  test('main() applies both workarounds before the application runs', () {
    final prepare = main.indexOf('linux_gpu_prepare_environment();');
    final fix = main.indexOf('linux_gpu_install_compositor_fix();');
    final run = main.indexOf('g_application_run(');
    expect(prepare, isNonNegative);
    expect(fix, isNonNegative);
    expect(prepare, lessThan(run));
    expect(fix, lessThan(run));
    expect(cmake, contains('"linux_gpu.cc"'));
  });

  test('the compositor offset (-1, -1) becomes (0, 0) on the no-blit path', () {
    expect(gpu, contains('"epoxy_glUniform2f"'));
    expect(gpu, contains('x == -1.0f && y == -1.0f'));
    // Only Flutter's compositor shader is touched.
    expect(gpu, contains('"offset"'));
    expect(gpu, contains('"scale"'));
    expect(gpu, contains('"in_texcoord"'));
    expect(gpu, contains('KINOLUNE_GL_LAYER_FIX'));
  });

  test('WebKit DMA-BUF renderer is turned off on NVIDIA, keeping the user '
      'value', () {
    expect(gpu, contains('/proc/driver/nvidia/version'));
    expect(
      gpu,
      contains('g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE)'),
    );
    expect(
      gpu,
      contains('g_getenv("WEBKIT_DISABLE_DMABUF_RENDERER") != nullptr'),
    );
  });
}
