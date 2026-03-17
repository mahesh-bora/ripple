import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/peer.dart';

// ─────────────────────────────────────────────────────────────
// RadarPainter — draws the pulsing radar rings + peer dots.
//
// Layout:
//   • 3 concentric rings (far / mid / close)
//   • Crosshair lines
//   • One dot per peer, positioned by RSSI proximity
//   • "You" dot always at centre
// ─────────────────────────────────────────────────────────────
class RadarPainter extends CustomPainter {
  final List<Peer> peers;
  final double pulseValue;   // 0.0 → 1.0, driven by AnimationController
  final List<double> peerAngles; // pre-computed stable angles per peer

  RadarPainter({
    required this.peers,
    required this.pulseValue,
    required this.peerAngles,
  });

  static const _ringColor  = Color(0xFF1a3a4a);
  static const _lineColor  = Color(0xFF0d2233);
  static const _youColor   = Color(0xFF38bdf8);
  static const _peerColor  = Color(0xFF34d399);
  static const _pulseColor = Color(0xFF38bdf8);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final maxR = math.min(cx, cy) - 8;

    _drawRings(canvas, cx, cy, maxR);
    _drawCrosshair(canvas, cx, cy, maxR);
    _drawPulse(canvas, cx, cy, maxR);
    _drawPeers(canvas, cx, cy, maxR);
    _drawYou(canvas, cx, cy);
  }

  void _drawRings(Canvas c, double cx, double cy, double maxR) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (final fraction in [1.0, 0.66, 0.33]) {
      paint.color = _ringColor.withOpacity(fraction == 1.0 ? 0.8 : 0.5);
      c.drawCircle(Offset(cx, cy), maxR * fraction, paint);
    }
  }

  void _drawCrosshair(Canvas c, double cx, double cy, double maxR) {
    final paint = Paint()
      ..color = _lineColor
      ..strokeWidth = 1.0;

    c.drawLine(Offset(cx - maxR, cy), Offset(cx + maxR, cy), paint);
    c.drawLine(Offset(cx, cy - maxR), Offset(cx, cy + maxR), paint);
  }

  void _drawPulse(Canvas c, double cx, double cy, double maxR) {
    // Expanding ring that fades out as it grows
    final r = maxR * pulseValue;
    final opacity = (1.0 - pulseValue).clamp(0.0, 1.0);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = _pulseColor.withOpacity(opacity * 0.6);
    c.drawCircle(Offset(cx, cy), r, paint);
  }

  void _drawPeers(Canvas c, double cx, double cy, double maxR) {
    for (int i = 0; i < peers.length; i++) {
      final peer = peers[i];
      final angle = i < peerAngles.length ? peerAngles[i] : (i * 1.3);

      // proximity 1.0 = very close → small radius from centre
      // proximity 0.0 = far away  → near edge of radar
      final distFraction = 1.0 - (peer.proximity * 0.75 + 0.1);
      final r = maxR * distFraction;

      final px = cx + r * math.cos(angle);
      final py = cy + r * math.sin(angle);

      // Glow
      final glowPaint = Paint()
        ..color = _peerColor.withOpacity(0.15)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
      c.drawCircle(Offset(px, py), 14, glowPaint);

      // Dot
      final dotPaint = Paint()
        ..color = peer.isConnected ? _youColor : _peerColor;
      c.drawCircle(Offset(px, py), peer.isConnected ? 7 : 5, dotPaint);

      // Ring around connected peer
      if (peer.isConnected) {
        final ringPaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = _youColor.withOpacity(0.5);
        c.drawCircle(Offset(px, py), 12, ringPaint);
      }
    }
  }

  void _drawYou(Canvas c, double cx, double cy) {
    // Outer glow
    final glowPaint = Paint()
      ..color = _youColor.withOpacity(0.2)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);
    c.drawCircle(Offset(cx, cy), 16, glowPaint);

    // Centre dot
    final paint = Paint()..color = _youColor;
    c.drawCircle(Offset(cx, cy), 8, paint);

    // Outer ring
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = _youColor.withOpacity(0.6);
    c.drawCircle(Offset(cx, cy), 16, ringPaint);
  }

  @override
  bool shouldRepaint(RadarPainter old) =>
      old.pulseValue != pulseValue ||
          old.peers.length != peers.length ||
          old.peers.any((p) {
            final match = old.peers.firstWhere(
                  (o) => o.id == p.id,
              orElse: () => p,
            );
            return match.rssi != p.rssi || match.isConnected != p.isConnected;
          });
}

// ─────────────────────────────────────────────────────────────
// PeerBubble — the floating name label under each peer dot
// ─────────────────────────────────────────────────────────────
class PeerBubble extends StatelessWidget {
  final Peer peer;
  final VoidCallback onTap;

  const PeerBubble({super.key, required this.peer, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: peer.isConnected
              ? const Color(0xFF0c2a3a)
              : const Color(0xFF0a1628),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: peer.isConnected
                ? const Color(0xFF38bdf8).withOpacity(0.6)
                : const Color(0xFF34d399).withOpacity(0.4),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: (peer.isConnected
                  ? const Color(0xFF38bdf8)
                  : const Color(0xFF34d399))
                  .withOpacity(0.15),
              blurRadius: 12,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6, height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: peer.isConnected
                    ? const Color(0xFF38bdf8)
                    : const Color(0xFF34d399),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              peer.nickname,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: peer.isConnected
                    ? const Color(0xFF38bdf8)
                    : const Color(0xFFe2e8f0),
              ),
            ),
          ],
        ),
      ),
    );
  }
}