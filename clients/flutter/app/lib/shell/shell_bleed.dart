// SPDX-License-Identifier: MPL-2.0
//
// DSN-040: a hero's art runs on under the floating glass sidebar or rail
// of a computer or tablet. The pages stay clipped to their box — cards of
// a row scrolled to the start never slide under the panel's labels — and
// only the heroes (Home, Detail) reach past it: each hero's art layer is
// drawn a second time by the shell, in the strip under the panel, glued
// to the hero by a [LayerLink] (it follows scrolling and page transitions
// in the same frame).

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/hero_scrim.dart' show HeroGlare;
import 'section_active.dart';

/// The room on the start side under the shell's floating panel, and the
/// shell's layer the heroes' art is continued in.
class ShellBleed extends InheritedWidget {
  const ShellBleed({
    super.key,
    required this.start,
    this.host,
    required super.child,
  });

  /// Logical pixels from the page's start edge to the window's.
  final double start;

  /// Where heroes register their art for the strip under the panel.
  final ShellBleedHost? host;

  static ShellBleed? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellBleed>();

  /// The room for [context]'s page; 0 without a panel (phones, TVs).
  static double startOf(BuildContext context) => _of(context)?.start ?? 0;

  /// The shell's layer for [context]'s page; null without a panel.
  static ShellBleedHost? hostOf(BuildContext context) => _of(context)?.host;

  @override
  bool updateShouldNotify(ShellBleed old) =>
      old.start != start || old.host != host;
}

/// One hero's art drawn under the panel.
class _BleedEntry {
  _BleedEntry(this.link, this.size, this.child);

  final LayerLink link;
  final ValueNotifier<Size> size;
  final ValueNotifier<Widget> child;
}

/// The heroes currently built; [ShellBleedLayer] draws them.
class ShellBleedHost extends ChangeNotifier {
  final _entries = <_BleedEntry>[];

  List<_BleedEntry> get _all => List.unmodifiable(_entries);

  /// How many heroes are registered (tests).
  @visibleForTesting
  int get length => _entries.length;

  bool _disposed = false;

  void _add(_BleedEntry e) {
    if (_disposed) return;
    _entries.add(e);
    notifyListeners();
  }

  /// A hero goes away while the tree is locked (unmounting): the layer
  /// rebuilds after it (an unpainted hero shows nothing meanwhile).
  void _remove(_BleedEntry e) {
    if (_disposed || !_entries.remove(e)) return;
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A hero's art layer, laid out from the window's start edge (it already
/// runs [ShellBleed.startOf] past the page): drawn in the page as usual
/// and, clipped to the strip under the panel, by the shell.
class ShellBleedArt extends StatefulWidget {
  const ShellBleedArt({super.key, required this.child, this.under});

  /// The art as the page draws it.
  final Widget child;

  /// What the strip under the panel shows instead of [child] (a still
  /// picture under a playing trailer); [child] by default.
  final Widget? under;

  @override
  State<ShellBleedArt> createState() => _ShellBleedArtState();
}

class _ShellBleedArtState extends State<ShellBleedArt> {
  final _link = LayerLink();
  final _size = ValueNotifier<Size>(Size.zero);
  final _child = ValueNotifier<Widget>(const SizedBox.shrink());
  bool _first = true;

  /// The shell's layer, when there is a panel to run under.
  ShellBleedHost? _host;

  /// Registered with [_entryHost] (only while the hero is on screen: its
  /// section is shown and no page covers it).
  _BleedEntry? _entry;
  ShellBleedHost? _entryHost;

  /// The art as the shell draws it. There it stands outside of this page, so
  /// it takes along how bright the picture is: the shade over it would be
  /// at its strongest there, a dark strip with a hard edge (DSN-053).
  void _tell() {
    final under = HeroGlare(
      glare: HeroGlare.of(context),
      child: widget.under ?? widget.child,
    );
    if (_first) {
      // Nothing of the shell listens yet.
      _first = false;
      _child.value = under;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _child.value = under;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _host = ShellBleed.startOf(context) > 0 ? ShellBleed.hostOf(context) : null;
    final shown =
        _host != null &&
        SectionActive.of(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!shown || _entryHost != _host) _detach();
    _tell();
    if (shown) _attach();
  }

  void _attach() {
    final host = _host!;
    if (_entry != null) return;
    final e = _BleedEntry(_link, _size, _child);
    _entry = e;
    _entryHost = host;
    // Not during build: the shell's layer is outside this subtree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_entry == e && _host == host) host._add(e);
    });
  }

  @override
  void didUpdateWidget(ShellBleedArt old) {
    super.didUpdateWidget(old);
    _tell();
  }

  void _detach() {
    final e = _entry, host = _entryHost;
    _entry = null;
    _entryHost = null;
    // Not added yet: the pending callback sees [_entry] changed.
    if (e != null) host?._remove(e);
  }

  @override
  void dispose() {
    _detach();
    _size.dispose();
    _child.dispose();
    super.dispose();
  }

  /// Told after a frame: the hero may be gone by then.
  void _sized(Size s) {
    if (mounted) _size.value = s;
  }

  @override
  Widget build(BuildContext context) {
    // The same structure whether shown or not, so the art keeps its state.
    if (_host == null) return widget.child;
    return CompositedTransformTarget(
      link: _link,
      child: _SizeTap(onSize: _sized, child: widget.child),
    );
  }
}

/// Reports its size after layout (in a post-frame callback).
class _SizeTap extends SingleChildRenderObjectWidget {
  const _SizeTap({required this.onSize, super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeTap(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderSizeTap r) =>
      r.onSize = onSize;
}

class _RenderSizeTap extends RenderProxyBox {
  _RenderSizeTap(this.onSize);

  ValueChanged<Size> onSize;
  Size? _told;

  @override
  void performLayout() {
    super.performLayout();
    final s = size;
    if (s == _told) return;
    _told = s;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
  }
}

/// The shell's layer under the panel: every registered hero's art,
/// clipped to the [start] px strip on the window's start side. Painted
/// after the page and before the panel; a hero that is not painted (an
/// inactive section, a page under another) shows nothing here.
class ShellBleedLayer extends StatelessWidget {
  const ShellBleedLayer({super.key, required this.host, required this.start});

  final ShellBleedHost host;
  final double start;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ListenableBuilder(
          listenable: host,
          builder: (context, _) => Stack(
            clipBehavior: Clip.none,
            children: [
              for (final e in host._all)
                Positioned(
                  left: 0,
                  top: 0,
                  child: CompositedTransformFollower(
                    link: e.link,
                    showWhenUnlinked: false,
                    child: ValueListenableBuilder<Size>(
                      valueListenable: e.size,
                      builder: (context, size, _) => SizedBox.fromSize(
                        size: size,
                        child: ClipRect(
                          clipper: _Strip(start, rtl: rtl),
                          child: ValueListenableBuilder<Widget>(
                            valueListenable: e.child,
                            builder: (context, child, _) => child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The [width] px on the start side of the art.
class _Strip extends CustomClipper<Rect> {
  const _Strip(this.width, {required this.rtl});

  final double width;
  final bool rtl;

  @override
  Rect getClip(Size size) => rtl
      ? Rect.fromLTWH(size.width - width, 0, width, size.height)
      : Rect.fromLTWH(0, 0, width, size.height);

  @override
  bool shouldReclip(_Strip old) => old.width != width || old.rtl != rtl;
}
