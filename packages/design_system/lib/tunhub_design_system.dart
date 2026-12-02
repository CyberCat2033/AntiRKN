import 'dart:async';
import 'dart:math' as math;
import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

abstract final class AppLayout {
  static const compact = 600.0;
  static const expanded = 840.0;
  static const large = 1200.0;
  static const gap = 16.0;
  static const smallGap = 8.0;
  static const contentWidth = 1040.0;
  static const radius = 18.0;
  static const padding = EdgeInsets.all(24);

  static EdgeInsets screenPadding(BuildContext context) =>
      EdgeInsets.all(MediaQuery.sizeOf(context).width < compact ? 16 : 24);
}

enum MotionPreference { system, reduced, off }

abstract final class AppMotion {
  static const standard = Duration(milliseconds: 220);
  static const reduced = Duration(milliseconds: 80);
  static Duration navigationDuration(
    BuildContext context,
    MotionPreference preference,
  ) {
    final base = duration(context, preference);
    if (base != standard) return base;
    return Duration(
      milliseconds: MediaQuery.sizeOf(context).width >= AppLayout.compact
          ? 180
          : 240,
    );
  }

  static const curve = Curves.easeOutCubic;

  static Duration duration(BuildContext context, MotionPreference preference) {
    if (MediaQuery.disableAnimationsOf(context) ||
        preference == MotionPreference.off) {
      return Duration.zero;
    }
    return preference == MotionPreference.reduced ? reduced : standard;
  }
}

/// Share 0..1 an indeterminate indicator shows, standing still, while
/// animations are off (system setting or the app's motion setting).
const appStillProgress = 0.25;

/// The M3 linear progress indicator of every screen. Without a known [value]
/// it runs only while animations are on; otherwise it stands still at
/// [stillValue] (a visible share, never an empty track).
final class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    this.value,
    this.stillValue = appStillProgress,
    this.minHeight,
    this.borderRadius,
    this.semanticsLabel,
  });
  final double? value;
  final double stillValue;
  final double? minHeight;
  final BorderRadiusGeometry? borderRadius;
  final String? semanticsLabel;
  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    value:
        value ?? (MediaQuery.disableAnimationsOf(context) ? stillValue : null),
    minHeight: minHeight,
    borderRadius: borderRadius,
    semanticsLabel: semanticsLabel,
  );
}

/// The M3 circular progress indicator of every screen; like [AppProgressBar]
/// it stands still at [stillValue] while animations are off.
final class AppProgressRing extends StatelessWidget {
  const AppProgressRing({
    super.key,
    this.value,
    this.stillValue = appStillProgress,
    this.strokeWidth,
    this.semanticsLabel,
  });
  final double? value;
  final double stillValue;
  final double? strokeWidth;
  final String? semanticsLabel;
  @override
  Widget build(BuildContext context) => CircularProgressIndicator(
    value:
        value ?? (MediaQuery.disableAnimationsOf(context) ? stillValue : null),
    strokeWidth: strokeWidth,
    semanticsLabel: semanticsLabel,
  );
}

/// The small ring of running work: in place of a button's icon while the
/// work it started runs, and before the words of an [AppBusyLine].
final class AppBusyIcon extends StatelessWidget {
  const AppBusyIcon({super.key, this.size = 18});
  final double size;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: const AppProgressRing(strokeWidth: 2),
  );
}

/// Work the person waits for, in words: an [AppBusyIcon] before [label] in a
/// tonal pill as wide as its text, never a bare full-width bar.
///
/// It comes and goes through [AppDelayedStatus], so a short request does not
/// flash. With [keepLabel] the label stays as plain text while nothing runs:
/// a status line ("Waiting to be published") that gains the ring while work
/// on it runs.
class AppBusyLine extends StatelessWidget {
  const AppBusyLine({
    required this.label,
    this.busy = true,
    this.keepLabel = false,
    this.motion = MotionPreference.system,
    super.key,
  });
  final String label;
  final bool busy;
  final bool keepLabel;
  final MotionPreference motion;

  @override
  Widget build(BuildContext context) => AppDelayedStatus(
    motion: motion,
    idle: keepLabel
        ? Align(alignment: AlignmentDirectional.centerStart, child: Text(label))
        : null,
    child: busy ? _BusyPill(label: label) : null,
  );
}

/// [child] with an [AppBusyLine] floating over its top edge: background work
/// on a list or a page is shown without moving what lies under the pointer.
class AppBusyOverlay extends StatelessWidget {
  const AppBusyOverlay({
    required this.child,
    required this.busy,
    required this.label,
    this.motion = MotionPreference.system,
    super.key,
  });
  final Widget child;
  final bool busy;
  final String label;
  final MotionPreference motion;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      child,
      Positioned(
        top: AppLayout.smallGap,
        left: AppLayout.gap,
        right: AppLayout.gap,
        child: Center(
          child: AppDelayedStatus(
            motion: motion,
            child: busy ? _BusyPill(label: label, floating: true) : null,
          ),
        ),
      ),
    ],
  );
}

class _BusyPill extends StatelessWidget {
  const _BusyPill({required this.label, this.floating = false});
  final String label;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Align(
      alignment: floating ? Alignment.center : AlignmentDirectional.centerStart,
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Material(
          color: floating
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerHighest,
          elevation: floating ? 3 : 0,
          // One line reads as a pill; wrapped text keeps the app's radius.
          borderRadius: BorderRadius.circular(AppLayout.radius),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 16, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ExcludeSemantics(child: AppBusyIcon()),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The app mark as an indeterminate loader: light runs along the open ring,
/// the servers blink, the globe turns and the shield pulses. The shapes are
/// those of `apps/manager/assets/branding/app_icon.svg`; every color is a
/// [ColorScheme] role, so it follows light, dark and dynamic color. While
/// animations are off it draws the still mark and runs no ticker.
final class AppBrandLoader extends StatefulWidget {
  const AppBrandLoader({super.key, this.size = 132, this.semanticsLabel});
  final double size;
  final String? semanticsLabel;

  /// One loop: ring, globe, ring, shield, ring, servers.
  static const period = Duration(milliseconds: 2700);

  @override
  State<AppBrandLoader> createState() => _AppBrandLoaderState();
}

class _AppBrandLoaderState extends State<AppBrandLoader>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: AppBrandLoader.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      container: true,
      label: widget.semanticsLabel,
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            isComplex: true,
            willChange: !still,
            painter: _BrandMarkPainter(
              progress: still ? null : _controller,
              scheme: Theme.of(context).colorScheme,
            ),
          ),
        ),
      ),
    );
  }
}

typedef _BrandArc = ({Path path, double start, double sweep});

final class _BrandMarkPainter extends CustomPainter {
  _BrandMarkPainter({required this.progress, required this.scheme})
    : super(repaint: progress);

  /// The loop 0..1, or null for the still mark.
  final Animation<double>? progress;
  final ColorScheme scheme;

  // Coordinates of the foreground group of app_icon.svg (before its
  // `translate(12.5 13.5) scale(.75)`); [_viewport] crops the empty margin.
  // The group sits 1 icon unit left of the canvas centre so the bright parts
  // (ring, globe, shield) look centred; [_center] is the canvas centre in
  // group coordinates, so the loader matches the launch-screen mark.
  static const _center = Offset(54 + 1 / 0.75, 54);
  static const _viewport = 88.0;
  static const _ringCenter = Offset(55, 53);
  static const _ringMid = 31.0;
  static const _ringOuter = 32.5;
  static const _bladeYs = [41.4, 53.0, 64.6];
  static const _globeCenter = Offset(74.5, 33);
  static const _globeR = 13.0;
  static const _shieldCenter = Offset(68, 75.2);

  // The globe turns a quarter (one meridian step) per loop, with a boost
  // while it is lit, so the loop is seamless.
  static const _globeVelocity = (math.pi / 2) / (1 + 1.6 * 0.10 * 2 / math.pi);
  static const _globeBoost = _globeVelocity * 1.6;

  static final _arcs = <_BrandArc>[
    _arc(28.35, 34.40, 62.39, 21.35, 60.32, 23.98, 32.10, 34.40),
    _arc(86.45, 44.81, 82.60, 70.16, 82.60, 63.42, 83.87, 46.94),
    _arc(58.10, 85.35, 28.35, 71.60, 32.10, 71.60, 56.00, 82.48),
  ];
  static final _globeClip = Path()
    ..addOval(Rect.fromCircle(center: Offset.zero, radius: _globeR));
  static final _stillMeridians = Path()
    ..moveTo(0, -_globeR)
    ..arcToPoint(
      const Offset(0, _globeR),
      radius: const Radius.circular(20),
      clockwise: false,
    )
    ..moveTo(0, -_globeR)
    ..arcToPoint(const Offset(0, _globeR), radius: const Radius.circular(20));
  static final _shieldAtRest = _shield(0);

  static _BrandArc _arc(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
    double x4,
    double y4,
  ) {
    final start = math.atan2(y1 - _ringCenter.dy, x1 - _ringCenter.dx);
    final end = math.atan2(y2 - _ringCenter.dy, x2 - _ringCenter.dx);
    final path = Path()
      ..moveTo(x1, y1)
      ..arcToPoint(Offset(x2, y2), radius: const Radius.circular(_ringOuter))
      ..lineTo(x3, y3)
      ..arcToPoint(
        Offset(x4, y4),
        radius: const Radius.circular(29.5),
        clockwise: false,
      )
      ..close();
    return (path: path, start: start, sweep: end - start);
  }

  /// The shield with the lock; [lift] raises the shackle.
  static Path _shield(double lift) => Path()
    ..fillType = PathFillType.evenOdd
    ..moveTo(66.2, 61.3)
    ..quadraticBezierTo(68.0, 60.6, 69.8, 61.3)
    ..lineTo(78.6, 64.7)
    ..quadraticBezierTo(80.5, 65.4, 80.5, 67.5)
    ..lineTo(80.5, 71.2)
    ..cubicTo(80.5, 79.8, 75.2, 85.8, 69.4, 89.1)
    ..quadraticBezierTo(68.0, 89.8, 66.6, 89.1)
    ..cubicTo(60.8, 85.8, 55.5, 79.8, 55.5, 71.2)
    ..lineTo(55.5, 67.5)
    ..quadraticBezierTo(55.5, 65.4, 57.4, 64.7)
    ..close()
    ..moveTo(63.3, 72.0)
    ..lineTo(63.3, 70.8 - lift)
    ..arcToPoint(Offset(72.7, 70.8 - lift), radius: const Radius.circular(4.7))
    ..lineTo(72.7, 72.0)
    ..lineTo(73.1, 72.0)
    ..arcToPoint(const Offset(75.1, 74.0), radius: const Radius.circular(2))
    ..lineTo(75.1, 80.2)
    ..arcToPoint(const Offset(73.1, 82.2), radius: const Radius.circular(2))
    ..lineTo(62.9, 82.2)
    ..arcToPoint(const Offset(60.9, 80.2), radius: const Radius.circular(2))
    ..lineTo(60.9, 74.0)
    ..arcToPoint(const Offset(62.9, 72.0), radius: const Radius.circular(2))
    ..close()
    ..moveTo(65.6, 72.0)
    ..lineTo(65.6, 70.8 - lift)
    ..arcToPoint(Offset(70.4, 70.8 - lift), radius: const Radius.circular(2.4))
    ..lineTo(70.4, 72.0)
    ..close()
    ..moveTo(67.1, 77.28)
    ..arcToPoint(
      const Offset(68.9, 77.28),
      radius: const Radius.circular(1.65),
      largeArc: true,
    )
    ..lineTo(68.9, 79.5)
    ..arcToPoint(const Offset(68.6, 79.8), radius: const Radius.circular(0.3))
    ..lineTo(67.4, 79.8)
    ..arcToPoint(const Offset(67.1, 79.5), radius: const Radius.circular(0.3))
    ..close();

  bool get _still => progress == null;

  /// Accent of the lit parts: lighter than [ColorScheme.primary] in a dark
  /// theme, deeper in a light one, so it never fades into the surface.
  Color get _highlight => scheme.onPrimaryContainer;

  /// Light halos are fainter on a light surface.
  double get _glow => scheme.brightness == Brightness.dark ? 1 : 0.62;

  double _globeSpin(double p) {
    if (_still) return 0;
    final boost = p <= 0.28
        ? 0.0
        : p >= 0.38
        ? _globeBoost * 0.10 * (2 / math.pi)
        : _globeBoost *
              0.10 *
              (1 - math.cos((p - 0.28) / 0.10 * math.pi)) /
              math.pi;
    return _globeVelocity * p + boost;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;
    final p = (progress?.value ?? 0) % 1.0;

    var arc = -1;
    var arcT = 0.0, globeBoost = 0.0, shieldPulse = 0.0;
    if (!_still) {
      if (p < 0.28) {
        arc = 0;
        arcT = p / 0.28;
      } else if (p < 0.38) {
        globeBoost = math.sin((p - 0.28) / 0.10 * math.pi);
      } else if (p < 0.60) {
        arc = 1;
        arcT = (p - 0.38) / 0.22;
      } else if (p < 0.70) {
        shieldPulse = math.sin((p - 0.60) / 0.10 * math.pi);
      } else if (p < 0.90) {
        arc = 2;
        arcT = (p - 0.70) / 0.20;
      }
    }

    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(side / _viewport)
      ..translate(-_center.dx, -_center.dy);
    _paintRing(canvas, arc, arcT);
    _paintServers(canvas, p);
    _paintGlobe(canvas, _globeSpin(p), globeBoost);
    _paintShield(canvas, p, shieldPulse);
    if (arc >= 0) _paintComet(canvas, _arcs[arc], arcT);
    canvas.restore();
  }

  void _paintRing(Canvas canvas, int active, double t) {
    final primary = scheme.primary;
    final base = Paint()..color = primary;
    for (var i = 0; i < _arcs.length; i++) {
      final arc = _arcs[i];
      canvas.drawPath(arc.path, base);
      if (i != active) continue;

      final pad = 0.40 * arc.sweep;
      final span = arc.sweep + 2 * pad;
      final wave = pad + t * arc.sweep;
      final half = 0.34 * arc.sweep;
      final stops = [
        ((wave - half) / span).clamp(0.0, 1.0),
        (wave / span).clamp(0.0, 1.0),
        ((wave + half) / span).clamp(0.0, 1.0),
      ];
      final rotation = GradientRotation(arc.start - pad);
      final halo = primary.withValues(alpha: 0.34 * _glow);
      final mid = Rect.fromCircle(center: _ringCenter, radius: _ringMid);
      canvas.drawArc(
        mid,
        arc.start,
        arc.sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 6.45
          ..shader = SweepGradient(
            endAngle: span,
            transform: rotation,
            stops: stops,
            colors: [
              halo.withValues(alpha: 0),
              halo,
              halo.withValues(alpha: 0),
            ],
          ).createShader(mid),
      );
      final lit = Color.lerp(primary, _highlight, 0.85)!;
      canvas.drawPath(
        arc.path,
        Paint()
          ..shader =
              SweepGradient(
                endAngle: span,
                transform: rotation,
                stops: stops,
                colors: [
                  lit.withValues(alpha: 0),
                  lit,
                  lit.withValues(alpha: 0),
                ],
              ).createShader(
                Rect.fromCircle(center: _ringCenter, radius: _ringOuter),
              ),
      );
    }
  }

  void _paintComet(Canvas canvas, _BrandArc arc, double t) {
    final primary = scheme.primary;
    for (var i = 5; i >= 0; i--) {
      final trail = t - i * 0.055;
      if (trail < -0.02 || trail > 1.02) continue;
      final at = trail.clamp(0.0, 1.0);
      final angle = arc.start + arc.sweep * at;
      final center = Offset(
        _ringCenter.dx + math.cos(angle) * _ringMid,
        _ringCenter.dy + math.sin(angle) * _ringMid,
      );
      final alpha =
          (math.pow(1 - i / 6, 1.6) * math.sin(at * math.pi) * 0.78 * _glow)
              .clamp(0.0, 1.0)
              .toDouble();
      if (alpha < 0.01) continue;
      final radius = 5.4 * (1 - i / 7);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            stops: const [0.0, 0.35, 1.0],
            colors: [
              (i == 0 ? _highlight : primary).withValues(alpha: alpha),
              primary.withValues(alpha: alpha * 0.42),
              primary.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }
  }

  void _paintServers(Canvas canvas, double p) {
    final primary = scheme.primary;
    final body = Paint()..color = scheme.secondaryContainer;
    final bar = scheme.onSecondaryContainer.withValues(alpha: 0.45);
    for (var i = 0; i < _bladeYs.length; i++) {
      // Each blade lights up in turn after the last arc.
      var lit = 0.0, sheen = 0.5;
      if (!_still) {
        final trigger = (0.90 + i * 0.07) % 1.0;
        var distance = (p - trigger).abs();
        if (distance > 0.5) distance = 1 - distance;
        final e = (1 - distance / 0.085).clamp(0.0, 1.0);
        lit = e * e * (3 - 2 * e);
        sheen = (((p - trigger) + 1.085) % 1.0) / 0.17;
      }

      final y = _bladeYs[i];
      final dx = lit * 0.65;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(18.5 + dx, y - 5, 33.5, 10),
          const Radius.circular(5),
        ),
        body,
      );

      final led = Offset(25.3 + dx, y);
      final glowR = 4.8 + lit * 2.8;
      final glowA = ((0.28 + lit * 0.60) * _glow).clamp(0.0, 1.0);
      canvas
        ..drawCircle(
          led,
          glowR,
          Paint()
            ..shader = RadialGradient(
              stops: const [0.0, 0.45, 1.0],
              colors: [
                primary.withValues(alpha: glowA),
                primary.withValues(alpha: glowA * 0.3),
                primary.withValues(alpha: 0),
              ],
            ).createShader(Rect.fromCircle(center: led, radius: glowR)),
        )
        ..drawCircle(
          led,
          2.0 * (1 + lit * 0.18),
          Paint()..color = Color.lerp(primary, _highlight, lit * 0.55)!,
        );

      final barRect = Rect.fromLTWH(31.3 + dx, y - 1.3, 14.2, 2.6);
      final barShape = RRect.fromRectAndRadius(
        barRect,
        const Radius.circular(1.3),
      );
      if (lit > 0.01) {
        final c = sheen.clamp(0.0, 1.0);
        final peak = Color.lerp(
          bar,
          Color.lerp(primary, _highlight, 0.5),
          (lit * 0.85).clamp(0.0, 1.0),
        )!;
        canvas.drawRRect(
          barShape,
          Paint()
            ..shader = LinearGradient(
              stops: [
                (c - 0.34).clamp(0.0, 1.0),
                c,
                (c + 0.34).clamp(0.0, 1.0),
              ],
              colors: [bar, peak, bar],
            ).createShader(barRect),
        );
      } else {
        canvas.drawRRect(barShape, Paint()..color = bar);
      }
    }
  }

  void _paintGlobe(Canvas canvas, double spin, double boost) {
    final primary = scheme.primary;
    final haloA = ((0.14 + boost * 0.32) * _glow).clamp(0.0, 1.0);
    canvas.drawCircle(
      _globeCenter,
      21.5,
      Paint()
        ..shader = RadialGradient(
          stops: const [0.25, 0.65, 1.0],
          colors: [
            primary.withValues(alpha: haloA),
            primary.withValues(alpha: haloA * 0.25),
            primary.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: _globeCenter, radius: 21.5)),
    );

    final color = Color.lerp(
      primary,
      _highlight,
      (boost * 0.65).clamp(0.0, 1.0),
    )!;
    final lines = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeJoin = StrokeJoin.round
      ..color = color;

    canvas
      ..save()
      ..translate(_globeCenter.dx, _globeCenter.dy)
      ..scale(1 + boost * 0.035)
      ..save()
      ..clipPath(_globeClip)
      ..drawLine(
        const Offset(-_globeR, -3.9),
        const Offset(_globeR, -3.9),
        lines,
      )
      ..drawLine(
        const Offset(-_globeR, 3.9),
        const Offset(_globeR, 3.9),
        lines,
      );
    if (_still) {
      canvas.drawPath(_stillMeridians, lines);
    } else {
      // Two meridians a quarter turn apart; each one that reaches the rim
      // hides under the outline as the next one comes out of the middle.
      final phase = ((spin + math.pi / 4) % (math.pi / 2)) - math.pi / 2;
      for (final phi in [phase, phase + math.pi / 2]) {
        final s = math.sin(phi);
        final rx = s.abs() * _globeR;
        if (rx < 0.25) {
          canvas.drawLine(
            const Offset(0, -_globeR),
            const Offset(0, _globeR),
            lines,
          );
        } else {
          canvas.drawArc(
            Rect.fromCenter(
              center: Offset.zero,
              width: rx * 2,
              height: _globeR * 2,
            ),
            s >= 0 ? -math.pi / 2 : math.pi / 2,
            math.pi,
            false,
            lines,
          );
        }
      }
    }
    canvas
      ..restore()
      ..drawCircle(
        Offset.zero,
        _globeR,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = color,
      )
      ..restore();
  }

  void _paintShield(Canvas canvas, double p, double pulse) {
    final primary = scheme.primary;
    if (!_still && p >= 0.60 && p < 0.98) {
      // A ring spreads from the shield after it pulses.
      final rest = 1 - (p - 0.60) / 0.38;
      final eased = 1 - rest * rest * rest;
      final alpha = ((1 - eased) * 0.55 * _glow).clamp(0.0, 1.0);
      if (alpha > 0.005) {
        canvas.drawCircle(
          _shieldCenter,
          9.5 + 11.5 * eased,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 - 1.2 * eased
            ..color = primary.withValues(alpha: alpha),
        );
      }
    }
    final lift = pulse * 0.42;
    canvas
      ..save()
      ..translate(_shieldCenter.dx, _shieldCenter.dy)
      ..scale(1 + pulse * 0.04)
      ..translate(-_shieldCenter.dx, -_shieldCenter.dy)
      ..drawPath(
        lift < 0.001 ? _shieldAtRest : _shield(lift),
        Paint()
          ..color = Color.lerp(
            primary,
            _highlight,
            (pulse * 0.45).clamp(0.0, 1.0),
          )!,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_BrandMarkPainter old) =>
      old.scheme != scheme || old.progress != progress;
}

/// The startup screen: [AppBrandLoader] exactly in the centre, where the
/// Android launch screen draws the same mark, and [label] under it as an
/// [AppWaveText]. The caption sits below the centre, so it never moves the
/// mark. Fills the space it is given.
final class AppBrandLoadingView extends StatelessWidget {
  const AppBrandLoadingView({super.key, required this.label});
  final String label;

  /// The mark on phones: the largest that fits the 192dp circle of the
  /// Android 12+ splash icon (`tool/generate_app_icons.py` draws it at this
  /// size), so the launch screen turns into the loader without a jump.
  static const phoneMark = 176.0;

  /// How much larger the whole view (mark, caption and the gap between
  /// them) is on desktop, which has no launch screen to match.
  static const desktopScale = 1.3;

  /// The mark on desktop.
  static const desktopMark = 264.0 * desktopScale;
  static const _captionGap = 24.0;

  /// How far the drawn shapes reach below the centre (the shield tip, 35.8
  /// icon units), as a share of the loader size (an 88-unit viewport).
  static const _inkBelow = 35.8 / 88;

  @override
  Widget build(BuildContext context) {
    final phone = switch (Theme.of(context).platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => true,
      _ => false,
    };
    final scale = phone ? 1.0 : desktopScale;
    final mark = phone ? phoneMark : desktopMark;
    final captionGap = _captionGap * scale;
    final style = _AppWaveTextState.styleOf(context, scale);
    final captionHeight = MediaQuery.textScalerOf(
      context,
    ).scale(style.fontSize! * (style.height ?? 1.2));
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth, height = constraints.maxHeight;
        // A small window shrinks the mark until it and the caption fit.
        final size = math.max(
          48.0,
          math.min(
            mark,
            math.min(
              width - 2 * AppLayout.gap,
              (height / 2 - captionGap - captionHeight) / _inkBelow,
            ),
          ),
        );
        return SizedBox(
          width: width,
          height: height,
          child: Stack(
            children: [
              Center(
                child: AppBrandLoader(size: size, semanticsLabel: label),
              ),
              Positioned(
                left: AppLayout.gap,
                right: AppLayout.gap,
                top: height / 2 + size * _inkBelow + captionGap,
                child: ExcludeSemantics(
                  child: AppWaveText(label, scale: scale),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A one-line caption whose letters rise in turn, a wave that runs once per
/// half loop of [AppBrandLoader]. A new [text] fades in over the old one.
/// While animations are off it is plain text and runs no ticker.
final class AppWaveText extends StatefulWidget {
  const AppWaveText(this.text, {super.key, this.scale = 1});
  final String text;

  /// Enlarges the caption beyond its `titleMedium` size.
  final double scale;

  /// One wave across the text: half a loop of the brand mark.
  static const period = Duration(milliseconds: 1350);

  @override
  State<AppWaveText> createState() => _AppWaveTextState();
}

class _AppWaveTextState extends State<AppWaveText>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: AppWaveText.period,
  );

  static TextStyle styleOf(BuildContext context, [double scale = 1]) {
    final theme = Theme.of(context);
    final style = theme.textTheme.titleMedium!;
    return style.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: style.fontSize! * scale,
    );
  }

  /// The share of the period one letter spends lifted; the last letter
  /// lands as the period ends.
  static const _lift = 0.3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _wave(String text, TextStyle style) {
    final letters = text.characters.toList();
    final glyphs = [for (final c in letters) Text(c, style: style)];
    final amplitude =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) * 0.18;
    final step = letters.length < 2 ? 0.0 : (1 - _lift) / (letters.length - 1);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < glyphs.length; i++)
            Transform.translate(
              offset: Offset(
                0,
                -amplitude * _rise((_controller.value - i * step) % 1.0),
              ),
              child: glyphs[i],
            ),
        ],
      ),
    );
  }

  static double _rise(double t) =>
      t < _lift ? math.sin(t / _lift * math.pi) : 0;

  @override
  Widget build(BuildContext context) {
    final style = styleOf(context, widget.scale);
    final text = widget.text;
    if (MediaQuery.disableAnimationsOf(context)) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(text, style: style, maxLines: 1, softWrap: false),
      );
    }
    // A switcher keeps the duration its first child started with, so it is
    // never built while animations are off.
    return AnimatedSwitcher(
      duration: AppMotion.standard,
      switchInCurve: AppMotion.curve,
      switchOutCurve: AppMotion.curve,
      child: FittedBox(
        key: ValueKey(text),
        fit: BoxFit.scaleDown,
        child: _wave(text, style),
      ),
    );
  }
}

/// Opens a full page above the current one with the shared-axis transition
/// of nested pages; [motion] and the system setting can turn it off.
Future<T?> pushAppPage<T>(
  BuildContext context, {
  required MotionPreference motion,
  required WidgetBuilder builder,
}) {
  final duration = AppMotion.duration(context, motion);
  return Navigator.of(context).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (context, _, _) => builder(context),
      transitionsBuilder: (context, animation, secondary, child) =>
          SharedAxisTransition(
            animation: animation,
            secondaryAnimation: secondary,
            transitionType: SharedAxisTransitionType.scaled,
            fillColor: Theme.of(context).scaffoldBackgroundColor,
            child: child,
          ),
    ),
  );
}

/// Material container transform: the tapped surface becomes the details page.
class AppOpenContainer extends StatelessWidget {
  const AppOpenContainer({
    required this.closedBuilder,
    required this.openBuilder,
    this.onClosed,
    this.motion = MotionPreference.system,
    super.key,
  });
  final Widget Function(BuildContext, VoidCallback) closedBuilder;
  final Widget Function(BuildContext, VoidCallback) openBuilder;
  final VoidCallback? onClosed;
  final MotionPreference motion;
  @override
  Widget build(BuildContext context) => OpenContainer<void>(
    tappable: false,
    closedElevation: 0,
    openElevation: 0,
    closedColor: Theme.of(context).colorScheme.surfaceContainerLow,
    openColor: Theme.of(context).scaffoldBackgroundColor,
    closedShape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppLayout.radius),
    ),
    transitionType: ContainerTransitionType.fadeThrough,
    transitionDuration:
        AppMotion.duration(context, motion) == AppMotion.standard
        ? const Duration(milliseconds: 300)
        : AppMotion.duration(context, motion),
    closedBuilder: closedBuilder,
    openBuilder: (context, close) => openBuilder(context, () => close()),
    onClosed: (_) => onClosed?.call(),
  );
}

/// Deliberate edit-mode entry, additions and confirmed deletions.
abstract final class AppHaptics {
  static const _channel = MethodChannel('org.tunhub/haptics');
  static void selection() => _selection('press', HapticFeedback.selectionClick);
  static void dragStart() =>
      _selection('dragStart', HapticFeedback.heavyImpact);
  static void dragTick() =>
      _selection('dragTick', HapticFeedback.selectionClick);

  static void _selection(String kind, Future<void> Function() fallback) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      _impact(fallback);
      return;
    }
    unawaited(
      _channel.invokeMethod<void>(kind).catchError((Object _) {
        _impact(fallback);
      }),
    );
  }

  static void added() => _impact(HapticFeedback.lightImpact);
  static void deleted() => _impact(HapticFeedback.mediumImpact);

  static void _impact(Future<void> Function() impact) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    unawaited(impact().catchError((Object _) {}));
  }
}

/// Keeps page state mounted while animating navigation between sections.
class AppPageSwitch extends StatefulWidget {
  const AppPageSwitch({
    required this.index,
    required this.children,
    this.depth,
    this.motion = MotionPreference.system,
    super.key,
  });
  final int index;
  final List<Widget> children;

  /// Null for peer sections; otherwise the actual navigation depth.
  final int? depth;
  final MotionPreference motion;
  @override
  State<AppPageSwitch> createState() => _AppPageSwitchState();
}

/// Hidden pages retain drafts but must not intercept Back or keyboard focus.
class AppPageVisibility extends InheritedWidget {
  const AppPageVisibility({
    required this.active,
    required super.child,
    super.key,
  });
  final bool active;
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPageVisibility>()?.active ??
      true;
  @override
  bool updateShouldNotify(AppPageVisibility oldWidget) =>
      active != oldWidget.active;
}

class _AppPageSwitchState extends State<AppPageSwitch>
    with TickerProviderStateMixin {
  final primaryAnimations = <AnimationController>[];
  final secondaryAnimations = <AnimationController>[];

  /// The transition wrapping a page changes type (shared axis or fade
  /// through) with the kind of navigation and with reduced motion. A global
  /// key moves the page subtree into the new wrapper instead of remounting
  /// it, so drafts, scroll positions and focus survive every transition.
  /// A child with its own key keeps its page even when its position changes.
  final pageKeys = <GlobalKey>[];
  final keyedPages = <Key, GlobalKey>{};
  GlobalKey pageKey(int i) {
    final key = widget.children[i].key;
    if (key == null) return pageKeys[i];
    return keyedPages.putIfAbsent(
      key,
      () => GlobalKey(debugLabel: 'AppPageSwitch page $key'),
    );
  }

  void ensureAnimations() {
    while (primaryAnimations.length < widget.children.length) {
      primaryAnimations.add(AnimationController(vsync: this, value: 1));
      secondaryAnimations.add(AnimationController(vsync: this));
    }
    while (pageKeys.length < widget.children.length) {
      pageKeys.add(GlobalKey(debugLabel: 'AppPageSwitch page'));
    }
  }

  late final animation = AnimationController(vsync: this, value: 1)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted && previous != null) {
        setState(() => previous = null);
      }
    });
  int? previous;
  bool opening = true;
  bool hierarchical = false;

  void updateDuration() {
    ensureAnimations();
    animation.duration = AppMotion.navigationDuration(context, widget.motion);
    for (final controller in [...primaryAnimations, ...secondaryAnimations]) {
      controller.duration = animation.duration;
    }
    if (animation.duration == Duration.zero) {
      for (final controller in primaryAnimations) {
        controller.value = 1;
      }
      for (final controller in secondaryAnimations) {
        controller.value = 0;
      }
      animation.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    updateDuration();
  }

  @override
  void didUpdateWidget(AppPageSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    updateDuration();
    // Pages can disappear (a settings destination turned off): never animate
    // from or keep painting a page that no longer exists.
    if (previous != null && previous! >= widget.children.length) {
      previous = null;
    }
    if (oldWidget.index == widget.index) return;
    if (oldWidget.index >= widget.children.length) {
      previous = null;
      primaryAnimations[widget.index].value = 1;
      secondaryAnimations[widget.index].value = 0;
      animation.value = 1;
      return;
    }
    hierarchical = widget.depth != null && widget.depth != oldWidget.depth;
    opening = (widget.depth ?? 0) > (oldWidget.depth ?? 0);
    // A quick Back reverses the current reveal at exactly the same position.
    final reversing = animation.isAnimating && previous == widget.index;
    final start = reversing ? 1 - animation.value : 0.0;
    previous = oldWidget.index;
    final incoming = widget.index, outgoing = oldWidget.index;
    if (!hierarchical && reversing) {
      primaryAnimations[incoming].forward();
      secondaryAnimations[incoming].reverse();
      primaryAnimations[outgoing].reverse();
      secondaryAnimations[outgoing].forward();
    } else if (opening || !hierarchical) {
      if (!reversing) {
        primaryAnimations[incoming].value = 0;
        secondaryAnimations[incoming].value = 0;
        primaryAnimations[outgoing].value = 1;
        secondaryAnimations[outgoing].value = 0;
      }
      primaryAnimations[incoming].forward();
      secondaryAnimations[outgoing].forward();
    } else {
      if (!reversing) {
        primaryAnimations[outgoing].value = 1;
        secondaryAnimations[outgoing].value = 0;
        primaryAnimations[incoming].value = 1;
        secondaryAnimations[incoming].value = 1;
      }
      primaryAnimations[outgoing].reverse();
      secondaryAnimations[incoming].reverse();
    }
    if (animation.duration == Duration.zero) {
      previous = null;
      animation.value = 1;
    } else {
      animation.forward(from: start);
    }
  }

  @override
  void dispose() {
    animation.dispose();
    for (final controller in [...primaryAnimations, ...secondaryAnimations]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = AppPageVisibility.of(context);
    final spatial =
        hierarchical &&
        AppMotion.duration(context, widget.motion) == AppMotion.standard;
    final foreground = opening ? widget.index : previous;
    final fill = Theme.of(context).scaffoldBackgroundColor;
    Widget page(int i) =>
        RepaintBoundary(key: pageKey(i), child: widget.children[i]);
    // Stable keys retain drafts when paint order changes.
    final layers = <Widget>[
      for (var i = 0; i < widget.children.length; i++)
        Offstage(
          key: ValueKey(i),
          offstage: i != widget.index && i != previous,
          child: AppPageVisibility(
            active: active && i == widget.index,
            child: ExcludeFocus(
              excluding: !active || i != widget.index,
              child: ExcludeSemantics(
                excluding: !active || i != widget.index,
                child: IgnorePointer(
                  ignoring: !active || i != widget.index,
                  child: TickerMode(
                    enabled: active && i == widget.index,
                    // The transitions listen to their own animations; the
                    // page subtree itself is not rebuilt per frame.
                    child: spatial
                        ? SharedAxisTransition(
                            animation: primaryAnimations[i],
                            secondaryAnimation: secondaryAnimations[i],
                            transitionType: SharedAxisTransitionType.scaled,
                            fillColor: fill,
                            child: page(i),
                          )
                        : FadeThroughTransition(
                            animation: primaryAnimations[i],
                            secondaryAnimation: secondaryAnimations[i],
                            fillColor: fill,
                            child: page(i),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
    final top = spatial ? foreground ?? widget.index : widget.index;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < layers.length; i++)
            if (i != top) layers[i],
          layers[top],
        ],
      ),
    );
  }
}

/// A page's own title row: inside the content beside the navigation, with
/// the same height, inset and type on every page. The title is a heading for
/// screen readers; it belongs to its page and never animates apart from it
/// (UI-73, UI-74). [leading] is usually a back button; [actions] sit at the
/// end like app bar actions.
class AppPageHeader extends StatelessWidget {
  const AppPageHeader({
    required this.title,
    this.leading,
    this.actions = const [],
    super.key,
  });
  final Widget title;
  final Widget? leading;
  final List<Widget> actions;

  /// Icon buttons keep their glyphs on the same 20 dp inset as a bare title.
  static const double _inset = 20, _buttonInset = 8, height = 68;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    // A minimum, not a fixed height: enlarged text grows the row.
    constraints: const BoxConstraints(minHeight: height),
    child: Padding(
      padding: EdgeInsetsDirectional.only(
        start: leading == null ? _inset : _buttonInset,
        end: actions.isEmpty ? _inset : _buttonInset,
      ),
      child: Row(
        children: [
          ?leading,
          Expanded(
            child: _HeaderLayout(
              children: [
                Semantics(
                  header: true,
                  child: DefaultTextStyle.merge(
                    style: Theme.of(context).textTheme.headlineSmall,
                    child: title,
                  ),
                ),
                // Actions wider than the pane wrap, end-aligned, never
                // overflow.
                if (actions.isNotEmpty)
                  Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// Title and actions of [AppPageHeader]: one row while the actions leave
/// the title its whole width or at least [_minTitleShare] of the row (a
/// longer title is cut there, as before), else the actions on their own row
/// under it at the end edge, so a narrow pane or large text never squeezes
/// the title to nothing.
class _HeaderLayout extends MultiChildRenderObjectWidget {
  const _HeaderLayout({required super.children});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeaderLayout(Directionality.of(context));
  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeaderLayout renderObject,
  ) => renderObject.textDirection = Directionality.of(context);
}

class _HeaderParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeaderLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeaderParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeaderParentData> {
  _RenderHeaderLayout(this._textDirection);
  static const double _gap = 8, _minTitleShare = .35;
  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeaderParentData) {
      child.parentData = _HeaderParentData();
    }
  }

  RenderBox? get _actions => childCount > 1 ? lastChild : null;

  /// (size, title offset, actions offset) for [constraints], with [measure]
  /// laying out or dry-laying a child under loose constraints.
  (Size, Offset, Offset) _arrange(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints constraints) measure,
  ) {
    final width = constraints.maxWidth;
    final loose = BoxConstraints(maxWidth: width);
    var title = measure(firstChild!, loose);
    final actionsChild = _actions;
    final actions = actionsChild == null
        ? Size.zero
        : measure(actionsChild, loose);
    final rtl = _textDirection == TextDirection.rtl;
    double start(double w) => rtl ? width - w : 0;
    double end(double w) => rtl ? 0 : width - w;
    final room = width - actions.width - _gap;
    if (actionsChild == null ||
        room >= math.min(title.width, width * _minTitleShare)) {
      // The title's last layout is the one kept: cut to the room left.
      if (actionsChild != null && title.width > room) {
        title = measure(firstChild!, BoxConstraints(maxWidth: room));
      }
      final height = math.max(title.height, actions.height);
      return (
        constraints.constrain(Size(width, height)),
        Offset(start(title.width), (height - title.height) / 2),
        Offset(end(actions.width), (height - actions.height) / 2),
      );
    }
    return (
      constraints.constrain(Size(width, title.height + actions.height)),
      Offset(start(title.width), 0),
      Offset(end(actions.width), title.height),
    );
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _arrange(constraints, (child, c) => child.getDryLayout(c)).$1;

  @override
  void performLayout() {
    final (size, title, actions) = _arrange(constraints, (child, c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    });
    this.size = size;
    (firstChild!.parentData! as _HeaderParentData).offset = title;
    if (_actions case final child?) {
      (child.parentData! as _HeaderParentData).offset = actions;
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    var result = 0.0;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      result = math.max(result, child.getMinIntrinsicWidth(height));
    }
    return result;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    var result = 0.0;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      result += child.getMaxIntrinsicWidth(height);
    }
    return result + (childCount > 1 ? _gap : 0);
  }

  @override
  double computeMinIntrinsicHeight(double width) => _arrange(
    BoxConstraints(maxWidth: width),
    (child, c) => child.getDryLayout(c),
  ).$1.height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

/// Stable catalogue rows animate insertion and removal without losing gestures.
class AppAnimatedCollection extends StatefulWidget {
  const AppAnimatedCollection({
    required this.items,
    this.motion = MotionPreference.system,
    super.key,
  }) : sliver = false;

  /// The lazy form for long lists inside a [CustomScrollView]: a sliver on a
  /// filled card surface whose rows are built only as they scroll into view,
  /// with the same insertion and removal motion (UI-31).
  const AppAnimatedCollection.sliver({
    required this.items,
    this.motion = MotionPreference.system,
    super.key,
  }) : sliver = true;
  final Map<String, Widget> items;
  final MotionPreference motion;
  final bool sliver;
  @override
  State<AppAnimatedCollection> createState() => _AppAnimatedCollectionState();
}

class _AppAnimatedCollectionState extends State<AppAnimatedCollection>
    with TickerProviderStateMixin {
  final rows = <String, Widget>{};
  final animations = <String, AnimationController>{};
  @override
  void initState() {
    super.initState();
    rows.addAll(widget.items);
    for (final id in rows.keys) {
      animations[id] = AnimationController(vsync: this, value: 1);
    }
  }

  @override
  void didUpdateWidget(AppAnimatedCollection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final duration = AppMotion.duration(context, widget.motion);
    for (final entry in widget.items.entries) {
      rows[entry.key] = entry.value;
      final existing = animations[entry.key];
      if (existing == null) {
        animations[entry.key] = AnimationController(
          vsync: this,
          duration: duration,
        )..forward();
      } else {
        existing.duration = duration;
        if (existing.status == AnimationStatus.reverse) existing.forward();
      }
    }
    for (final id in rows.keys.toList()) {
      if (widget.items.containsKey(id)) continue;
      final animation = animations[id]!;
      if (animation.status == AnimationStatus.reverse) continue;
      animation.duration = duration;
      animation.reverse().then((_) {
        if (!mounted || widget.items.containsKey(id)) return;
        setState(() {
          rows.remove(id);
          animations.remove(id)?.dispose();
        });
      });
    }
  }

  @override
  void dispose() {
    for (final animation in animations.values) {
      animation.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.items.keys.toList();
    final previous = rows.keys.toList();
    for (var i = 0; i < previous.length; i++) {
      if (!widget.items.containsKey(previous[i])) {
        order.insert(i < order.length ? i : order.length, previous[i]);
      }
    }
    Widget row(String id, {Key? key}) => SizeTransition(
      key: key,
      sizeFactor: animations[id]!.drive(CurveTween(curve: AppMotion.curve)),
      axisAlignment: -1,
      child: FadeTransition(
        opacity: animations[id]!,
        child: IgnorePointer(
          ignoring: !widget.items.containsKey(id),
          child: ExcludeSemantics(
            excluding: !widget.items.containsKey(id),
            child: RepaintBoundary(child: rows[id]!),
          ),
        ),
      ),
    );
    if (!widget.sliver) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final id in order) row(id, key: ValueKey(id))],
      );
    }
    final card = Theme.of(context).cardTheme;
    final shape =
        card.shape ??
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppLayout.radius)),
        );
    // The rows' clip follows the card's own corners.
    final radius = shape is RoundedRectangleBorder
        ? shape.borderRadius.resolve(Directionality.of(context)).topLeft
        : const Radius.circular(AppLayout.radius);
    final index = {for (var i = 0; i < order.length; i++) order[i]: i};
    return DecoratedSliver(
      decoration: ShapeDecoration(
        color: card.color ?? Theme.of(context).colorScheme.surfaceContainerLow,
        shape: shape,
      ),
      sliver: SliverList.builder(
        itemCount: order.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? index[key.value] : null,
        // A sliver is not clipped by its card: the first and last rows follow
        // its corners so ink and selection stay inside (one widget type for
        // every row keeps their state when the ends change).
        itemBuilder: (context, i) => ClipRRect(
          key: ValueKey(order[i]),
          borderRadius: BorderRadius.vertical(
            top: i == 0 ? radius : Radius.zero,
            bottom: i == order.length - 1 ? radius : Radius.zero,
          ),
          clipBehavior: i == 0 || i == order.length - 1
              ? Clip.antiAlias
              : Clip.none,
          child: row(order[i]),
        ),
      ),
    );
  }
}

/// Named settings groups with a visible boundary, without nested disclosures.
class AppSettingsSection extends StatelessWidget {
  const AppSettingsSection({
    this.title,
    required this.child,
    this.count,
    this.action,
    super.key,
  });

  /// Null when the section is the page's only one: the page title already
  /// names it.
  final String? title;
  final Widget child;

  /// Shown beside [title], as in [AppSectionHeading].
  final int? count;
  final Widget? action;
  @override
  Widget build(BuildContext context) => _CardSection(
    heading: title == null
        ? null
        : AppSectionHeading(
            title: title!,
            subheader: true,
            count: count,
            action: action,
          ),
    child: child,
  );
}

/// Applies shared motion policy and skips size animation when it is disabled.
class AppAnimatedSize extends StatelessWidget {
  const AppAnimatedSize({required this.child, required this.motion, super.key});
  final Widget child;
  final MotionPreference motion;

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.duration(context, motion);
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.curve,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

/// A box at the head of a scroll view whose height may change, such as
/// content a selection mode collapses. Once it is scrolled past the top, the
/// scroll offset absorbs each change, so the rows below stay where they are
/// instead of jumping under the pointer.
class AppAnchoredSliver extends SingleChildRenderObjectWidget {
  const AppAnchoredSliver({required Widget super.child, super.key});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAnchoredSliver();
}

class _RenderAnchoredSliver extends RenderSliverToBoxAdapter {
  double? _extent;

  @override
  void performLayout() {
    final box = child;
    if (box == null) {
      _extent = null;
      super.performLayout();
      return;
    }
    box.layout(constraints.asBoxConstraints(), parentUsesSize: true);
    final extent = constraints.axis == Axis.vertical
        ? box.size.height
        : box.size.width;
    final previous = _extent;
    _extent = extent;
    // A shrink scrolled past the top is absorbed, never above the start. A
    // growth is absorbed only while the box is wholly above the view: what
    // appears in a box still in view, such as a progress banner, is seen.
    // Slivers growing in reverse (before a viewport's centre) are left as is.
    final offset = constraints.scrollOffset;
    if (previous != null &&
        constraints.growthDirection == GrowthDirection.forward &&
        offset > 0 &&
        (extent < previous || offset >= previous)) {
      final correction = math.max(extent - previous, -offset);
      if (correction != 0) {
        geometry = SliverGeometry(scrollOffsetCorrection: correction);
        return;
      }
    }
    super.performLayout();
  }
}

abstract final class AppTheme {
  static ColorScheme _completeDynamicScheme(
    ColorScheme scheme,
    Brightness brightness,
  ) {
    if (scheme.surfaceContainerLowest != scheme.surfaceContainerLow &&
        scheme.surfaceContainerLow != scheme.surfaceContainerHigh) {
      return scheme;
    }
    final tones = ColorScheme.fromSeed(
      seedColor: scheme.primary,
      brightness: brightness,
    );
    return scheme.copyWith(
      surface: tones.surface,
      surfaceDim: tones.surfaceDim,
      surfaceBright: tones.surfaceBright,
      surfaceContainerLowest: tones.surfaceContainerLowest,
      surfaceContainerLow: tones.surfaceContainerLow,
      surfaceContainer: tones.surfaceContainer,
      surfaceContainerHigh: tones.surfaceContainerHigh,
      surfaceContainerHighest: tones.surfaceContainerHighest,
    );
  }

  /// Themes already built, by brightness and dynamic scheme. ThemeData holds
  /// closures without value equality: a new instance on every app rebuild
  /// (language, settings error, dynamic color) made MaterialApp animate the
  /// whole theme each time.
  static final _themes = <(Brightness, ColorScheme?), ThemeData>{};

  static ThemeData create(Brightness brightness, {ColorScheme? dynamicScheme}) {
    final key = (brightness, dynamicScheme);
    final cached = _themes[key];
    if (cached != null) return cached;
    // Dynamic color changes rarely; keep the cache from growing without end.
    if (_themes.length >= 8) _themes.clear();
    return _themes[key] = _create(brightness, dynamicScheme: dynamicScheme);
  }

  static ThemeData _create(
    Brightness brightness, {
    ColorScheme? dynamicScheme,
  }) {
    final dark = brightness == Brightness.dark;
    final colors =
        (dynamicScheme == null
            ? null
            : _completeDynamicScheme(dynamicScheme, brightness)) ??
        ColorScheme.fromSeed(
          seedColor: const Color(0xffa85b65),
          brightness: brightness,
        ).copyWith(
          primary: Color(dark ? 0xfff7b7ba : 0xff874c53),
          onPrimary: Color(dark ? 0xff492326 : 0xffffffff),
          secondaryContainer: Color(dark ? 0xff6a4649 : 0xfff1d2d7),
          onSecondaryContainer: Color(dark ? 0xffffdade : 0xff522c34),
          surface: Color(dark ? 0xff130e0e : 0xfffff8f7),
          surfaceContainerLowest: Color(dark ? 0xff130e0e : 0xfffff8f7),
          surfaceContainerLow: Color(dark ? 0xff1d1515 : 0xfff6eceb),
          surfaceContainer: Color(dark ? 0xff251b1c : 0xfff0e2e3),
          surfaceContainerHigh: Color(dark ? 0xff2a1e1f : 0xffedddde),
          onSurface: Color(dark ? 0xfff5eded : 0xff271819),
          onSurfaceVariant: Color(dark ? 0xffcbbabb : 0xff695457),
          outline: Color(dark ? 0xffa48b8f : 0xff8c7377),
          outlineVariant: Color(dark ? 0xff493638 : 0xffddc8ca),
        );
    // The M3 type scale: sizes, line heights and tracking stay the
    // baseline's; only a few weights change. Body text is onSurface; a
    // secondary colour is set where text is secondary (UI-56).
    // ThemeData.textTheme carries no sizes until Theme.of localizes it; the
    // component themes below read [typography] directly, so it is merged
    // with the M3 (2021) geometry here.
    final base = Typography.englishLike2021
        .merge(ThemeData(brightness: brightness).textTheme)
        .apply(bodyColor: colors.onSurface, displayColor: colors.onSurface);
    final typography = base.copyWith(
      headlineSmall: base.headlineSmall?.copyWith(fontWeight: FontWeight.w500),
      titleLarge: base.titleLarge?.copyWith(fontWeight: FontWeight.w500),
      bodySmall: base.bodySmall?.copyWith(color: colors.onSurfaceVariant),
      labelLarge: base.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppLayout.radius),
    );
    final menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(colors.surfaceContainerHighest),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      shadowColor: WidgetStatePropertyAll(colors.shadow),
      elevation: const WidgetStatePropertyAll(3),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 8)),
      shape: WidgetStatePropertyAll(menuShape),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      textTheme: typography,
      // The 2024 M3 indicators: rounded track, gap and stop indicator.
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        // The documented opt-in; deprecated only until false is the default.
        // ignore: deprecated_member_use
        year2023: false,
      ),
      scaffoldBackgroundColor: colors.surfaceContainerLowest,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLow,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.outline),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        toolbarHeight: 68,
        titleSpacing: 20,
        titleTextStyle: typography.headlineSmall,
        iconTheme: IconThemeData(color: colors.onSurfaceVariant, size: 23),
      ),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colors.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: shape,
      ),
      listTileTheme: ListTileThemeData(
        enableFeedback: false,
        titleTextStyle: typography.titleMedium,
        subtitleTextStyle: typography.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
        iconColor: colors.onSurfaceVariant,
        minVerticalPadding: 14,
        contentPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 2),
        selectedTileColor: colors.secondaryContainer,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: typography.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          side: BorderSide(color: colors.outline),
          textStyle: typography.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant.withValues(alpha: .55),
        thickness: 1,
        space: 1,
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 76,
        backgroundColor: colors.surfaceContainer,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colors.secondaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => typography.labelMedium?.copyWith(
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w400,
            color: states.contains(WidgetState.selected)
                ? colors.onSecondaryContainer
                : colors.onSurfaceVariant,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        groupAlignment: -1,
        backgroundColor: colors.surfaceContainer,
        indicatorColor: colors.secondaryContainer,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        clipBehavior: Clip.antiAlias,
        backgroundColor: colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: shape,
      ),
      // Menus are temporary surfaces above filled cards: the highest
      // container tone and an M3 level-2 shadow keep them apart from the
      // card under them in both themes.
      menuTheme: MenuThemeData(style: menuStyle),
      dropdownMenuTheme: DropdownMenuThemeData(menuStyle: menuStyle),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceContainerHighest,
        surfaceTintColor: Colors.transparent,
        shadowColor: colors.shadow,
        elevation: 3,
        shape: menuShape,
        menuPadding: const EdgeInsets.symmetric(vertical: 8),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: shape,
      ),
    );
  }
}

/// A status with its icon; the same pill as [AppBadge] (UI-53).
class StatusChip extends StatelessWidget {
  const StatusChip({
    required this.label,
    required this.icon,
    this.error = false,
    super.key,
  });
  final String label;
  final IconData icon;
  final bool error;

  @override
  Widget build(BuildContext context) =>
      AppBadge(label: label, icon: icon, error: error);
}

/// A titled card with padded content. Shares its layout with
/// [AppSettingsSection], which holds edge-to-edge rows (UI-53).
class SectionCard extends StatelessWidget {
  const SectionCard({
    required this.title,
    required this.child,
    this.trailing,
    this.subheader = false,
    super.key,
  });
  final String title;
  final Widget child;
  final Widget? trailing;

  /// A list-style subheader instead of a page-level section title.
  final bool subheader;
  @override
  Widget build(BuildContext context) => _CardSection(
    heading: AppSectionHeading(
      title: title,
      action: trailing,
      subheader: subheader,
    ),
    child: Padding(padding: const EdgeInsets.all(18), child: child),
  );
}

class _CardSection extends StatelessWidget {
  const _CardSection({required this.heading, required this.child});
  final Widget? heading;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?heading,
        Card.filled(clipBehavior: Clip.antiAlias, child: child),
      ],
    ),
  );
}

/// A shared card row; long labels and large text put actions below the summary.
class SummaryCard extends StatelessWidget {
  const SummaryCard({
    required this.title,
    required this.subtitle,
    this.leading,
    this.action,
    this.onTap,
    this.selected = false,
    this.embedded = false,
    this.leadingAtTop = false,
    this.color,
    super.key,
  });
  final String title;
  final Widget subtitle;
  final Widget? leading, action;
  final VoidCallback? onTap;
  final bool selected;

  /// A `ColorScheme` role standing the card out from a surface of the
  /// card theme's own colour, such as a bottom sheet; [selected] wins.
  final Color? color;

  /// Aligns [leading] and a trailing [action] with the title instead of
  /// centring them on a summary of several lines.
  final bool leadingAtTop;

  /// A row inside a section card: no card of its own, so there is no card
  /// in a card (UI-58).
  final bool embedded;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (embedded) {
      return Material(
        color: selected ? colors.secondaryContainer : Colors.transparent,
        child: _content(context),
      );
    }
    return Card.filled(
      color: selected ? colors.secondaryContainer : color,
      clipBehavior: Clip.antiAlias,
      child: _content(context),
    );
  }

  Widget _content(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.all(AppLayout.gap),
      child: LayoutBuilder(
        builder: (context, size) {
          final stacked =
              size.maxWidth < 480 ||
              MediaQuery.textScalerOf(context).scale(14) > 21;
          final colors = Theme.of(context).colorScheme;
          // Text on a selected card takes the role paired with its
          // secondaryContainer.
          final summary = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: selected ? colors.onSecondaryContainer : null,
                ),
              ),
              const SizedBox(height: 4),
              DefaultTextStyle.merge(
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: selected
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                ),
                child: subtitle,
              ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: leadingAtTop
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  if (leading != null) ...[
                    leading!,
                    const SizedBox(width: AppLayout.gap),
                  ],
                  Expanded(child: summary),
                  if (!stacked && action != null) ...[
                    const SizedBox(width: AppLayout.gap),
                    action!,
                  ],
                ],
              ),
              if (stacked && action != null)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: action!,
                ),
            ],
          );
        },
      ),
    ),
  );
}

/// A compact resource card. Technical values open in a labelled detail sheet.
class ResourceTile extends StatelessWidget {
  const ResourceTile({
    required this.title,
    required this.subtitle,
    required this.storageId,
    this.details = const [],
    this.tags = const [],
    this.actions,
    this.footer,
    this.badge,
    this.note,
    this.detailsLabel,
    this.onBadgeTap,
    this.badgeBusy = false,
    this.switchValue,
    this.selected = false,
    this.selecting = false,
    this.onTap,
    this.tapHint,
    super.key,
  });
  final String title, subtitle, storageId;
  final List<Widget> details;

  /// Short states under the subtitle, e.g. [AppBadge]s of a resource class.
  final List<Widget> tags;
  final Widget? actions, footer;
  final String? badge, note, detailsLabel;
  final VoidCallback? onBadgeTap;
  final bool badgeBusy;

  /// When set, [badge] labels a switch with this value and [onBadgeTap]
  /// flips it: a state is shown as a switch, not as a button that reads
  /// like its state (UI-59).
  final bool? switchValue;

  /// Selection is drawn by the card itself, with its ripple on top: a
  /// highlight under the opaque card was invisible (UI-58).
  final bool selected;

  /// In selection mode the whole card toggles; its own controls do not
  /// take the tap.
  final bool selecting;

  /// A tap on the card body: in selection mode it toggles the card,
  /// otherwise it opens the resource like its edit button. The card's own
  /// controls keep their taps, disabled ones included.
  final VoidCallback? onTap;

  /// Announces what [onTap] does outside selection mode, e.g. "Edit".
  final String? tapHint;
  @override
  Widget build(BuildContext context) => Card.filled(
    color: selected ? Theme.of(context).colorScheme.secondaryContainer : null,
    child: Semantics(
      onTapHint: onTap == null || selecting ? null : tapHint,
      child: InkWell(
        onTap: onTap,
        child: AbsorbPointer(absorbing: selecting, child: _body(context)),
      ),
    ),
  );

  /// A disabled control has no tap of its own, so without this its tap
  /// would fall through to the card and open it. The wrapper stays in the
  /// tree either way, so a control keeps its state and focus when [onTap]
  /// comes and goes.
  Widget _own(Widget child) => GestureDetector(
    onTap: onTap == null ? null : () {},
    excludeFromSemantics: true,
    child: child,
  );

  Widget _body(BuildContext context) => Padding(
    padding: const EdgeInsets.all(AppLayout.gap),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(subtitle),
                  ],
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: AppLayout.smallGap),
                    Wrap(spacing: 8, runSpacing: 4, children: tags),
                  ],
                ],
              ),
            ),
            if (actions case final actions?) _own(actions),
          ],
        ),
        if (details.isNotEmpty || badge != null || note != null) ...[
          const SizedBox(height: 12),
          const Divider(),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (note != null)
                Text(note!, style: Theme.of(context).textTheme.bodySmall),
              if (badge != null)
                switchValue != null
                    ? _own(
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              badge!,
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(width: AppLayout.smallGap),
                            if (badgeBusy)
                              const AppBusyIcon(size: 20)
                            else
                              Switch(
                                key: ValueKey('resource-switch-$storageId'),
                                value: switchValue!,
                                onChanged: onBadgeTap == null
                                    ? null
                                    : (_) => onBadgeTap!(),
                              ),
                          ],
                        ),
                      )
                    : onBadgeTap == null && !badgeBusy
                    ? AppBadge(label: badge!)
                    : _own(
                        FilledButton.tonal(
                          onPressed: badgeBusy ? null : onBadgeTap,
                          child: badgeBusy ? const AppBusyIcon() : Text(badge!),
                        ),
                      ),
              if (details.isNotEmpty)
                _own(
                  TextButton.icon(
                    key: ValueKey('resource-details-$storageId'),
                    onPressed: () {
                      showAppDetails(context, title: title, children: details);
                    },
                    icon: const Icon(Icons.chevron_right, size: 18),
                    label: Text(
                      detailsLabel ??
                          MaterialLocalizations.of(context).moreButtonTooltip,
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (footer case final footer?) _own(footer),
      ],
    ),
  );
}

/// Expansion state and descendant scroll positions must use different buckets.
/// TextField and SelectableText contain scrollables even without an explicit
/// controller. Otherwise they can read the tile's bool as a double after login,
/// lazy construction or reopening a section.
class AppExpansionTile extends StatefulWidget {
  const AppExpansionTile({
    required this.title,
    this.children = const [],
    this.subtitle,
    this.leading,
    this.trailing,
    this.maintainState = false,
    this.childrenPadding,
    this.tilePadding,
    this.expandedCrossAxisAlignment,
    this.shape,
    this.collapsedShape,
    this.onExpansionChanged,
    this.expansionAnimationStyle,
    super.key,
  });
  final Widget title;
  final List<Widget> children;
  final Widget? subtitle, leading, trailing;
  final bool maintainState;
  final EdgeInsetsGeometry? childrenPadding, tilePadding;
  final CrossAxisAlignment? expandedCrossAxisAlignment;
  final ShapeBorder? shape, collapsedShape;
  final ValueChanged<bool>? onExpansionChanged;
  final AnimationStyle? expansionAnimationStyle;

  @override
  State<AppExpansionTile> createState() => _AppExpansionTileState();
}

class _AppExpansionTileState extends State<AppExpansionTile> {
  final _contents = PageStorageBucket();

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    clipBehavior: Clip.antiAlias,
    borderRadius: BorderRadius.circular(AppLayout.radius),
    child: ExpansionTile(
      title: widget.title,
      subtitle: widget.subtitle,
      leading: widget.leading,
      trailing: widget.trailing,
      maintainState: widget.maintainState,
      tilePadding: widget.tilePadding,
      childrenPadding:
          widget.childrenPadding ?? const EdgeInsets.fromLTRB(0, 12, 0, 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      shape: widget.shape,
      collapsedShape: widget.collapsedShape,
      onExpansionChanged: widget.onExpansionChanged,
      expansionAnimationStyle:
          widget.expansionAnimationStyle ??
          AnimationStyle(
            duration: AppMotion.duration(context, MotionPreference.system),
            curve: AppMotion.curve,
          ),
      children: [
        PageStorage(
          bucket: _contents,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment:
                widget.expandedCrossAxisAlignment ?? CrossAxisAlignment.center,
            children: widget.children,
          ),
        ),
      ],
    ),
  );
}

/// Keeps settings and their draft state mounted while showing a short summary.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    required this.title,
    required this.child,
    this.subtitle,
    this.attention = false,
    super.key,
  });
  final String title;
  final Widget child;
  final String? subtitle;
  final bool attention;

  @override
  Widget build(BuildContext context) => AppExpansionTile(
    maintainState: true,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    leading: attention
        ? Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error)
        : null,
    children: [child],
  );
}

/// Short option sets use M3 segments. When the segments do not fit the width
/// at the current text scale, the same choice is a list of radio rows: a
/// vertical segmented button fills only part of each row.
class AppChoice<T> extends StatelessWidget {
  const AppChoice({
    required this.value,
    required this.options,
    required this.onChanged,
    this.keyPrefix,
    super.key,
  });
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T>? onChanged;
  final String? keyPrefix;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final style = Theme.of(context).textTheme.labelLarge!;
      // Segments share one width, that of the widest label plus padding.
      final widest = options.fold<double>(0, (widest, option) {
        final text = TextPainter(
          text: TextSpan(text: option.$2, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final width = text.width;
        text.dispose();
        return width > widest ? width : widest;
      });
      final requiredWidth = options.length * (widest + 32);
      Text label(T option, String text) => Text(
        text,
        key: keyPrefix == null
            ? null
            : ValueKey('$keyPrefix-${option is Enum ? option.name : option}'),
      );
      if (requiredWidth > size.maxWidth) {
        return RadioGroup<T>(
          groupValue: value,
          onChanged: (selected) {
            if (selected != null) onChanged?.call(selected);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final option in options)
                RadioListTile<T>(
                  value: option.$1,
                  enabled: onChanged != null,
                  contentPadding: const EdgeInsetsDirectional.only(
                    start: 4,
                    end: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  title: label(option.$1, option.$2),
                ),
            ],
          ),
        );
      }
      return SegmentedButton<T>(
        showSelectedIcon: false,
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        segments: [
          for (final option in options)
            ButtonSegment<T>(
              value: option.$1,
              label: label(option.$1, option.$2),
            ),
        ],
        selected: {value},
        onSelectionChanged: onChanged == null
            ? null
            : (values) => onChanged!(values.single),
      );
    },
  );
}

/// One of a few mutually exclusive options that need more than a label: an
/// icon, a short [badge] (a time, a size) and a [description]. A [caution]
/// option says what it risks with an error-toned line. Selected, the card
/// takes the secondary container and a primary outline; ink stays inside.
class AppOptionCard extends StatelessWidget {
  const AppOptionCard({
    required this.title,
    required this.selected,
    required this.onTap,
    this.icon,
    this.badge,
    this.description,
    this.caution,
    super.key,
  });
  final String title;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final String? badge, description, caution;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppLayout.radius),
      side: BorderSide(
        color: selected ? colors.primary : colors.outlineVariant,
        width: selected ? 2 : 1,
      ),
    );
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: selected ? colors.onSecondaryContainer : colors.onSurfaceVariant,
    );
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      child: Material(
        color: selected
            ? colors.secondaryContainer
            : colors.surfaceContainerLow,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (icon != null) ...[
                  AppIconTile(icon: icon, round: true, size: 40),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(title, style: theme.textTheme.titleMedium),
                          if (badge != null) AppBadge(label: badge!),
                        ],
                      ),
                      if (description != null) ...[
                        const SizedBox(height: 4),
                        Text(description!, style: muted),
                      ],
                      if (caution != null) ...[
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 18,
                              color: colors.error,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                caution!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared elements of the approved compact dashboard design.
class AppSectionHeading extends StatelessWidget {
  const AppSectionHeading({
    required this.title,
    this.count,
    this.action,
    this.subheader = false,
    super.key,
  });
  final String title;
  final int? count;
  final Widget? action;

  /// The M3 list subheader (titleSmall in primary, sentence case) instead of
  /// a section title. One style for every subheader; no upper case (UI-53).
  final bool subheader;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: subheader
                ? Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                  )
                : Theme.of(context).textTheme.titleLarge,
          ),
        ),
        if (count != null) AppBadge(label: '$count'),
        ?action,
      ],
    ),
  );
}

/// A small non-interactive label: a count, a state, a status with icon.
class AppBadge extends StatelessWidget {
  const AppBadge({
    required this.label,
    this.icon,
    this.error = false,
    super.key,
  });
  final String label;
  final IconData? icon;
  final bool error;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = error
        ? colors.onErrorContainer
        : colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: error ? colors.errorContainer : colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 16,
              color: error ? colors.onErrorContainer : colors.primary,
            ),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}

/// A person's round picture; the initial of [name] on the primary container
/// while the picture loads, when there is none or when it fails. Decorative:
/// the name is shown next to it.
class AppAvatar extends StatelessWidget {
  const AppAvatar({
    required this.name,
    this.imageUrl,
    this.size = 40,
    super.key,
  });
  final String name;
  final String? imageUrl;
  final double size;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final initial = name.trim().characters.firstOrNull?.toUpperCase() ?? '';
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: size / 2,
        backgroundColor: colors.primaryContainer,
        foregroundColor: colors.onPrimaryContainer,
        foregroundImage: imageUrl == null ? null : NetworkImage(imageUrl!),
        onForegroundImageError: imageUrl == null ? null : (_, _) {},
        child: initial.isEmpty
            ? const Icon(Icons.person_outline)
            : Text(initial, style: Theme.of(context).textTheme.titleMedium),
      ),
    );
  }
}

class AppIconTile extends StatelessWidget {
  const AppIconTile({
    this.icon,
    this.text,
    this.size = 44,
    this.round = false,
    this.busy = false,
    this.value,
    super.key,
  });
  final IconData? icon;
  final String? text;
  final double size;
  final bool round;

  /// A process of this item runs: a progress ring around a round tile, in
  /// the same space, so the row does not move.
  final bool busy;

  /// Completed share 0..1 of the [busy] ring; null while unknown.
  final double? value;
  @override
  Widget build(BuildContext context) {
    if (!busy) return _tile(context, size, round);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(child: AppProgressRing(value: value, strokeWidth: 3)),
          _tile(context, size - 12, true),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, double size, bool round) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: round
          ? Theme.of(context).colorScheme.secondaryContainer
          : Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(round ? size / 2 : 15),
    ),
    child: text == null
        ? Icon(
            icon,
            color: Theme.of(context).colorScheme.primary,
            size: size < 40 ? 18 : 23,
          )
        : Text(
            text!,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
  );
}

class AppPageIntro extends StatelessWidget {
  const AppPageIntro(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 20),
    // Introductory, supporting text: the secondary role (UI-56).
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

/// A numbered part of a legal or reference text: a heading and its body.
/// Lines of [body] that start with "• " read as a list.
class AppDocumentSection extends StatelessWidget {
  const AppDocumentSection({
    required this.title,
    required this.body,
    super.key,
  });
  final String title;
  final String body;
  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text(title, style: text.titleMedium)),
        const SizedBox(height: AppLayout.smallGap),
        Text(body, style: text.bodyMedium),
      ],
    );
  }
}

/// A text the user has to read and accept before going on (terms, a
/// disclaimer). The title, [intro] and [children] scroll above a fixed
/// footer; the footer's top edge shows how much has been read. The
/// acknowledgement checkbox unlocks once the reader reached the end, and
/// the accept button once it is checked. A text that fits without
/// scrolling counts as read. [onDecline], when given, is the way out.
class AppAgreementPage extends StatefulWidget {
  const AppAgreementPage({
    required this.title,
    this.intro,
    required this.children,
    required this.readHint,
    required this.acknowledgement,
    required this.acceptLabel,
    required this.onAccept,
    this.declineLabel,
    this.onDecline,
    super.key,
  });
  final String title;
  final String? intro;
  final List<Widget> children;

  /// Under the locked checkbox: what unlocks it.
  final String readHint;
  final String acknowledgement;
  final String acceptLabel;

  /// The button stays busy until it completes.
  final Future<void> Function() onAccept;
  final String? declineLabel;
  final VoidCallback? onDecline;

  /// How close to the end counts as the end: the last line need not sit
  /// exactly on the footer.
  static const endSlack = 24.0;

  @override
  State<AppAgreementPage> createState() => _AppAgreementPageState();
}

class _AppAgreementPageState extends State<AppAgreementPage> {
  final _scroll = ScrollController();
  bool _read = false, _checked = false, _accepting = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_measure);
    // The first layout tells whether the text fits without scrolling.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Once read, the text stays read: scrolling back up locks nothing.
  void _measure() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    final progress = position.maxScrollExtent <= 0
        ? 1.0
        : (position.pixels / position.maxScrollExtent).clamp(0.0, 1.0);
    final read = _read || position.extentAfter <= AppAgreementPage.endSlack;
    if (read == _read && progress == _progress) return;
    setState(() {
      _read = read;
      _progress = progress;
    });
  }

  Future<void> _accept() async {
    setState(() => _accepting = true);
    try {
      await widget.onAccept();
    } finally {
      if (mounted) setState(() => _accepting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final padding = AppLayout.screenPadding(context);
    Widget column(Widget child) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: child,
      ),
    );
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              // A layout change (window size, text scale) can bring the
              // end into view without a scroll.
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _measure();
                  return false;
                },
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    key: const ValueKey('agreement-text'),
                    controller: _scroll,
                    padding: padding,
                    child: column(
                      // Arrow and page keys scroll the text from the start.
                      Focus(
                        autofocus: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                widget.title,
                                style: theme.textTheme.headlineSmall,
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (widget.intro case final intro?)
                              AppPageIntro(intro),
                            for (final (i, child) in widget.children.indexed)
                              Padding(
                                padding: EdgeInsets.only(top: i == 0 ? 0 : 20),
                                child: child,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _read
                ? const Divider(height: 4, thickness: 1)
                : AppProgressBar(
                    key: const ValueKey('agreement-progress'),
                    value: _progress,
                    semanticsLabel: widget.readHint,
                  ),
            Padding(
              padding: padding.copyWith(top: AppLayout.smallGap),
              child: column(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CheckboxListTile(
                      key: const ValueKey('agreement-checkbox'),
                      value: _checked,
                      onChanged: _read
                          ? (value) => setState(() => _checked = value ?? false)
                          : null,
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppLayout.radius),
                      ),
                      title: Text(widget.acknowledgement),
                      subtitle: _read ? null : Text(widget.readHint),
                    ),
                    const SizedBox(height: AppLayout.smallGap),
                    AppActionRow(
                      children: [
                        if (widget.onDecline case final decline?)
                          OutlinedButton(
                            key: const ValueKey('agreement-decline'),
                            onPressed: _accepting ? null : decline,
                            child: Text(widget.declineLabel ?? ''),
                          ),
                        FilledButton(
                          key: const ValueKey('agreement-accept'),
                          onPressed: _checked && !_accepting ? _accept : null,
                          child: Text(widget.acceptLabel),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    required this.title,
    required this.icon,
    this.message,
    this.action,
    super.key,
  });
  final String title;
  final String? message;
  final IconData icon;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Card.filled(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
      child: Column(
        children: [
          AppIconTile(icon: icon, size: 58),
          const SizedBox(height: 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (message != null) ...[
            const SizedBox(height: 8),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
      ),
    ),
  );
}

/// How an [AppStatusCard] colours a state.
enum AppStatusCardTone {
  /// Works as expected: the icon on the primary container.
  ok,

  /// Not known or not applicable: muted icon, no colour.
  neutral,

  /// Failed and needs the person: the whole card on the error container.
  error,
}

/// The current state of one thing at the top of its details: an icon in a
/// circle, the state, when it was read and one action (e.g. check again).
/// [busy] draws a progress ring around the icon while the state is read, so
/// the card keeps its size.
class AppStatusCard extends StatelessWidget {
  const AppStatusCard({
    required this.title,
    required this.icon,
    this.message,
    this.tone = AppStatusCardTone.neutral,
    this.busy = false,
    this.action,
    super.key,
  });
  final String title;
  final IconData icon;
  final String? message;
  final AppStatusCardTone tone;
  final bool busy;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final error = tone == AppStatusCardTone.error;
    final (circle, glyph) = switch (tone) {
      AppStatusCardTone.ok => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      AppStatusCardTone.neutral => (
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      AppStatusCardTone.error => (colors.error, colors.onError),
    };
    final foreground = error ? colors.onErrorContainer : colors.onSurface;
    const size = 48.0;
    final badge = Container(
      width: busy ? size - 12 : size,
      height: busy ? size - 12 : size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: circle, shape: BoxShape.circle),
      child: Icon(icon, color: glyph, size: busy ? 20 : 24),
    );
    return Semantics(
      container: true,
      liveRegion: error,
      child: Material(
        color: error ? colors.errorContainer : colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppLayout.radius),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            16,
            16,
            action == null ? 16 : 8,
            16,
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: SizedBox.square(
                  dimension: size,
                  child: busy
                      ? Stack(
                          alignment: Alignment.center,
                          children: [
                            const Positioned.fill(
                              child: AppProgressRing(strokeWidth: 3),
                            ),
                            badge,
                          ],
                        )
                      : badge,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: text.titleMedium?.copyWith(color: foreground),
                    ),
                    if (message case final message?)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          message,
                          style: text.bodyMedium?.copyWith(
                            color: error
                                ? colors.onErrorContainer
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (action case final action?) ...[
                const SizedBox(width: 4),
                IconButtonTheme(
                  data: IconButtonThemeData(
                    style: IconButton.styleFrom(foregroundColor: foreground),
                  ),
                  child: action,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A running operation: what runs, its current step and its actions.
///
/// The icon sits in a progress ring ([value] null: indeterminate), so a
/// page shows one compact card instead of a bare full-width bar.
class AppProgressCard extends StatelessWidget {
  const AppProgressCard({
    required this.title,
    this.status,
    this.icon = Icons.sync,
    this.value,
    this.step,
    this.notes = const [],
    this.actions = const [],
    this.margin = const EdgeInsets.only(bottom: 12),
    super.key,
  });
  final String title;

  /// The current step in words ("Refreshing package lists…").
  final String? status;
  final IconData icon;

  /// Completed share 0..1; null while the length is unknown.
  final double? value;

  /// A short counter such as "1/2", shown at the end of the title row.
  final String? step;

  /// Extra lines under the status (reboot required, cancel requested).
  final List<String> notes;
  final List<Widget> actions;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Padding(
      padding: margin,
      child: Semantics(
        container: true,
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    SizedBox.square(
                      dimension: 44,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Positioned.fill(
                            child: AppProgressRing(
                              value: value,
                              strokeWidth: 3,
                            ),
                          ),
                          Icon(icon, size: 20, color: colors.primary),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: theme.textTheme.titleSmall),
                          if (status case final status?)
                            Text(
                              status,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          for (final note in notes)
                            Text(
                              note,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (step case final step?)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 12),
                        child: Text(
                          step,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                      ),
                  ],
                ),
                if (actions.isNotEmpty)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(spacing: 8, children: actions),
                  )
                else
                  const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AppNotice extends StatelessWidget {
  const AppNotice({
    required this.message,
    this.title,
    this.error = false,
    this.icon = Icons.info_outline,
    this.action,
    this.margin = const EdgeInsets.only(bottom: 12),
    bool? liveRegion,
    super.key,
  }) : liveRegion = liveRegion ?? error;
  final String message;

  /// Optional heading above [message], for notices that recommend an action.
  final String? title;
  final bool error;
  final IconData icon;
  final Widget? action;

  /// Space around the notice; inline notices in rows and dialogs pass zero.
  final EdgeInsetsGeometry margin;

  /// Announces the message when it appears. On by default for errors, so a
  /// failure is not only a colour change.
  final bool liveRegion;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: margin,
      child: Semantics(
        container: true,
        liveRegion: liveRegion,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: error ? colors.errorContainer : colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  error ? Icons.error_outline : icon,
                  size: 21,
                  color: error ? colors.onErrorContainer : colors.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (title case final title?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            title,
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(
                                  color: error
                                      ? colors.onErrorContainer
                                      : colors.onSurface,
                                ),
                          ),
                        ),
                      Text(
                        message,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: error
                              ? colors.onErrorContainer
                              : colors.onSurface,
                        ),
                      ),
                      if (action case final action?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: action,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Form body scrolls independently while the existing action buttons stay visible.
/// A low-emphasis destructive action ([AppDangerButton.text], e.g. "Delete")
/// sits at the leading edge, apart from Cancel and Save at the end.
class AppFormDialog extends StatelessWidget {
  const AppFormDialog({
    this.title,
    this.content,
    this.actions,
    this.icon,
    this.subtitle,
    this.fullscreenOnCompact = false,
    super.key,
  });
  final Widget? title, content;
  final List<Widget>? actions;

  /// Shown before [title], e.g. the protocol of the edited resource.
  final IconData? icon;

  /// A short line under the title, e.g. whether a resource is new.
  final String? subtitle;

  /// A long form fills a compact screen (M3 full-screen dialog), so it is not
  /// a card in a card on a phone. Short dialogs stay basic.
  final bool fullscreenOnCompact;

  Widget _title(BuildContext context) {
    final theme = Theme.of(context);
    Widget heading = DefaultTextStyle(
      style: theme.textTheme.headlineSmall!,
      child: title!,
    );
    if (icon != null) {
      heading = Row(
        children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(child: heading),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The title names the dialog route for screen readers, as in
        // AlertDialog (UI-73).
        Semantics(
          container: true,
          header: true,
          namesRoute: true,
          child: heading,
        ),
        // With content the supporting text scrolls with it, as in M3, so
        // large text keeps the actions on screen.
        if (subtitle != null && content == null) _subtitle(context),
      ],
    );
  }

  Widget _subtitle(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsetsDirectional.only(top: 4, start: icon == null ? 0 : 36),
      child: Text(
        subtitle!,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final leading = [
      for (final a in actions!)
        if (a is AppDangerButton && a._text) a,
    ];
    final trailing = Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final a in actions!)
          if (!leading.contains(a)) a,
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: Theme.of(
              context,
            ).colorScheme.outlineVariant.withValues(alpha: .5),
          ),
        ),
      ),
      child: leading.isEmpty
          ? trailing
          : Row(
              children: [
                ...leading,
                const SizedBox(width: 8),
                Expanded(child: trailing),
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final fullscreen =
        fullscreenOnCompact && media.size.width < AppLayout.compact;
    final inset = fullscreen ? 16.0 : 22.0;
    final body = Column(
      mainAxisSize: fullscreen ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 22, inset, 18),
            child: _title(context),
          ),
        if (content != null)
          Flexible(
            fit: fullscreen ? FlexFit.tight : FlexFit.loose,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(inset, 4, inset, 20),
              child: subtitle == null
                  ? content
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: _subtitle(context),
                        ),
                        content!,
                      ],
                    ),
            ),
          ),
        if (actions?.isNotEmpty == true) _actions(context),
      ],
    );
    if (fullscreen) {
      return Dialog.fullscreen(child: SafeArea(child: body));
    }
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 680,
          maxHeight:
              (media.size.height -
                      media.viewInsets.bottom -
                      media.padding.vertical -
                      32)
                  .clamp(120.0, double.infinity),
        ),
        child: body,
      ),
    );
  }
}

/// The body of a form: one gap between every field, section, action and
/// hint, so supporting text never touches the next field's floating label.
/// An [AppFormHint] sits closer to the field it belongs to, as M3 supporting
/// text does.
class AppFormFields extends StatelessWidget {
  const AppFormFields({required this.children, super.key});
  final List<Widget> children;

  static const double hintGap = 4;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0)
          SizedBox(
            height: children[i] is AppFormHint
                ? hintGap
                // Switch rows carry their own padding, like list rows.
                : children[i] is AppFormSwitch &&
                      children[i - 1] is AppFormSwitch
                ? 0
                : AppLayout.gap,
          ),
        children[i],
      ],
    ],
  );
}

/// A named group of form fields on a soft tonal surface, so a form reads as
/// a few groups rather than one flat wall of fields. The title sits above the
/// surface; with [expandable] it is the surface's own disclosure row (e.g.
/// "Advanced settings"), and the closed group keeps its draft.
class AppFormSection extends StatelessWidget {
  const AppFormSection({
    required this.children,
    this.title,
    this.expandable = false,
    this.rows = false,
    super.key,
  }) : assert(!expandable || title != null);
  final String? title;
  final List<Widget> children;
  final bool expandable;

  /// The children are list rows (switches, disclosures) running edge to edge
  /// of the surface, their text on the 16 dp inset of the section title.
  final bool rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = rows
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          )
        : AppFormFields(children: children);
    final surface = Material(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(AppLayout.radius),
      clipBehavior: Clip.antiAlias,
      child: expandable
          ? AppFormDisclosure(
              maintainState: true,
              title: title!,
              rows: rows,
              children: [body],
            )
          : Padding(
              padding: rows
                  ? const EdgeInsets.symmetric(vertical: 4)
                  : const EdgeInsets.all(12),
              child: body,
            ),
    );
    if (expandable || title == null) return surface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, AppLayout.smallGap),
          child: Text(
            title!,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        surface,
      ],
    );
  }
}

/// A collapsible block of a form section: its title on the 16 dp text inset,
/// its fields on the 12 dp inset of [AppFormSection], no divider lines. The
/// one look of every disclosure inside a form surface.
class AppFormDisclosure extends StatelessWidget {
  const AppFormDisclosure({
    required this.title,
    required this.children,
    this.rows = false,
    this.maintainState = false,
    this.expansionAnimationStyle,
    super.key,
  });
  final String title;
  final List<Widget> children;

  /// The children are list rows running edge to edge (see [AppFormSection]).
  final bool rows;
  final bool maintainState;
  final AnimationStyle? expansionAnimationStyle;

  @override
  Widget build(BuildContext context) => AppExpansionTile(
    maintainState: maintainState,
    title: Text(title),
    tilePadding: const EdgeInsets.symmetric(horizontal: 16),
    shape: const RoundedRectangleBorder(),
    collapsedShape: const RoundedRectangleBorder(),
    childrenPadding: rows
        ? const EdgeInsets.only(bottom: 4)
        : const EdgeInsets.fromLTRB(12, 0, 12, 12),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    expansionAnimationStyle: expansionAnimationStyle,
    children: children,
  );
}

/// Short supporting text under a field or form action; it never repeats
/// what the form already shows.
class AppFormHint extends StatelessWidget {
  const AppFormHint(this.text, {this.error = false, super.key});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: error
            ? Theme.of(context).colorScheme.error
            : Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

/// A secondary action inside a form (scan, regenerate, issue): one tonal
/// button at the start of the row, as wide as its label.
class AppFormAction extends StatelessWidget {
  const AppFormAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.tooltip,
    this.buttonKey,
    this.spotlight,
    super.key,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// Work started by the action runs: a progress ring replaces the icon.
  final bool busy;
  final String? tooltip;
  final Key? buttonKey;

  /// The [AppSpotlightTarget.id] a guide highlights this action by.
  final Object? spotlight;

  @override
  Widget build(BuildContext context) =>
      Align(alignment: AlignmentDirectional.centerStart, child: _button());

  Widget _button() {
    Widget button = FilledButton.tonalIcon(
      key: buttonKey,
      onPressed: busy ? null : onPressed,
      icon: busy ? const AppBusyIcon() : Icon(icon),
      label: Text(label),
    );
    if (tooltip case final message?) {
      button = Tooltip(message: message, child: button);
    }
    if (spotlight case final id?) {
      button = AppSpotlightTarget(id: id, child: button);
    }
    return button;
  }
}

enum AppOperationTone { running, success, failure, neutral }

/// The state of one longer operation where it was started: steps while it
/// runs, then its result in place of the button that started it. Colour
/// comes from ColorScheme roles only; the change is announced.
class AppOperationStatus extends StatelessWidget {
  const AppOperationStatus({
    required this.tone,
    required this.title,
    this.message,
    this.steps = const [],
    this.step = 0,
    this.actions = const [],
    this.motion = MotionPreference.system,
    super.key,
  });
  final AppOperationTone tone;
  final String title;
  final String? message;

  /// Labels of the steps; those before [step] are done, [step] runs.
  final List<String> steps;
  final int step;
  final List<Widget> actions;
  final MotionPreference motion;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final (background, foreground, icon) = switch (tone) {
      AppOperationTone.running => (
        scheme.surfaceContainerHighest,
        scheme.onSurface,
        null,
      ),
      AppOperationTone.success => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        Icons.check_circle,
      ),
      AppOperationTone.failure => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        Icons.error_outline,
      ),
      AppOperationTone.neutral => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
        Icons.help_outline,
      ),
    };
    final content = Material(
      key: ValueKey('$tone|$title|$step'),
      color: background,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(AppLayout.radius),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, color: foreground),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: text.titleSmall?.copyWith(color: foreground),
                  ),
                ),
              ],
            ),
            if (tone == AppOperationTone.running) ...[
              const SizedBox(height: 8),
              const AppProgressBar(),
            ],
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      i < step
                          ? Icons.check
                          : i == step
                          ? Icons.arrow_forward
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: i <= step ? scheme.primary : scheme.outline,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        steps[i],
                        style: text.bodyMedium?.copyWith(
                          color: i <= step
                              ? foreground
                              : scheme.onSurfaceVariant,
                          fontWeight: i == step ? FontWeight.w600 : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (message case final value?) ...[
              const SizedBox(height: 4),
              Text(value, style: text.bodyMedium?.copyWith(color: foreground)),
            ],
            if (actions.isNotEmpty)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(spacing: AppLayout.smallGap, children: actions),
              ),
          ],
        ),
      ),
    );
    final duration = AppMotion.duration(context, motion);
    return Semantics(
      liveRegion: true,
      container: true,
      child: AppAnimatedSize(
        motion: motion,
        child: duration == Duration.zero
            ? content
            : AnimatedSwitcher(duration: duration, child: content),
      ),
    );
  }
}

/// Several form actions side by side; they wrap under each other when the
/// width or the text size leaves no room.
class AppFormActionRow extends StatelessWidget {
  const AppFormActionRow({required this.actions, super.key});
  final List<AppFormAction> actions;
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: AppLayout.smallGap,
    runSpacing: AppLayout.smallGap,
    children: [for (final a in actions) a._button()],
  );
}

/// An on/off setting inside a form section. Its text lines up with the text
/// of the fields above, and its ink keeps the field shape.
class AppFormSwitch extends StatelessWidget {
  const AppFormSwitch({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.subtitleContent,
    this.secondary,
    this.switchKey,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    super.key,
  });
  final String title;
  final String? subtitle;

  /// Several lines under the title, in place of [subtitle].
  final Widget? subtitleContent;
  final Widget? secondary;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Key? switchKey;

  /// Zero inside a form, whose fields already have the dialog's inset.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final details =
        subtitleContent ?? (subtitle == null ? null : Text(subtitle!));
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    // Large text puts the switch under the text, so a description is not
    // squeezed into a narrow column beside it.
    if (MediaQuery.textScalerOf(context).scale(14) > 20) {
      return MergeSemantics(
        child: ListTile(
          key: switchKey,
          contentPadding: padding,
          shape: shape,
          leading: secondary,
          enabled: onChanged != null,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          title: Text(title),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ?details,
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      );
    }
    return SwitchListTile(
      key: switchKey,
      contentPadding: padding,
      shape: shape,
      title: Text(title),
      subtitle: details,
      secondary: secondary,
      value: value,
      onChanged: onChanged,
    );
  }
}

/// A "more" (⋮) button with a menu of actions, reachable by mouse, touch
/// and keyboard: the button owns the focus node the menu needs to move focus
/// into its items with the arrow keys. The menu opens below the button and
/// grows towards the start side, so it stays over the card that owns the
/// button instead of covering its neighbour.
class AppMoreMenu extends StatelessWidget {
  const AppMoreMenu({
    required this.tooltip,
    required this.children,
    this.buttonKey,
    super.key,
  });
  final String tooltip;
  final List<Widget> children;
  final Key? buttonKey;
  @override
  Widget build(BuildContext context) => _AppMenuAnchor(
    children: children,
    button: (focus, toggle) => IconButton(
      key: buttonKey,
      focusNode: focus,
      tooltip: tooltip,
      onPressed: toggle,
      icon: const Icon(Icons.more_vert),
    ),
  );
}

/// A text button that opens a menu, such as a sort order: [label] names the
/// current choice, [icon] what the menu is about.
class AppMenuButton extends StatelessWidget {
  const AppMenuButton({
    required this.label,
    required this.children,
    this.icon,
    this.tooltip,
    this.buttonKey,
    super.key,
  });
  final String label;

  /// In front of the label; null: a drop-down mark after it instead.
  final IconData? icon;
  final String? tooltip;
  final List<Widget> children;
  final Key? buttonKey;
  @override
  Widget build(BuildContext context) => _AppMenuAnchor(
    children: children,
    button: (focus, toggle) {
      final button = TextButton.icon(
        key: buttonKey,
        focusNode: focus,
        onPressed: toggle,
        icon: Icon(icon ?? Icons.arrow_drop_down),
        iconAlignment: icon == null ? IconAlignment.end : IconAlignment.start,
        label: Text(label),
      );
      return tooltip == null
          ? button
          : Tooltip(message: tooltip, child: button);
    },
  );
}

/// An M3 search bar filtering a list as one types: flat on its container
/// colour, a search icon in front and a clear button once there is text.
class AppSearchField extends StatelessWidget {
  const AppSearchField({
    required this.controller,
    required this.hintText,
    required this.clearTooltip,
    this.onChanged,
    super.key,
  });
  final TextEditingController controller;
  final String hintText, clearTooltip;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, value, _) => SearchBar(
      controller: controller,
      hintText: hintText,
      elevation: const WidgetStatePropertyAll(0),
      leading: const Icon(Icons.search),
      onChanged: onChanged,
      trailing: [
        if (value.text.isNotEmpty)
          IconButton(
            tooltip: clearTooltip,
            onPressed: () {
              controller.clear();
              onChanged?.call('');
            },
            icon: const Icon(Icons.close),
          ),
      ],
    ),
  );
}

/// The menu opens under its button with their end edges aligned.
class _AppMenuAnchor extends StatefulWidget {
  const _AppMenuAnchor({required this.children, required this.button});
  final List<Widget> children;
  final Widget Function(FocusNode focus, VoidCallback toggle) button;
  @override
  State<_AppMenuAnchor> createState() => _AppMenuAnchorState();
}

class _AppMenuAnchorState extends State<_AppMenuAnchor> {
  final _focus = FocusNode(debugLabel: 'AppMenu');
  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // MenuAnchor places its menu from the anchor's start edge towards the
    // end in the anchor's text direction. The anchor gets the opposite
    // direction, so the menu's end edge lines up with the button's; the
    // button and the items keep the real direction.
    final direction = Directionality.of(context);
    Widget keep(Widget child) =>
        Directionality(textDirection: direction, child: child);
    return Directionality(
      textDirection: direction == TextDirection.ltr
          ? TextDirection.rtl
          : TextDirection.ltr,
      child: MenuAnchor(
        childFocusNode: _focus,
        menuChildren: [for (final child in widget.children) keep(child)],
        builder: (context, menu, _) => keep(
          widget.button(_focus, () => menu.isOpen ? menu.close() : menu.open()),
        ),
      ),
    );
  }
}

/// An item of an [AppMoreMenu]. A [destructive] item (remove, delete) takes
/// the error role for its icon, label and highlight.
class AppMenuItem extends StatelessWidget {
  const AppMenuItem({
    required this.label,
    required this.onPressed,
    this.icon,
    this.destructive = false,
    this.selected,
    super.key,
  });
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool destructive;

  /// For a choice among items: true marks the current one with a check;
  /// null for an ordinary action.
  final bool? selected;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return MenuItemButton(
      style: destructive
          ? MenuItemButton.styleFrom(
              foregroundColor: colors.error,
              iconColor: colors.error,
              overlayColor: colors.error,
            )
          : null,
      leadingIcon: icon == null ? null : Icon(icon),
      trailingIcon: selected == true ? const Icon(Icons.check) : null,
      onPressed: onPressed,
      child: Semantics(selected: selected, child: Text(label)),
    );
  }
}

/// Says why a control is unavailable: a tooltip present only while [reason]
/// is set, so an enabled control keeps its own tooltip and semantics. The
/// control keeps its state (e.g. a switch mid-animation) when the reason
/// comes and goes.
class AppDisabledReason extends StatefulWidget {
  const AppDisabledReason({
    required this.reason,
    required this.child,
    super.key,
  });
  final String? reason;
  final Widget child;
  @override
  State<AppDisabledReason> createState() => _AppDisabledReasonState();
}

class _AppDisabledReasonState extends State<AppDisabledReason> {
  final _child = GlobalKey();
  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(key: _child, child: widget.child);
    return switch (widget.reason) {
      final reason? => Tooltip(message: reason, child: child),
      null => child,
    };
  }
}

/// The confirming action of a destructive choice (reset, delete, remove):
/// a filled button in the error colours of the scheme.
class AppDangerButton extends StatelessWidget {
  const AppDangerButton({
    required this.onPressed,
    required this.child,
    this.icon,
    super.key,
  }) : _text = false;

  /// The low-emphasis entry to a destructive action, e.g. "Delete" beside
  /// "Save" in a form: error-coloured text that opens [confirmAppDanger].
  const AppDangerButton.text({
    required this.onPressed,
    required this.child,
    this.icon,
    super.key,
  }) : _text = true;
  final VoidCallback? onPressed;
  final Widget child;
  final Widget? icon;
  final bool _text;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (_text) {
      final style = TextButton.styleFrom(foregroundColor: colors.error);
      return icon == null
          ? TextButton(onPressed: onPressed, style: style, child: child)
          : TextButton.icon(
              onPressed: onPressed,
              style: style,
              icon: icon!,
              label: child,
            );
    }
    final style = FilledButton.styleFrom(
      backgroundColor: colors.error,
      foregroundColor: colors.onError,
    );
    return icon == null
        ? FilledButton(onPressed: onPressed, style: style, child: child)
        : FilledButton.icon(
            onPressed: onPressed,
            style: style,
            icon: icon!,
            label: child,
          );
  }
}

/// Asks before a destructive action. Resolves to true only when the person
/// chose [confirmLabel]; dismissing the dialog counts as "no".
Future<bool> confirmAppDanger(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required String confirmLabel,
  required String cancelLabel,
  Key? confirmKey,
}) async {
  return _confirmApp(
    context,
    title: title,
    message: message,
    content: content,
    confirmLabel: confirmLabel,
    cancelLabel: cancelLabel,
    confirmKey: confirmKey,
    danger: true,
  );
}

/// Asks before a consequential but reversible action (a mode, an install):
/// the same dialog as [confirmAppDanger] with a filled confirming button in
/// the primary colours. Resolves to true only when the person chose
/// [confirmLabel].
Future<bool> confirmAppAction(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required String confirmLabel,
  required String cancelLabel,
  Key? confirmKey,
}) => _confirmApp(
  context,
  title: title,
  message: message,
  content: content,
  confirmLabel: confirmLabel,
  cancelLabel: cancelLabel,
  confirmKey: confirmKey,
  danger: false,
);

Future<bool> _confirmApp(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required String confirmLabel,
  required String cancelLabel,
  Key? confirmKey,
  required bool danger,
}) async {
  assert((message == null) != (content == null), 'message or content');
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          void confirm() => Navigator.pop(context, true);
          return AppFormDialog(
            title: Text(title),
            content: content ?? Text(message!),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(cancelLabel),
              ),
              danger
                  ? AppDangerButton(
                      key: confirmKey,
                      onPressed: confirm,
                      child: Text(confirmLabel),
                    )
                  : FilledButton(
                      key: confirmKey,
                      onPressed: confirm,
                      child: Text(confirmLabel),
                    ),
            ],
          );
        },
      ) ??
      false;
}

/// The body both details surfaces share: a title row with the close button,
/// then [children], scrolling within [maxHeight] of the window. The route,
/// the width and the padding stay with the surface that shows it.
class _DetailsBody extends StatelessWidget {
  const _DetailsBody({
    required this.title,
    required this.children,
    required this.maxWidth,
    required this.padding,
    this.actions = const [],
    this.childSpacing = 12,
  });
  final String title;
  final List<Widget> children;
  final double maxWidth;
  final EdgeInsetsGeometry padding;

  /// In the title row before the close button.
  final List<Widget> actions;
  final double childSpacing;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .8,
      maxWidth: maxWidth,
    ),
    child: SingleChildScrollView(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              ...actions,
              IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final child in children)
            Padding(
              padding: EdgeInsets.only(bottom: childSpacing),
              child: child,
            ),
        ],
      ),
    ),
  );
}

/// [actions] go in the title row before the close button.
Future<void> showAppDetails(
  BuildContext context, {
  required String title,
  required List<Widget> children,
  List<Widget> actions = const [],
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  sheetAnimationStyle: AnimationStyle(
    duration: AppMotion.duration(context, MotionPreference.system),
  ),
  builder: (context) => _DetailsBody(
    title: title,
    actions: actions,
    maxWidth: 680,
    padding: const EdgeInsets.fromLTRB(22, 4, 22, 24),
    children: children,
  ),
);

/// The same details as [showAppDetails], adaptive to the width: a modal
/// bottom sheet on compact screens and a dialog on wider ones. [builder]
/// may listen to a controller, so progress updates while it is open.
Future<void> showAppAdaptiveDetails(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
}) {
  if (MediaQuery.sizeOf(context).width < AppLayout.compact) {
    return showAppDetails(
      context,
      title: title,
      children: [Builder(builder: builder)],
    );
  }
  return showDialog<void>(
    context: context,
    animationStyle: AnimationStyle(
      duration: AppMotion.duration(context, MotionPreference.system),
    ),
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: _DetailsBody(
        title: title,
        maxWidth: 560,
        padding: const EdgeInsets.fromLTRB(24, 16, 16, 24),
        childSpacing: 0,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: Builder(builder: builder),
          ),
        ],
      ),
    ),
  );
}

/// [message] explains the choice; [descriptions] add a line under options.
Future<T?> showAppChoice<T>(
  BuildContext context, {
  required String title,
  required T value,
  required List<(T, String)> options,
  String? message,
  Map<T, String> descriptions = const {},
  MotionPreference motion = MotionPreference.system,
}) {
  return showModalBottomSheet<T>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    sheetAnimationStyle: AnimationStyle(
      duration: AppMotion.duration(context, motion),
    ),
    builder: (context) => SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 4, 22, 12),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            for (final option in options)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ListTile(
                  key: ValueKey('app-choice-${option.$1}'),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  title: Text(option.$2),
                  subtitle: descriptions[option.$1] == null
                      ? null
                      : Text(descriptions[option.$1]!),
                  selected: value == option.$1,
                  trailing: value == option.$1 ? const Icon(Icons.check) : null,
                  onTap: () {
                    Navigator.pop(context, option.$1);
                  },
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// Form selections share the rounded choice sheet used by settings.
class AppSelectField<T> extends StatelessWidget {
  const AppSelectField({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.motion = MotionPreference.system,
    super.key,
  });
  final String label;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T>? onChanged;
  final MotionPreference motion;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = theme.inputDecorationTheme.border;
    final radius = border is OutlineInputBorder
        ? border.borderRadius
        : BorderRadius.circular(12);
    return Semantics(
      button: true,
      enabled: onChanged != null,
      child: Material(
        color: theme.inputDecorationTheme.fillColor ?? Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onChanged == null
              ? null
              : () async {
                  FocusScope.of(context).unfocus();
                  final selected = await showAppChoice<T>(
                    context,
                    title: label,
                    value: value,
                    options: options,
                    motion: motion,
                  );
                  if (context.mounted && selected != null) {
                    onChanged?.call(selected);
                  }
                },
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              filled: false,
              enabled: onChanged != null,
              suffixIcon: const Icon(Icons.expand_more),
            ),
            child: Text(
              options.where((option) => option.$1 == value).firstOrNull?.$2 ??
                  value?.toString() ??
                  '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                // The M3 disabled role: onSurface at 38 % (UI-68).
                color: onChanged == null
                    ? theme.colorScheme.onSurface.withValues(alpha: .38)
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How loud an [AppStatusBanner] is.
enum AppStatusTone {
  /// Work runs by itself; nothing is asked of the person.
  progress,

  /// Work waits for the person.
  attention,

  /// Work failed and waits for the person.
  error,
}

/// One-line summary of background work above a list. It appears only while
/// there is something to report and carries at most a couple of actions;
/// the details open from [onTap].
class AppStatusBanner extends StatelessWidget {
  const AppStatusBanner({
    required this.title,
    this.message,
    this.tone = AppStatusTone.progress,
    this.icon,
    this.actions = const [],
    this.progress,
    this.onTap,
    this.tooltip,
    super.key,
  });
  final String title;
  final String? message;
  final AppStatusTone tone;
  final IconData? icon;
  final List<Widget> actions;

  /// Determinate progress 0..1; [AppStatusTone.progress] without a value
  /// shows an indeterminate bar.
  final double? progress;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final error = tone == AppStatusTone.error;
    final background = error
        ? colors.errorContainer
        : colors.surfaceContainerHigh;
    final foreground = error ? colors.onErrorContainer : colors.onSurface;
    final accent = switch (tone) {
      AppStatusTone.progress => colors.primary,
      AppStatusTone.attention => colors.tertiary,
      AppStatusTone.error => colors.onErrorContainer,
    };
    final leading =
        icon ??
        switch (tone) {
          AppStatusTone.progress => Icons.sync,
          AppStatusTone.attention => Icons.pending_actions,
          AppStatusTone.error => Icons.error_outline,
        };
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: text.titleSmall?.copyWith(color: foreground)),
        if (message case final message?)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodyMedium?.copyWith(
                color: error
                    ? colors.onErrorContainer
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            actions.isNotEmpty &&
            (constraints.maxWidth < AppLayout.compact ||
                MediaQuery.textScalerOf(context).scale(14) > 20);
        final row = Row(
          children: [
            Icon(leading, color: accent, size: 22),
            const SizedBox(width: 14),
            Expanded(child: body),
            if (!stacked)
              for (final action in actions) ...[
                const SizedBox(width: 8),
                action,
              ],
            if (actions.isEmpty && onTap != null) ...[
              const SizedBox(width: 8),
              Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
            ],
          ],
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                actions.isEmpty || stacked ? 16 : 12,
                stacked ? 4 : 12,
              ),
              child: row,
            ),
            if (stacked)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: actions,
                ),
              ),
            if (tone == AppStatusTone.progress)
              AppProgressBar(value: progress, minHeight: 3),
          ],
        );
      },
    );
    return Semantics(
      container: true,
      liveRegion: tone != AppStatusTone.progress,
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(AppLayout.radius),
        clipBehavior: Clip.antiAlias,
        child: onTap == null
            ? content
            : InkWell(
                onTap: onTap,
                // The whole banner opens its details: announced as a button;
                // its own action buttons stay separate targets.
                child: Semantics(
                  button: true,
                  child: tooltip == null
                      ? content
                      : Tooltip(message: tooltip!, child: content),
                ),
              ),
      ),
    );
  }
}

/// A status that comes and goes with work, e.g. an [AppStatusBanner]: it
/// appears only after the work has lasted [delay] and, once shown, stays at
/// least [hold], so short work neither flashes nor shifts the page. A
/// status that needs the person ([immediate]) appears at once. A change of
/// [child] while shown replaces it in place.
class AppDelayedStatus extends StatefulWidget {
  const AppDelayedStatus({
    required this.child,
    required this.motion,
    this.immediate = false,
    this.idle,
    super.key,
  });
  final Widget? child;
  final MotionPreference motion;
  final bool immediate;

  /// What stands in the place while no status is shown.
  final Widget? idle;

  static const delay = Duration(milliseconds: 300);
  static const hold = Duration(milliseconds: 600);

  @override
  State<AppDelayedStatus> createState() => _AppDelayedStatusState();
}

class _AppDelayedStatusState extends State<AppDelayedStatus> {
  Widget? _shown;
  DateTime? _shownAt;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(AppDelayedStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _show() {
    _timer?.cancel();
    _timer = null;
    _shown = widget.child;
    _shownAt ??= DateTime.now();
  }

  void _sync() {
    if (widget.child != null) {
      if (_shown != null || widget.immediate) {
        _show();
      } else {
        _timer ??= Timer(AppDelayedStatus.delay, () {
          if (!mounted) return;
          setState(() {
            _timer = null;
            if (widget.child != null) _show();
          });
        });
      }
      return;
    }
    // Nothing to report: a pending show is dropped; a shown status keeps
    // its minimum time on screen.
    if (_shown == null) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    final left = AppDelayedStatus.hold - DateTime.now().difference(_shownAt!);
    void hide() {
      _timer = null;
      _shown = null;
      _shownAt = null;
    }

    _timer?.cancel();
    if (left <= Duration.zero) {
      hide();
    } else {
      _timer = Timer(left, () {
        if (mounted) setState(hide);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppAnimatedSize(
    motion: widget.motion,
    child: _shown ?? widget.idle ?? const SizedBox(width: double.infinity),
  );
}

/// A list row with one button: at the row's end while it fits, under the
/// text at a narrow width or large text, so the title is never squeezed.
class AppActionTile extends StatelessWidget {
  const AppActionTile({
    required this.title,
    required this.action,
    this.leading,
    this.subtitle,
    this.onTap,
    super.key,
  });
  final Widget title, action;
  final Widget? leading, subtitle;

  /// The row itself, usually the same as [action].
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final stacked =
          constraints.maxWidth < 360 ||
          MediaQuery.textScalerOf(context).scale(14) > 20;
      if (!stacked) {
        return ListTile(
          leading: leading,
          title: title,
          subtitle: subtitle,
          trailing: action,
          onTap: onTap,
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: leading,
            title: title,
            subtitle: subtitle,
            onTap: onTap,
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: action,
            ),
          ),
        ],
      );
    },
  );
}

class AppActionRow extends StatelessWidget {
  const AppActionRow({required this.children, super.key});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final stacked =
          constraints.maxWidth < 280 ||
          MediaQuery.textScalerOf(context).scale(14) > 20;
      if (stacked) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              children[i],
            ],
          ],
        );
      }
      return Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 9),
            Expanded(child: children[i]),
          ],
        ],
      );
    },
  );
}

/// A list with the open item beside it (M3 list-detail) on an expanded
/// width; below that the caller shows the item over the list instead.
/// With nothing open the list takes the whole width; opening an item slides
/// its pane in from the end and the list gives way. Another item fades
/// through in the same pane. The handle between the panes resizes them by
/// dragging or with the arrow keys.
class AppListDetail extends StatefulWidget {
  const AppListDetail({
    required this.list,
    required this.detail,
    required this.motion,
    this.resizeLabel,
    this.onClose,
    super.key,
  });
  final Widget list;

  /// The open item; null: none, the list alone.
  final Widget? detail;

  /// Closes the open item. Given, Back (gesture, key or mouse button)
  /// closes the item first while its page is shown, before leaving it.
  final VoidCallback? onClose;
  final MotionPreference motion;

  /// Names the handle between the panes for screen readers and its
  /// tooltip; without it the panes cannot be resized.
  final String? resizeLabel;

  /// Whether [constraints] leave room for both panes.
  static bool fits(BoxConstraints constraints) =>
      constraints.maxWidth >= AppLayout.expanded;

  /// The narrowest a pane gets while resizing.
  static const minPane = 320.0;

  @override
  State<AppListDetail> createState() => _AppListDetailState();
}

class _AppListDetailState extends State<AppListDetail> {
  /// The item last open, kept while its pane slides away.
  Widget? _closing;

  /// The pane is sliding in or out: only then do the panes animate, so
  /// that resizing the window or the panes follows the pointer at once.
  bool _sliding = false;

  /// The list's width chosen with the handle; null: the default share.
  double? _listWidth;

  @override
  void didUpdateWidget(AppListDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final animated =
        AppMotion.duration(context, widget.motion) != Duration.zero;
    if ((widget.detail == null) != (oldWidget.detail == null) && animated) {
      _sliding = true;
    }
    if (widget.detail != null) {
      _closing = null;
    } else if (oldWidget.detail != null && animated) {
      _closing = oldWidget.detail;
    }
  }

  double _clamp(double list, double width) => list.clamp(
    AppListDetail.minPane,
    math.max(AppListDetail.minPane, width - AppListDetail.minPane - 24),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final colors = Theme.of(context).colorScheme;
      final width = constraints.maxWidth;
      final open = widget.detail != null;
      double current() =>
          _clamp(_listWidth ?? (width * .42).clamp(360.0, 480.0), width);
      final listWidth = current();
      final motion = AppMotion.duration(context, widget.motion);
      final duration = _sliding ? motion : Duration.zero;
      final detail = widget.detail ?? _closing;
      // The handle lives in the gutter between the panes.
      const gutter = 24.0;
      // From the width as it is now: several moves can come in one frame.
      void resize(double by) =>
          setState(() => _listWidth = _clamp(current() + by, width));
      final panes = ClipRect(
        child: Stack(
          children: [
            AnimatedPositionedDirectional(
              duration: duration,
              curve: AppMotion.curve,
              start: 0,
              top: 0,
              bottom: 0,
              width: open ? listWidth : width,
              child: widget.list,
            ),
            // Always laid out, past the end while closed, so that it can
            // slide in.
            AnimatedPositionedDirectional(
              duration: duration,
              curve: AppMotion.curve,
              start: open ? listWidth : width,
              top: 0,
              bottom: 0,
              width: width - listWidth,
              onEnd: () {
                // A move without animation (resizing) ends within a build:
                // there is nothing to settle then.
                if (!mounted || (!_sliding && _closing == null)) return;
                setState(() {
                  _sliding = false;
                  if (!open) _closing = null;
                });
              },
              child: detail == null
                  ? const SizedBox.shrink()
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: gutter,
                          child: open && widget.resizeLabel != null
                              ? _PaneHandle(
                                  label: widget.resizeLabel!,
                                  onDrag: (dx) => resize(
                                    Directionality.of(context) ==
                                            TextDirection.rtl
                                        ? -dx
                                        : dx,
                                  ),
                                  onStep: resize,
                                )
                              : null,
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsetsDirectional.only(
                              top: AppLayout.gap,
                              end: AppLayout.gap,
                              bottom: AppLayout.gap,
                            ),
                            child: Material(
                              color: colors.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(
                                AppLayout.radius,
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: motion == Duration.zero
                                  ? detail
                                  : PageTransitionSwitcher(
                                      duration: motion,
                                      // The item fills its pane from the
                                      // top instead of floating in the
                                      // middle of it.
                                      layoutBuilder: (entries) => Stack(
                                        fit: StackFit.expand,
                                        children: entries,
                                      ),
                                      transitionBuilder:
                                          (child, primary, secondary) =>
                                              FadeThroughTransition(
                                                animation: primary,
                                                secondaryAnimation: secondary,
                                                fillColor: Colors.transparent,
                                                child: child,
                                              ),
                                      child: detail,
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      );
      final close = widget.onClose;
      // Always in the tree, so that the panes keep their state; a hidden
      // page leaves Back to the shown one.
      final closes = open && close != null && AppPageVisibility.of(context);
      return PopScope(
        canPop: !closes,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && closes) close();
        },
        child: panes,
      );
    },
  );
}

/// The M3 drag handle between two panes: a short pill that widens its
/// touch target to the whole gutter; arrow keys move it as well.
class _PaneHandle extends StatefulWidget {
  const _PaneHandle({
    required this.label,
    required this.onDrag,
    required this.onStep,
  });
  final String label;
  final ValueChanged<double> onDrag, onStep;
  @override
  State<_PaneHandle> createState() => _PaneHandleState();
}

class _PaneHandleState extends State<_PaneHandle> {
  bool _active = false, _focused = false;

  void _set({bool? active, bool? focused}) => setState(() {
    _active = active ?? _active;
    _focused = focused ?? _focused;
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lit = _active || _focused;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Semantics(
      label: widget.label,
      onIncrease: () => widget.onStep(32),
      onDecrease: () => widget.onStep(-32),
      child: Tooltip(
        message: widget.label,
        excludeFromSemantics: true,
        child: FocusableActionDetector(
          onShowFocusHighlight: (value) => _set(focused: value),
          onShowHoverHighlight: (value) => _set(active: value),
          mouseCursor: SystemMouseCursors.resizeColumn,
          shortcuts: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft):
                VoidCallbackIntent(() => widget.onStep(rtl ? 32 : -32)),
            const SingleActivator(LogicalKeyboardKey.arrowRight):
                VoidCallbackIntent(() => widget.onStep(rtl ? -32 : 32)),
          },
          actions: {
            VoidCallbackIntent: CallbackAction<VoidCallbackIntent>(
              onInvoke: (intent) => intent.callback(),
            ),
          },
          child: GestureDetector(
            key: const ValueKey('app-pane-handle'),
            behavior: HitTestBehavior.opaque,
            // The panes follow the pointer from its first pixel.
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: (_) => _set(active: true),
            onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
            onHorizontalDragEnd: (_) => _set(active: false),
            child: Center(
              child: AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : AppMotion.reduced,
                width: 4,
                height: lit ? 56 : 48,
                decoration: BoxDecoration(
                  color: lit ? colors.onSurface : colors.outline,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppTwoColumn extends StatelessWidget {
  const AppTwoColumn({required this.first, required this.second, super.key});
  final Widget first, second;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < AppLayout.expanded) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 24), second],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: first),
          const SizedBox(width: 24),
          Expanded(child: second),
        ],
      );
    },
  );
}

/// Where keyboard focus goes while a coach card shows.
enum AppSpotlightFocus {
  /// Into the card (an offer, a confirmation): Tab stays in it.
  card,

  /// Onto the highlighted control (a field to fill, a button to press).
  target,

  /// Wherever it is.
  keep,
}

/// What an [AppSpotlight] shows: a coach [card], usually beside the
/// [target] it highlights. Without [veil] the card is a docked note and the
/// whole interface stays usable (a long operation the guide waits for).
@immutable
class AppSpotlightRequest {
  const AppSpotlightRequest({
    required this.card,
    this.target,
    this.veil = true,
    this.focus = AppSpotlightFocus.card,
    this.dockInset = 0,
    this.reachable = const {},
    this.above = false,
    this.onTargetUsed,
    this.onTargetLost,
    this.onDismiss,
  });
  final Widget card;

  /// The [AppSpotlightTarget.id] to highlight; null centres the card.
  final Object? target;
  final bool veil;
  final AppSpotlightFocus focus;

  /// Space kept free under a docked card (a bottom navigation bar).
  final double dockInset;

  /// Other targets that stay usable under the veil (the other fields of
  /// the form the target belongs to), without an outline.
  final Set<Object> reachable;

  /// The card goes above the target when it fits: a form's next fields
  /// below stay free, and so does the space a keyboard opens over.
  final bool above;

  /// The highlighted control was pressed; the press still reaches it.
  final VoidCallback? onTargetUsed;

  /// The target is no longer on screen: its page, dialog or route closed.
  final VoidCallback? onTargetLost;

  /// Escape.
  final VoidCallback? onDismiss;
}

/// Connects an [AppSpotlight] above the app's navigator with the screen
/// that decides what it shows. [source] is read while the spotlight builds;
/// [refresh] asks it to read again.
class AppSpotlightController extends ChangeNotifier {
  AppSpotlightRequest? Function(BuildContext context)? source;
  _AppSpotlightState? _host;

  /// The target that holds keyboard focus, if any; listeners hear changes.
  Object? get focusedTarget => _focusedTarget;
  Object? _focusedTarget;

  /// Safe to call at any time: a request during a frame's build waits for
  /// the frame to end.
  void refresh() {
    if (_refreshing) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _refreshing = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _refreshing = false;
        notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  bool _refreshing = false, _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Whether target [id] is on screen now: built, on a visible page and on
  /// the current route.
  bool shows(Object id) => _host?._targets[id]?.isNotEmpty ?? false;

  /// Whether field target [id] holds a value ([AppSpotlightTarget.filled]);
  /// null when it is not on screen or is not a field.
  bool? filled(Object id) => _host?._targets[id]?.lastOrNull?.widget.filled;

  /// Focuses the first focusable control inside target [id]; false when it
  /// is not on screen or holds nothing focusable.
  bool focusTarget(Object id) => _host?._focusTarget(id) ?? false;

  void _focused(Object? id) {
    if (_focusedTarget == id) return;
    _focusedTarget = id;
    // Targets come and go while the tree builds: tell listeners after it.
    refresh();
  }
}

/// Coach marks over the real interface. Placed above the navigator (for
/// example in `MaterialApp.builder`), it covers every route, dialogs
/// included: everything but the highlighted [AppSpotlightTarget] is dimmed,
/// the target keeps its own look inside a primary outline, and a short card
/// sits beside it. Only a visible target is highlighted.
///
/// A press on the target goes through to it and reports
/// [AppSpotlightRequest.onTargetUsed]; other pointers stop at the veil.
/// A target that disappears reports [AppSpotlightRequest.onTargetLost] once.
/// When a card that held focus closes, focus returns to where it was unless
/// something else took it meanwhile.
class AppSpotlight extends StatefulWidget {
  const AppSpotlight({
    required this.controller,
    required this.child,
    this.motion = MotionPreference.system,
    super.key,
  });
  final AppSpotlightController controller;
  final Widget child;
  final MotionPreference motion;
  @override
  State<AppSpotlight> createState() => _AppSpotlightState();
}

/// Marks a real control that an [AppSpotlight] above it can highlight or
/// focus. On a hidden page ([AppPageVisibility]) or under another route the
/// control is not a target.
class AppSpotlightTarget extends StatefulWidget {
  const AppSpotlightTarget({
    required this.id,
    required this.child,
    this.part = false,
    this.filled,
    super.key,
  });
  final Object id;
  final Widget child;

  /// A field's target: whether it holds a value, for a guide that waits
  /// for it ([AppSpotlightController.filled]); null for other controls.
  final bool? filled;

  /// The child is one piece of a control built elsewhere (the icon and the
  /// label of a navigation rail destination): the highlight covers all the
  /// pieces with this [id], and focus goes to the control around them.
  final bool part;
  @override
  State<AppSpotlightTarget> createState() => _AppSpotlightTargetState();
}

class _AppSpotlightScope extends InheritedWidget {
  const _AppSpotlightScope({required this.state, required super.child});
  final _AppSpotlightState state;
  @override
  bool updateShouldNotify(_AppSpotlightScope oldWidget) =>
      state != oldWidget.state;
}

class _AppSpotlightState extends State<AppSpotlight> {
  final _targets = <Object, List<_AppSpotlightTargetState>>{};
  final _area = GlobalKey();
  final _cardScope = FocusScopeNode(debugLabel: 'AppSpotlight card');
  AppSpotlightRequest? _request;
  Rect? _hole;
  List<Rect> _open = const [];
  bool _scheduled = false, _targetsChanged = false;
  Object? _revealed, _lost, _focusedFor;
  FocusNode? _returnFocus, _placed;

  bool get _active => _request != null;

  @override
  void initState() {
    super.initState();
    widget.controller._host = this;
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(AppSpotlight oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      if (oldWidget.controller._host == this) oldWidget.controller._host = null;
      widget.controller._host = this;
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    if (widget.controller._host == this) widget.controller._host = null;
    _cardScope.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Applies the request read in this build: resets per-target work when
  /// the target changes and keeps the focus to return to.
  void _apply(AppSpotlightRequest? next) {
    final previous = _request;
    _request = next;
    if (next?.target != previous?.target) {
      _lost = null;
      _revealed = null;
      _focusedFor = null;
      _releasePlaced();
    }
    if (next == null) {
      _hole = null;
      if (previous != null) _restoreFocus();
      return;
    }
    if (previous == null) {
      final focus = FocusManager.instance.primaryFocus;
      _returnFocus = focus is FocusScopeNode ? null : focus;
    }
    _schedule();
  }

  /// Takes focus off the control the spotlight focused for the step that
  /// ends, if it still holds it: a button or a navigation destination would
  /// otherwise keep its focus highlight after the guide moves on or closes.
  /// A text field keeps it: the user may be typing there.
  void _releasePlaced() {
    final placed = _placed;
    _placed = null;
    if (placed == null || !placed.hasPrimaryFocus) return;
    if (placed.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return;
    }
    placed.unfocus();
  }

  /// Back to the control focused before the card, unless the card's end
  /// already placed focus somewhere specific (an opened form, a dialog).
  void _restoreFocus() {
    final previous = _returnFocus;
    final owner = previous?.context;
    _returnFocus = null;
    if (previous == null || owner == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = FocusManager.instance.primaryFocus;
      if (!owner.mounted || (now != null && now is! FocusScopeNode)) return;
      if (previous.canRequestFocus) previous.requestFocus();
    });
  }

  void _register(Object id, _AppSpotlightTargetState target) {
    (_targets[id] ??= []).add(target);
    _targetsChanged = true;
    _schedule();
  }

  void _unregister(Object id, _AppSpotlightTargetState target) {
    _targets[id]?.remove(target);
    if (_targets[id]?.isEmpty ?? false) _targets.remove(id);
    _targetsChanged = true;
    if (widget.controller.focusedTarget == id && target._focus.hasFocus) {
      widget.controller._focused(null);
    }
    _schedule();
  }

  void _used(Object id) {
    final request = _request;
    if (request != null && request.target == id) request.onTargetUsed?.call();
  }

  /// The registered instances that make up target [id]: the last one, or
  /// all the pieces of a control assembled from parts.
  Iterable<_AppSpotlightTargetState> _pieces(Object id) {
    final targets = _targets[id];
    final last = targets?.lastOrNull;
    if (last == null) return const [];
    return last.widget.part
        ? targets!.where((target) => target.widget.part)
        : [last];
  }

  bool _focusTarget(Object id) {
    final target = _targets[id]?.lastOrNull;
    final node =
        target?._focus.traversalDescendants
            .where((node) => node.canRequestFocus)
            .firstOrNull ??
        (target != null && target.widget.part ? _control(target._focus) : null);
    if (node == null) return false;
    node.requestFocus();
    _placed = node;
    return true;
  }

  /// The control a part sits directly in, when it takes focus (a disabled
  /// one does not, and nothing further out is meant).
  static FocusNode? _control(FocusNode part) => switch (part.parent) {
    final FocusNode node
        when node is! FocusScopeNode &&
            node.canRequestFocus &&
            !node.skipTraversal =>
      node,
    _ => null,
  };

  /// Measures the target after the current frame: layout, scrolling, a
  /// window or text size change and page switches all end up here.
  void _schedule() {
    if (_scheduled ||
        !mounted ||
        !_active && widget.controller.source == null) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _measure();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _measure() {
    if (!mounted) return;
    // What is on screen changed: the source may choose another step.
    if (_targetsChanged) {
      _targetsChanged = false;
      setState(() {});
      return;
    }
    final request = _request;
    if (request == null) return;
    final id = request.target;
    Rect? hole;
    if (id != null) {
      final target = _targets[id]?.lastOrNull;
      final boxes = [
        for (final piece in _pieces(id))
          if (piece.context.findRenderObject() case final RenderBox box
              when box.attached && box.hasSize)
            box,
      ];
      if (target == null || boxes.isEmpty) {
        if (_lost != id) {
          _lost = id;
          request.onTargetLost?.call();
        }
        return;
      }
      final area = _area.currentContext?.findRenderObject();
      if (area is RenderBox && area.hasSize) {
        for (final box in boxes) {
          if (_visible(box, area) case final rect?) {
            hole = hole?.expandToInclude(rect) ?? rect;
          }
        }
        // Parts are bare icons and text with square corners: without the
        // extra room the rounded opening cuts the corners of the label.
        if (target.widget.part) hole = hole?.inflate(_SpotlightVeil.partInset);
      }
      if (_revealed != id) {
        _revealed = id;
        unawaited(_reveal(target.context));
      }
      if (request.focus == AppSpotlightFocus.target && _focusedFor != id) {
        _focusedFor = id;
        if (!target._focus.hasFocus) _focusTarget(id);
      }
    }
    if (request.focus == AppSpotlightFocus.card &&
        _cardScope.context != null &&
        !_cardScope.hasFocus) {
      _cardScope.requestFocus();
    }
    final area = _area.currentContext?.findRenderObject();
    final open = <Rect>[
      if (area is RenderBox && area.hasSize)
        for (final other in request.reachable)
          if (other != id)
            for (final target in _targets[other] ?? const [])
              if (target.context.findRenderObject() case final RenderBox box
                  when box.attached && box.hasSize)
                ?_visible(box, area),
    ];
    if (hole != _hole || !listEquals(open, _open)) {
      setState(() {
        _hole = hole;
        _open = open;
      });
    }
  }

  /// The part of [box] on screen, in [area] coordinates; null when none is.
  static Rect? _visible(RenderBox box, RenderBox area) {
    Rect inArea(RenderBox of) => MatrixUtils.transformRect(
      of.getTransformTo(area),
      Offset.zero & of.size,
    );
    var rect = inArea(box);
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is RenderBox && viewport.hasSize) {
      rect = rect.intersect(inArea(viewport));
    }
    rect = rect.intersect(Offset.zero & area.size);
    return rect.width >= 1 && rect.height >= 1 ? rect : null;
  }

  /// Scrolls the target fully into view, once per step.
  Future<void> _reveal(BuildContext target) async {
    final duration = AppMotion.duration(context, widget.motion);
    for (final policy in [
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    ]) {
      if (!target.mounted) return;
      await Scrollable.ensureVisible(
        target,
        alignmentPolicy: policy,
        duration: duration,
        curve: AppMotion.curve,
      );
    }
  }

  Widget _overlay(AppSpotlightRequest request) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    final padding = insets + const EdgeInsets.all(AppLayout.gap);
    final card = request.focus == AppSpotlightFocus.card
        ? FocusScope(node: _cardScope, child: request.card)
        : request.card;
    if (!request.veil) {
      // A docked note: only the card takes pointers.
      return Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: padding.copyWith(bottom: padding.bottom + request.dockInset),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _CoachLayout.maxWidth),
            child: card,
          ),
        ),
      );
    }
    Widget layers(Rect? hole) => Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          child: CustomPaint(
            key: const ValueKey('app-spotlight-veil'),
            painter: _SpotlightVeil(
              hole: hole,
              open: _open,
              veil: scheme.scrim.withValues(alpha: 0.42),
              outline: scheme.primary,
            ),
          ),
        ),
        CustomSingleChildLayout(
          delegate: _CoachLayout(
            hole: hole,
            padding: padding,
            above: request.above,
          ),
          child: card,
        ),
      ],
    );
    final hole = _hole;
    // The opening glides from one target to the next; with no target the
    // card is simply centred.
    if (hole == null || request.target == null) return layers(null);
    return TweenAnimationBuilder<Rect?>(
      tween: RectTween(end: hole),
      duration: AppMotion.duration(context, widget.motion),
      curve: AppMotion.curve,
      builder: (context, rect, _) => layers(rect),
    );
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.controller.source?.call(context);
    if (!identical(request, _request)) _apply(request);
    return _AppSpotlightScope(
      state: this,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): ?request?.onDismiss,
        },
        child: Stack(
          key: _area,
          fit: StackFit.expand,
          children: [
            NotificationListener<Notification>(
              onNotification: (_) {
                _schedule();
                return false;
              },
              child: widget.child,
            ),
            // Its own overlay: the card sits above the navigator, and the
            // tooltips of its buttons need one.
            if (request != null)
              Positioned.fill(
                child: RepaintBoundary(
                  child: Overlay.wrap(child: _overlay(request)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AppSpotlightTargetState extends State<AppSpotlightTarget> {
  _AppSpotlightState? _scope;
  Object? _id;
  final _focus = FocusNode(
    debugLabel: 'AppSpotlightTarget',
    canRequestFocus: false,
    skipTraversal: true,
  );

  void _attach() {
    // A page hidden by the page switch or covered by a pushed route (a
    // nested navigator's details) keeps its controls built but unseen.
    final visible =
        AppPageVisibility.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    final scope = visible
        ? context
              .dependOnInheritedWidgetOfExactType<_AppSpotlightScope>()
              ?.state
        : null;
    if (identical(scope, _scope) && _id == widget.id) return;
    if (_id case final id?) _scope?._unregister(id, this);
    _scope = scope;
    _id = widget.id;
    scope?._register(widget.id, this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attach();
  }

  @override
  void didUpdateWidget(AppSpotlightTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _attach();
    // The guide may wait for this field: let it read again.
    if (oldWidget.filled != widget.filled && _scope != null) {
      _scope!
        .._targetsChanged = true
        .._schedule();
    }
  }

  @override
  void dispose() {
    if (_id case final id?) _scope?._unregister(id, this);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _SpotlightProbe(
    onChange: () => _scope?._schedule(),
    child: Focus(
      focusNode: _focus,
      onFocusChange: (focused) {
        final controller = _scope?.widget.controller;
        if (focused) {
          controller?._focused(widget.id);
        } else if (controller?.focusedTarget == widget.id) {
          controller?._focused(null);
        }
      },
      child: Listener(
        onPointerUp: (_) => _scope?._used(widget.id),
        child: widget.child,
      ),
    ),
  );
}

/// Reports every layout and paint of a target: it may have moved.
class _SpotlightProbe extends SingleChildRenderObjectWidget {
  const _SpotlightProbe({required this.onChange, super.child});
  final VoidCallback onChange;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSpotlightProbe(onChange);
  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSpotlightProbe renderObject,
  ) => renderObject.onChange = onChange;
}

class _RenderSpotlightProbe extends RenderProxyBox {
  _RenderSpotlightProbe(this.onChange);
  VoidCallback onChange;
  @override
  void performLayout() {
    super.performLayout();
    onChange();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onChange();
  }
}

/// The dimmed interface with a rounded opening around the target. Pointers
/// in the opening reach the target; all others stop here.
class _SpotlightVeil extends CustomPainter {
  _SpotlightVeil({
    required this.hole,
    required this.veil,
    required this.outline,
    this.open = const [],
  });
  final Rect? hole;

  /// Reachable controls: dimmed like the rest, but they take pointers.
  final List<Rect> open;
  final Color veil, outline;

  static const _inset = 4.0;

  /// Extra room around a target made of parts ([AppSpotlightTarget.part]).
  /// A square corner stays inside an opening of radius r when the opening
  /// is at least r·(1 − 1/√2) larger: 6.5 for the 22 here, so 4 + 4.
  static const partInset = 4.0;

  RRect? get _opening {
    final rect = hole?.inflate(_inset);
    if (rect == null) return null;
    return RRect.fromRectAndRadius(
      rect,
      Radius.circular(
        math.min(rect.shortestSide / 2, AppLayout.radius + _inset),
      ),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final area = Path()..addRect(Offset.zero & size);
    final opening = _opening;
    if (opening == null) {
      canvas.drawPath(area, Paint()..color = veil);
      return;
    }
    canvas.drawPath(
      Path.combine(PathOperation.difference, area, Path()..addRRect(opening)),
      Paint()..color = veil,
    );
    canvas.drawRRect(
      opening.inflate(1),
      Paint()
        ..color = outline
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool hitTest(Offset position) =>
      !(_opening?.contains(position) ?? false) &&
      !open.any((rect) => rect.contains(position));

  @override
  bool shouldRepaint(_SpotlightVeil oldDelegate) =>
      hole != oldDelegate.hole ||
      !listEquals(open, oldDelegate.open) ||
      veil != oldDelegate.veil ||
      outline != oldDelegate.outline;
}

/// Places the coach card below the opening, above it when it does not fit,
/// otherwise in the larger free side; centred without an opening. The card
/// never covers the opening while either side has room for it.
class _CoachLayout extends SingleChildLayoutDelegate {
  _CoachLayout({required this.hole, required this.padding, this.above = false});
  final Rect? hole;
  final EdgeInsets padding;
  final bool above;

  static const maxWidth = 400.0;
  static const gap = 12.0;

  /// A side shorter than this is too small for a card.
  static const minRoom = 120.0;

  ({double above, double below}) _room(Rect area, Rect hole) => (
    above: hole.top - _SpotlightVeil._inset - gap - area.top,
    below: area.bottom - hole.bottom - _SpotlightVeil._inset - gap,
  );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final area = padding.deflateRect(Offset.zero & constraints.biggest);
    var height = area.height;
    if (hole case final hole?) {
      final room = _room(area, hole);
      final larger = math.max(room.above, room.below);
      if (larger >= minRoom) height = larger;
    }
    return BoxConstraints(
      maxWidth: math.max(0, math.min(area.width, maxWidth)),
      maxHeight: math.max(0, height),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final area = padding.deflateRect(Offset.zero & size);
    final hole = this.hole;
    if (hole == null) {
      return area.center - Offset(childSize.width / 2, childSize.height / 2);
    }
    final x = (hole.center.dx - childSize.width / 2)
        .clamp(area.left, math.max(area.left, area.right - childSize.width))
        .toDouble();
    final room = _room(area, hole);
    final fitsAbove = childSize.height <= room.above;
    final double y;
    if (above && fitsAbove) {
      y = hole.top - _SpotlightVeil._inset - gap - childSize.height;
    } else if (childSize.height <= room.below) {
      y = hole.bottom + _SpotlightVeil._inset + gap;
    } else if (fitsAbove) {
      y = hole.top - _SpotlightVeil._inset - gap - childSize.height;
    } else {
      y = room.below >= room.above ? area.bottom - childSize.height : area.top;
    }
    return Offset(
      x,
      y.clamp(area.top, math.max(area.top, area.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_CoachLayout oldDelegate) =>
      hole != oldDelegate.hole ||
      padding != oldDelegate.padding ||
      above != oldDelegate.above;
}

/// The short card of a coach mark: optional progress, a title, one or two
/// sentences and actions that wrap under each other with large text.
class AppCoachCard extends StatelessWidget {
  const AppCoachCard({
    required this.title,
    required this.message,
    required this.actions,
    this.step,
    this.steps,
    this.progress,
    this.icon,
    this.onClose,
    this.closeTooltip,
    this.semanticsLabel,
    super.key,
  });
  final String title, message;
  final List<Widget> actions;

  /// The current step, from 0, of [steps]; [progress] says it in words.
  final int? step, steps;
  final String? progress;

  /// An offer's icon above a centred title, as in an M3 dialog.
  final IconData? icon;

  /// A close button in the card's top corner, named by [closeTooltip].
  final VoidCallback? onClose;
  final String? closeTooltip;

  /// Names the card for screen readers.
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final step = this.step, steps = this.steps, icon = this.icon;
    final indicator = step != null && steps != null;
    final close = onClose == null
        ? null
        : IconButton(
            key: const ValueKey('app-coach-close'),
            tooltip: closeTooltip,
            onPressed: onClose,
            icon: const Icon(Icons.close),
          );
    final heading = Semantics(
      header: true,
      liveRegion: true,
      child: Text(
        title,
        textAlign: icon == null ? TextAlign.start : TextAlign.center,
        style: icon == null
            ? theme.textTheme.titleMedium
            : theme.textTheme.headlineSmall,
      ),
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: semanticsLabel,
      child: Material(
        key: const ValueKey('app-coach-card'),
        color: scheme.surfaceContainerHigh,
        elevation: 3,
        shadowColor: scheme.shadow,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppLayout.radius),
        ),
        // The text scrolls when large type needs more room than the side
        // of the target has; the actions always stay in view. The close
        // button sits in the corner, over the padding.
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.all(AppLayout.gap + 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (indicator) ...[
                            Padding(
                              // Room for the close button in the corner.
                              padding: EdgeInsetsDirectional.only(
                                end: close == null ? 0 : 36,
                              ),
                              child: Wrap(
                                spacing: AppLayout.smallGap,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  ExcludeSemantics(
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (var i = 0; i < steps; i++)
                                          Container(
                                            width: 14,
                                            height: 4,
                                            margin:
                                                const EdgeInsetsDirectional.only(
                                                  end: 4,
                                                ),
                                            decoration: BoxDecoration(
                                              color: i <= step
                                                  ? scheme.primary
                                                  : scheme.outlineVariant,
                                              borderRadius:
                                                  BorderRadius.circular(2),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (progress != null)
                                    Text(
                                      progress!,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          if (icon != null) ...[
                            Icon(icon, size: 24, color: scheme.secondary),
                            const SizedBox(height: AppLayout.gap),
                          ],
                          Padding(
                            padding: EdgeInsetsDirectional.only(
                              end: close != null && !indicator ? 36 : 0,
                            ),
                            child: heading,
                          ),
                          SizedBox(height: icon == null ? 6 : AppLayout.gap),
                          Text(
                            message,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppLayout.gap),
                  // Rows rather than a column of buttons: the card stays
                  // short and keeps the form under it in view.
                  Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppLayout.smallGap,
                    runSpacing: AppLayout.smallGap,
                    children: actions,
                  ),
                ],
              ),
            ),
            if (close != null)
              PositionedDirectional(top: 4, end: 4, child: close),
          ],
        ),
      ),
    );
  }
}
