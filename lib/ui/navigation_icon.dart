import 'package:flutter/material.dart';

/// The five fixed navigation outlines match assets/navigation/*.svg. Paint
/// them directly so a new shell does not wait for SVG loading or decoding.
class NavigationIcon extends StatelessWidget {
  const NavigationIcon({
    super.key,
    required this.asset,
    required this.color,
    this.size = 25,
  });

  final String asset;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _NavigationIconPainter(asset, color)),
  );
}

class _NavigationIconPainter extends CustomPainter {
  _NavigationIconPainter(this.asset, this.color);
  final String asset;
  final Color color;

  static final _outlines = <String, List<Path>>{
    'assets/navigation/parse.svg': [
      Path()
        ..moveTo(9.2, 14.8)
        ..relativeArcToPoint(
          const Offset(5.8, 0),
          radius: const Radius.circular(4.1),
          clockwise: false,
        )
        ..relativeLineTo(3.7, -3.7)
        ..relativeArcToPoint(
          const Offset(-5.8, -5.8),
          radius: const Radius.circular(4.1),
          clockwise: false,
        )
        ..relativeLineTo(-2, 2),
      Path()
        ..moveTo(14.8, 9.2)
        ..relativeArcToPoint(
          const Offset(-5.8, 0),
          radius: const Radius.circular(4.1),
          clockwise: false,
        )
        ..relativeLineTo(-3.7, 3.7)
        ..relativeArcToPoint(
          const Offset(5.8, 5.8),
          radius: const Radius.circular(4.1),
          clockwise: false,
        )
        ..relativeLineTo(2, -2),
    ],
    'assets/navigation/search.svg': [
      Path()..addOval(
        Rect.fromCircle(center: const Offset(10.6, 10.6), radius: 6.8),
      ),
      Path()
        ..moveTo(15.6, 15.6)
        ..relativeLineTo(4.6, 4.6),
    ],
    'assets/navigation/cloud.svg': [
      Path()
        ..moveTo(6.4, 18.1)
        ..relativeArcToPoint(
          const Offset(-.7, -8.55),
          radius: const Radius.circular(4.3),
        )
        ..relativeArcToPoint(
          const Offset(12.08, -1.19),
          radius: const Radius.circular(6.25),
        )
        ..relativeArcToPoint(
          const Offset(-.28, 9.74),
          radius: const Radius.circular(4.9),
        )
        ..lineTo(6.4, 18.1)
        ..close(),
    ],
    'assets/navigation/downloads.svg': [
      Path()
        ..moveTo(12, 3.4)
        ..relativeLineTo(0, 11.3)
        ..relativeMoveTo(-4, -4)
        ..relativeLineTo(4, 4)
        ..relativeLineTo(4, -4),
      Path()
        ..moveTo(4.5, 15.3)
        ..relativeLineTo(0, 3.1)
        ..relativeArcToPoint(
          const Offset(2.1, 2.1),
          radius: const Radius.circular(2.1),
          clockwise: false,
        )
        ..relativeLineTo(10.8, 0)
        ..relativeArcToPoint(
          const Offset(2.1, -2.1),
          radius: const Radius.circular(2.1),
          clockwise: false,
        )
        ..relativeLineTo(0, -3.1),
    ],
    'assets/navigation/settings.svg': [
      Path()
        ..addOval(Rect.fromCircle(center: const Offset(12, 7.2), radius: 3.6)),
      Path()
        ..moveTo(4.7, 19.3)
        ..relativeCubicTo(.4, -3.3, 3.25, -5.1, 7.3, -5.1)
        ..relativeCubicTo(4.05, 0, 6.9, 1.8, 7.3, 5.1)
        ..relativeCubicTo(.08, .66, -.48, 1.1, -1.1, 1.1)
        ..lineTo(5.8, 20.4)
        ..relativeCubicTo(-.62, 0, -1.18, -.44, -1.1, -1.1)
        ..close(),
    ],
  };

  @override
  void paint(Canvas canvas, Size size) {
    final paths = _outlines[asset];
    assert(paths != null, 'Unknown navigation outline: $asset');
    if (paths == null) return;
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    for (final path in paths) {
      canvas.drawPath(path, stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NavigationIconPainter oldDelegate) =>
      oldDelegate.asset != asset || oldDelegate.color != color;
}
