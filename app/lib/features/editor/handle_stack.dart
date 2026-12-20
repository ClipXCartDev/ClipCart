import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../models/editor_state.dart' show keepInside;

/// The width and height of a corner handle's touch target.
const double kHandleTarget = 40;

/// A selected layer with its buttons round it.
///
/// The first child is the layer; the rest are [kHandleTarget] square buttons
/// in a [Positioned] that only names its corner (left or right, top or
/// bottom). This decides where the corner is:
///
/// - On a layer too small to hold them apart they spread out round it, so a
///   size 1 caption still has four buttons to press and a middle to drag
///   (client, 2026-12-16). Pinned to the layer's own corners they all landed
///   on one spot and only the last could be pressed.
/// - They stay on the picture, where a finger reaches them.
class HandleStack extends Stack {
  const HandleStack({
    super.key,
    required this.frame,
    required this.centre,
    this.inside = false,
    required super.children,
  }) : super(clipBehavior: Clip.none);

  /// The frame the layer is on, and where on it the layer's centre is.
  final Size frame;
  final Offset centre;

  /// The layer is moved in to keep it whole on the frame ([keepInside]).
  final bool inside;

  @override
  RenderStack createRenderObject(BuildContext context) => _RenderHandleStack(
        frame,
        centre,
        inside,
        alignment: alignment,
        textDirection: textDirection ?? Directionality.maybeOf(context),
        fit: fit,
      );

  @override
  void updateRenderObject(BuildContext context, covariant RenderStack renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderHandleStack).place(frame, centre, inside);
  }
}

class _RenderHandleStack extends RenderStack {
  _RenderHandleStack(this._frame, this._centre, this._inside,
      {super.alignment, super.textDirection, super.fit})
      : super(clipBehavior: Clip.none);

  Size _frame;
  Offset _centre;
  bool _inside;

  /// Where the buttons' centres are: the area that counts as the layer.
  Rect _hold = Rect.zero;

  void place(Size frame, Offset centre, bool inside) {
    if (frame == _frame && centre == _centre && inside == _inside) return;
    _frame = frame;
    _centre = centre;
    _inside = inside;
    markNeedsLayout();
  }

  /// Leading edges of the near and the far button along one axis.
  (double, double) _axis(double extent, double gap, double centre, double frame) {
    final lead = (_inside ? keepInside(centre, extent, frame) : centre) - extent / 2;
    final spread = math.max(0.0, (gap + 2 - extent) / 2);
    var a = -19 - spread, b = extent - 21 + spread;
    // the circle may touch the edge of the picture; its padding may not matter
    final lo = -lead - 8, hi = frame - lead - kHandleTarget + 8;
    if (hi - lo < gap) return (a, b);
    if (a < lo) {
      a = lo;
      b = math.max(b, a + gap);
    }
    if (b > hi) {
      b = hi;
      a = math.min(a, b - gap);
    }
    return (math.max(a, lo), b);
  }

  @override
  void performLayout() {
    super.performLayout();
    // wider apart than tall, which leaves the middle free to take hold of
    final (x0, x1) = _axis(size.width, 64, _centre.dx, _frame.width);
    final (y0, y1) = _axis(size.height, kHandleTarget, _centre.dy, _frame.height);
    _hold = Rect.fromLTRB(x0, y0, x1, y1).translate(kHandleTarget / 2, kHandleTarget / 2);
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final pd = c.parentData! as StackParentData;
      if (pd.isPositioned) pd.offset = Offset(pd.left != null ? x0 : x1, pd.top != null ? y0 : y1);
    }
  }

  /// The buttons sit outside the layer's own box, which would not be asked.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (hitTestChildren(result, position: position) ||
        (childCount > 1 &&
            _hold.contains(position) &&
            firstChild!.hitTest(result, position: firstChild!.size.center(Offset.zero)))) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}
