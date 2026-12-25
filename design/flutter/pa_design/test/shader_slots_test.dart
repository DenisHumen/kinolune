// SPDX-License-Identifier: MPL-2.0
//
// BUG-383: on Metal every uniform of a shader takes a buffer slot of its own,
// and there are 31. One more, and the shader does not compile on any Apple
// device, while Windows, Linux and Android draw it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final shaders = [
    for (final f in Directory('shaders').listSync())
      if (f is File && f.path.endsWith('.frag')) f,
  ];

  test('every shader fits the buffer slots of Metal', () {
    expect(shaders, isNotEmpty);
    final uniform = RegExp(r'^\s*uniform\s+(?!sampler2D\b)', multiLine: true);
    for (final f in shaders) {
      expect(
        uniform.allMatches(f.readAsStringSync()).length,
        lessThanOrEqualTo(31),
        reason: '${f.path}: pack single numbers into a vec4',
      );
    }
  });
}
