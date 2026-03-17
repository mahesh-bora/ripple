import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/peer.dart';
import '../services/drop_channel.dart';
import 'radar_painter.dart';
import 'chat_screen.dart';

// ─────────────────────────────────────────────────────────────
// RadarScreen — the main "find nearby devices" screen.
//
// NEW: subscribes to DropChannel.peerLostStream so that when a
// peer stops advertising (walked away, closed the app, or
// enabled Stealth Mode) their dot disappears from the radar
// within ~8 seconds.
// ─────────────────────────────────────────────────────────────
class RadarScreen extends StatefulWidget {
  final String nickname;
  const RadarScreen({super.key, required this.nickname});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin {

  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseAnim;

  // Keyed by nickname (stable across MAC rotations) so
  // peerLostStream (which carries the name) removes the right entry.
  final Map<String, Peer>   _peers      = {};
  final Map<String, double> _peerAngles = {};
  bool _scanning = false;

  final _channel = DropChannel.instance;
  final _rng = math.Random();

  StreamSubscription<Peer>?   _peerFoundSub;
  StreamSubscription<String>? _peerLostSub;

  @override
  void initState() {
    super.initState();

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();

    _pulseAnim = CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeOut);

    _startScanning();
  }

  Future<void> _leaveRadar() async {
    // Cancel stream subscriptions first so no setState fires during teardown.
    await _peerFoundSub?.cancel();
    await _peerLostSub?.cancel();

    // Gracefully disconnect every connected peer.
    for (final peer in _peers.values.where((p) => p.isConnected)) {
      try {
        await _channel.disconnect(peer.id);
      } catch (_) {}
    }

    // Stop BLE scanner + advertiser.
    await _channel.stopScan();

    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _startScanning() async {
    setState(() => _scanning = true);
    try {
      await _channel.startScan(widget.nickname);
    } catch (e) {
      _showError('Could not start BLE scan: $e');
    }

    // ── Peer discovered ────────────────────────────────────
    _peerFoundSub = _channel.peerStream.listen((p) {
      if (!mounted) return;
      setState(() {
        final existing = _peers[p.nickname];
        _peers[p.nickname] = p.copyWith(
          isConnected: existing?.isConnected ?? false,
        );
      });
    });

    // ── Peer gone (stealth mode / out of range / app closed) ─
    // Android fires this after ~8 s of no scan results.
    // We remove the entry so the dot vanishes from the radar.
    _peerLostSub = _channel.peerLostStream.listen((nickname) {
      if (!mounted) return;
      setState(() {
        _peers.remove(nickname);
        _peerAngles.remove(nickname); // release the stable angle slot too
      });
    });
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _peerFoundSub?.cancel();
    _peerLostSub?.cancel();
    // stopScan is called by _leaveRadar when the user taps back.
    // If the OS destroys the widget without back navigation (e.g. task kill),
    // we still attempt a best-effort stop here.
    _channel.stopScan();
    super.dispose();
  }

  Future<void> _onPeerTapped(Peer peer) async {
    if (peer.isConnected) { _openChat(peer); return; }

    final snack = ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Connecting to ${peer.nickname}…',style: TextStyle(color: Colors.grey),),
        duration: const Duration(seconds: 10),
        backgroundColor: const Color(0xFF0f1628),
      ),
    );

    try {
      final ok = await _channel.connectTo(peer.id);
      snack.close();
      if (ok) {
        setState(() => _peers[peer.nickname] = peer.copyWith(isConnected: true));
        if (mounted) _openChat(_peers[peer.nickname]!);
      } else {
        if (mounted) _showError('Could not connect to \${peer.nickname}');
      }
    } on PlatformException catch (e) {
      snack.close();
      if (mounted) _showError(e.message ?? 'Connection failed');
    }
  }

  void _openChat(Peer peer) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)),
  );

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: const Color(0xFF7f1d1d)),
    );
  }

  double _angleFor(String nickname) =>
      _peerAngles.putIfAbsent(nickname, () => _rng.nextDouble() * 2 * math.pi);

  @override
  Widget build(BuildContext context) {
    final peerList = _peers.values.toList();

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leaveRadar();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF05080f),
        appBar: AppBar(
          backgroundColor: const Color(0xFF05080f),
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new,
                color: Color(0xFF38bdf8), size: 20),
            tooltip: 'Back',
            onPressed: _leaveRadar,
          ),
          title: const Row(
            children: [
              Text('🌊', style: TextStyle(fontSize: 22)),
              SizedBox(width: 8),
              Text(
                'Ripple',
                style: TextStyle(
                  fontWeight: FontWeight.w800, fontSize: 22,
                  letterSpacing: -0.5, color: Color(0xFF38bdf8),
                ),
              ),
            ],
          ),
          actions: [
            if (_scanning)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Row(
                  children: [
                    Container(
                      width: 7, height: 7,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle, color: Color(0xFF34d399),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'scanning',
                      style: TextStyle(
                        fontSize: 12, color: Color(0xFF34d399),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Text(
                    peerList.isEmpty
                        ? 'Looking for nearby devices…'
                        : '${peerList.length} device nearby',
                    style: const TextStyle(
                      color: Color(0xFF64748b), fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = math.min(constraints.maxWidth, constraints.maxHeight);
                  final cx   = constraints.maxWidth  / 2;
                  final cy   = constraints.maxHeight / 2;
                  final maxR = size / 2 - 8;

                  return AnimatedBuilder(
                    animation: _pulseAnim,
                    builder: (context, _) {
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: CustomPaint(
                              painter: RadarPainter(
                                peers: peerList,
                                pulseValue: _pulseAnim.value,
                                peerAngles: peerList
                                    .map((p) => _angleFor(p.nickname))
                                    .toList(),
                              ),
                            ),
                          ),
                          Positioned(
                            left: cx - 16, top: cy + 20,
                            child: const Text(
                              'you',
                              style: TextStyle(
                                color: Color(0xFF38bdf8), fontSize: 11,
                                fontWeight: FontWeight.w700, letterSpacing: 1,
                              ),
                            ),
                          ),
                          ...peerList.asMap().entries.map((entry) {
                            final peer  = entry.value;
                            final angle = _angleFor(peer.nickname);
                            final r     = maxR * (1.0 - (peer.proximity * 0.75 + 0.1));
                            final px    = cx + r * math.cos(angle);
                            final py    = cy + r * math.sin(angle);
                            return Positioned(
                              left: px - 50, top: py + 14,
                              child: SizedBox(
                                width: 100,
                                child: Center(
                                  child: PeerBubble(
                                    peer: peer,
                                    onTap: () => _onPeerTapped(peer),
                                  ),
                                ),
                              ),
                            );
                          }),
                        ],
                      );
                    },
                  );
                },
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              child: Text(
                peerList.isEmpty
                    ? 'Make sure the other device has Ripple open'
                    : 'Tap a device to connect and chat',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFF374151), fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}