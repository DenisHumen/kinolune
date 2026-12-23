// SPDX-License-Identifier: MPL-2.0
//
// BUG-210: on macOS Flutter shows VoiceOver a text field as a view of its own
// that knows neither its name nor its error, and keeps an old value. While
// something reads the screen, the fields on it go to the runner
// (`fields` on the channel `app.kinolune/accessibility`), which answers
// VoiceOver with them (macos/Runner/MainFlutterWindow.swift).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

class MacFieldNames {
  MacFieldNames({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('app.kinolune/accessibility');

  final MethodChannel _channel;
  SemanticsOwner? _owner;
  String _sent = '[]';

  static void startOnMac() {
    if (!kIsWeb && Platform.isMacOS) MacFieldNames().start();
  }

  void start() {
    SemanticsBinding.instance.addSemanticsEnabledListener(_attach);
    _attach();
  }

  void dispose() {
    SemanticsBinding.instance.removeSemanticsEnabledListener(_attach);
    _owner?.removeListener(_send);
    _owner = null;
  }

  /// The owner of the tree is there from the frame after semantics go on.
  void _attach() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final view = RendererBinding.instance.renderViews.firstOrNull;
      final owner = SemanticsBinding.instance.semanticsEnabled
          ? view?.owner?.semanticsOwner
          : null;
      if (owner == _owner) return;
      _owner?.removeListener(_send);
      _owner = owner?..addListener(_send);
      _send();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _send() {
    final view = RendererBinding.instance.renderViews.firstOrNull;
    final root = _owner?.rootSemanticsNode;
    if (view == null || root == null) return;
    final fields = macTextFields(root, view.flutterView.devicePixelRatio);
    // Most updates change no field.
    final now = '$fields';
    if (now == _sent) return;
    _sent = now;
    unawaited(
      _channel
          .invokeMethod<void>('fields', fields)
          .onError<MissingPluginException>((_, _) {}),
    );
  }
}

/// The text fields under [root]: where they are in the window (points from
/// its top left corner), their name, value and the text under them, which is
/// an error or a hint.
@visibleForTesting
List<Map<String, Object>> macTextFields(SemanticsNode root, double pixelRatio) {
  final fields = <Map<String, Object>>[];
  void visit(SemanticsNode node, Matrix4 before) {
    final transform = node.transform == null
        ? before
        : before.multiplied(node.transform!);
    final data = node.getSemanticsData();
    if (data.flagsCollection.isTextField && !data.flagsCollection.isReadOnly) {
      final rect = MatrixUtils.transformRect(transform, node.rect);
      final under = <String>[];
      node.visitChildren((child) {
        final text = child.getSemanticsData().label;
        if (text.isNotEmpty) under.add(text);
        return true;
      });
      fields.add({
        'x': rect.left / pixelRatio,
        'y': rect.top / pixelRatio,
        'width': rect.width / pixelRatio,
        'height': rect.height / pixelRatio,
        'label': [
          data.label,
          data.hint,
        ].firstWhere((text) => text.isNotEmpty, orElse: () => data.tooltip),
        'value': data.value,
        'help': under.join('\n'),
      });
    }
    node.visitChildren((child) {
      visit(child, transform);
      return true;
    });
  }

  visit(root, Matrix4.identity());
  return fields;
}
