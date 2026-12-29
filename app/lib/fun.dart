// Small rewards: particle bursts, depth on scroll, countdown rings.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

const _colors = [Color(0xFFB8F35A), Color(0xFFFFC14D), Color(0xFFFF6B5E), Color(0xFF6EC6FF)];

/// Confetti from a point (as a fraction of the screen). Removes itself.
void burst(BuildContext context, {int count = 40, Alignment at = Alignment.center}) {
  final overlay = Overlay.of(context);
  late final OverlayEntry e;
  e = OverlayEntry(
    builder: (_) => IgnorePointer(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 800),
        onEnd: () => e.remove(),
        builder: (_, t, __) => CustomPaint(size: Size.infinite, painter: _Burst(t, count, at)),
      ),
    ),
  );
  overlay.insert(e);
}

class _Burst extends CustomPainter {
  final double t;
  final int count;
  final Alignment at;
  _Burst(this.t, this.count, this.at);

  @override
  void paint(Canvas canvas, Size size) {
    final o = at.alongSize(size);
    final r = Random(7);
    for (var i = 0; i < count; i++) {
      final a = r.nextDouble() * 2 * pi, v = 80 + r.nextDouble() * 220;
      final p = o + Offset(cos(a) * v * t, sin(a) * v * t + 260 * t * t);
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(a + t * 8);
      canvas.drawRect(const Rect.fromLTWH(-5, -3, 10, 6), Paint()..color = _colors[i % 4].withAlpha((255 * (1 - t)).round()));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Burst old) => old.t != t;
}

/// Tips a list card back as it nears the bottom of the screen.
class Tip extends StatelessWidget {
  final ScrollController scroll;
  final Widget child;
  const Tip({super.key, required this.scroll, required this.child});

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: scroll,
        child: child,
        builder: (c, child) {
          var t = 0.0;
          final box = c.findRenderObject() as RenderBox?;
          if (box != null && box.attached && box.hasSize) {
            final h = MediaQuery.of(c).size.height;
            t = ((box.localToGlobal(Offset.zero).dy - h * 0.62) / (h * 0.38)).clamp(0.0, 1.0);
          }
          final k = 1 - t * 0.07;
          return Transform(
            alignment: Alignment.topCenter,
            transform: Matrix4.diagonal3Values(k, k, 1)
              ..setEntry(3, 2, 0.0012)
              ..rotateX(-t * 0.5),
            child: child,
          );
        },
      );
}

/// Days left as a ring that fills up and turns red as the date nears.
class Countdown extends StatelessWidget {
  final int days;
  const Countdown(this.days, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = days <= 3 ? _colors[2] : (days <= 14 ? _colors[1] : _colors[0]);
    return SizedBox(
      width: 46,
      height: 46,
      child: Stack(fit: StackFit.expand, children: [
        CircularProgressIndicator(value: (1 - days / 45).clamp(0.05, 1.0), color: c, backgroundColor: c.withAlpha(40), strokeWidth: 4),
        Center(child: Text(days > 99 ? '99+' : '$days', style: GoogleFonts.spaceGrotesk(fontSize: 15, fontWeight: FontWeight.w600, color: c))),
      ]),
    );
  }
}
