import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:newton_particles/newton_particles.dart';
import '../models/message.dart';
import '../models/peer.dart';
import '../services/drop_channel.dart';

// ─────────────────────────────────────────────────────────────
// ChatScreen — encrypted BLE chat with a single peer.
//
// NEW FEATURES:
//   1. Fading Messages  — each bubble fades to 0 opacity over
//      60 s via AnimationController, then a MethodChannel call
//      deletes it from the native DB.
//   2. RSSI Brightness  — the closer the sender, the brighter
//      the bubble colour (driven by msg.rssi).
// ─────────────────────────────────────────────────────────────
class ChatScreen extends StatefulWidget {
  final Peer peer;
  const ChatScreen({super.key, required this.peer});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with TickerProviderStateMixin {
  final _controller = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _messages   = <RippleMessage>[];
  bool _sending     = false;

  // id → AnimationController (one per bubble, 60-s fade)
  final _fadeControllers = <String, AnimationController>{};

  // id → GlobalKey so we can locate each bubble on screen at dissolve time
  final _bubbleKeys = <String, GlobalKey>{};

  final _channel = DropChannel.instance;
  StreamSubscription<RippleMessage>? _messageSub;

  // ── MethodChannel for DB deletion ─────────────────────────
  static const _methodCh = MethodChannel('com.example.ripple/drop');

  @override
  void initState() {
    super.initState();
    _messageSub = _channel.messageStream.listen((msg) {
      final bool isFromThisPeer =
          msg.fromName.trim().toLowerCase() ==
              widget.peer.nickname.trim().toLowerCase();
      if (!isFromThisPeer) return;
      if (_messages.any((m) => m.id == msg.id)) return;
      if (mounted) {
        setState(() => _messages.add(msg));
        _bubbleKeys[msg.id] = GlobalKey();
        _startFadeTimer(msg);
        _scrollToBottom();
      }
    });
  }

  // ── Start the 60-second fade for a message ─────────────────
  void _startFadeTimer(RippleMessage msg) {
    final ctrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 60),
      value: 1.0,
    );
    ctrl.animateTo(0.0, curve: Curves.linear);
    ctrl.addStatusListener((status) async {
      if (status == AnimationStatus.completed) {
        try {
          await _methodCh.invokeMethod<void>(
            'deleteMessage', {'messageId': msg.id},
          );
        } catch (_) {}
        if (mounted) {
          setState(() {
            _messages.removeWhere((m) => m.id == msg.id);
            _fadeControllers.remove(msg.id)?.dispose();
            _bubbleKeys.remove(msg.id);
          });
        }
      }
    });
    _fadeControllers[msg.id] = ctrl;
  }

  @override
  void dispose() {
    _messageSub?.cancel();
    _controller.dispose();
    _scrollCtrl.dispose();
    for (final ctrl in _fadeControllers.values) ctrl.dispose();
    super.dispose();
  }

  // ── Tap anywhere → bubbles crumble into stardust ──────────
  void _dissolveAll() {
    if (_messages.isEmpty) return;
    HapticFeedback.heavyImpact();

    // Collect the full screen Rect of every visible bubble
    final rects = <Rect>[];
    for (final id in _messages.map((m) => m.id)) {
      final box = _bubbleKeys[id]?.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final pos = box.localToGlobal(Offset.zero);
        rects.add(pos & box.size);
      }
    }

    // Wipe messages + controllers immediately
    final ids = _messages.map((m) => m.id).toList();
    for (final ctrl in _fadeControllers.values) ctrl.dispose();
    _fadeControllers.clear();
    _bubbleKeys.clear();
    if (mounted) setState(() => _messages.clear());

    for (final id in ids) {
      _methodCh.invokeMethod<void>('deleteMessage', {'messageId': id}).catchError((_) {});
    }

    if (rects.isEmpty) return;

    final screenSize = MediaQuery.of(context).size;

    // For each bubble, scatter many tiny emitters across its width
    // so the entire bubble surface dissolves — not just the centre.
    // Each emitter column drifts upward (angle ~-90°) with very short
    // travel distance and slow lifespan → stardust floating away.
    final effects = <DeterministicEffectConfiguration>[];

    for (final rect in rects) {
      // How many column emitters to spread across the bubble width
      final columns = (rect.width / 12).ceil().clamp(3, 14);
      for (int c = 0; c < columns; c++) {
        // evenly spaced x positions across the bubble
        final xFrac = rect.left + (rect.width / (columns - 1)) * c;
        // random y scatter within the bubble height
        final yFrac = rect.top + rect.height * 0.5;

        effects.add(DeterministicEffectConfiguration(
          deterministicProperties: const DeterministicProperties(
            // Mostly upward with gentle side drift: -60° to -120°
            angle: NumRange.between(-120, -60),
            distance: NumRange.between(20, 80),
          ),
          visualProperties: const VisualProperties(
            // Tiny dust particles, shrink as they float
            endScale: NumRange.between(0, 0.3),
            fadeOutThreshold: NumRange.between(0.3, 0.7),
            fadeInThreshold: NumRange.between(0.0, 0.1),
          ),
          emissionProperties: EmissionProperties(
            origin: Offset(
              xFrac / screenSize.width,
              yFrac / screenSize.height,
            ),
            // Spread origin slightly so particles don't all start on the same line
            minOriginOffset: Offset(-0.015, -rect.height / 2 / screenSize.height),
            maxOriginOffset: Offset( 0.015,  rect.height / 2 / screenSize.height),
            particleCount: 12,
            particlesPerEmit: 3,
            emitDuration: const Duration(milliseconds: 60),
            particleLifespan: const DurationRange.between(
              Duration(milliseconds: 600),
              Duration(milliseconds: 1400),
            ),
          ),
          particleConfiguration: const ParticleConfiguration(
            shape: CircleShape(),
            size: Size(3, 3),
          ),
        ));
      }
    }

    OverlayEntry? entry;
    entry = OverlayEntry(builder: (_) => _NewtonDissolveOverlay(
      effects: effects,
      durationMs: 1800,
      onComplete: () => entry?.remove(),
    ));
    Overlay.of(context).insert(entry);
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() { _sending = true; _controller.clear(); });
    try {
      await _channel.sendMessage(widget.peer.id, text);
      final outgoing = RippleMessage(
        id       : DateTime.now().millisecondsSinceEpoch.toString(),
        fromId   : _channel.myDeviceId ?? 'me',
        fromName : _channel.myNickname,
        text     : text,
        timestamp: DateTime.now(),
        isMine   : true,
        rssi     : 0,
      );
      _bubbleKeys[outgoing.id] = GlobalKey();
      setState(() => _messages.add(outgoing));
      _startFadeTimer(outgoing);
      _scrollToBottom();
    } on PlatformException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Send failed: ${e.message}'),
        backgroundColor: const Color(0xFF7f1d1d),
      ));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(0.0,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF05080f),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0a0f1a),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios, color: Color(0xFF38bdf8), size: 18),
          onPressed: () => Navigator.pop(context),
        ),
        title: Row(
          children: [
            Container(
              width: 36, height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0f2d3d),
                border: Border.all(
                  color: const Color(0xFF34d399).withOpacity(0.5),
                  width: 1.5,
                ),
              ),
              child: Center(
                child: Text(
                  widget.peer.nickname.isNotEmpty
                      ? widget.peer.nickname[0].toUpperCase() : '?',
                  style: const TextStyle(
                    color: Color(0xFF34d399),
                    fontWeight: FontWeight.w800, fontSize: 15,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.peer.nickname,
                  style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700,
                    color: Color(0xFFe2e8f0),
                  ),
                ),
                Row(children: [
                  Container(
                    width: 5, height: 5,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle, color: Color(0xFF34d399),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Text('connected · encrypted',
                    style: TextStyle(
                      fontSize: 10, color: Color(0xFF34d399),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ]),
              ],
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Icon(Icons.lock_outline,
                color: const Color(0xFF34d399).withOpacity(0.7), size: 18),
          ),
        ],
      ),

      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            color: const Color(0xFF0a1628),
            child: const Text(
              '🔐  Messages are end-to-end encrypted over BLE · fade in 60 s',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Color(0xFF475569)),
            ),
          ),

          // ── Messages list — tap anywhere to dissolve ────────
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _dissolveAll,
              child: _messages.isEmpty
                  ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('🌊', style: TextStyle(fontSize: 40)),
                    SizedBox(height: 12),
                    Text('Say hello — offline & encrypted',
                        style: TextStyle(color: Color(0xFF374151), fontSize: 14)),
                  ],
                ),
              )
                  : ListView.builder(
                controller: _scrollCtrl,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                reverse: true,
                itemCount: _messages.length,
                itemBuilder: (_, i) {
                  final msg = _messages[_messages.length - 1 - i];
                  final fadeCtrl = _fadeControllers[msg.id];
                  final key = _bubbleKeys.putIfAbsent(msg.id, GlobalKey.new);
                  if (fadeCtrl == null) {
                    return _MessageBubble(key: key, msg: msg, opacity: 1.0);
                  }
                  return AnimatedBuilder(
                    animation: fadeCtrl,
                    builder: (_, __) => _MessageBubble(
                      key: key, msg: msg, opacity: fadeCtrl.value,
                    ),
                  );
                },
              ),
            ),
          ),

          _InputBar(
            controller: _controller,
            sending: _sending,
            onSend: _send,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// _MessageBubble — pure display widget.
// Opacity is driven by the 60-s fade AnimationController.
// The parent's GestureDetector handles the dissolve tap.
// ─────────────────────────────────────────────────────────────
class _MessageBubble extends StatelessWidget {
  final RippleMessage msg;
  final double        opacity;

  const _MessageBubble({super.key, required this.msg, this.opacity = 1.0});

  double get _proximityFactor {
    if (msg.isMine) return 0.5;
    final rssi = msg.rssi.toDouble().clamp(-100.0, -40.0);
    return (rssi + 100) / 60.0;
  }

  Color get _borderColor {
    if (msg.isMine) return const Color(0xFF38bdf8).withOpacity(0.25);
    return Color.lerp(
      const Color(0xFF1e3a4a),
      const Color(0xFF34d399),
      _proximityFactor,
    )!.withOpacity(0.6 + _proximityFactor * 0.4);
  }

  Color get _bgColor {
    if (msg.isMine) return const Color(0xFF0c2a3a);
    return Color.lerp(
      const Color(0xFF0f1a2e),
      const Color(0xFF0d2e28),
      _proximityFactor,
    )!;
  }

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: Align(
        alignment: msg.isMine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.72,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: _bgColor,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(msg.isMine ? 16 : 4),
              bottomRight: Radius.circular(msg.isMine ? 4 : 16),
            ),
            border: Border.all(color: _borderColor, width: 1),
            boxShadow: msg.isMine ? [] : [
              BoxShadow(
                color: const Color(0xFF34d399)
                    .withOpacity(0.05 + _proximityFactor * 0.20),
                blurRadius: 8 + _proximityFactor * 16,
                spreadRadius: _proximityFactor * 2,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment:
            msg.isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (!msg.isMine) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      msg.fromName,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Color.lerp(
                          const Color(0xFF2d6e5c),
                          const Color(0xFF34d399),
                          _proximityFactor,
                        ),
                        letterSpacing: 0.5,
                      ),
                    ),
                    if (msg.rssi != 0) ...[
                      const SizedBox(width: 6),
                      _RssiIndicator(proximityFactor: _proximityFactor),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
              ],
              Text(
                msg.text,
                style: const TextStyle(
                  fontSize: 14, color: Color(0xFFe2e8f0), height: 1.4,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _formatTime(msg.timestamp),
                    style: TextStyle(
                      fontSize: 10,
                      color: const Color(0xFF64748b).withOpacity(0.8),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.timelapse_rounded,
                    size: 10,
                    color: const Color(0xFF64748b)
                        .withOpacity(0.3 + opacity * 0.5),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatTime(DateTime t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

// ── Tiny signal-strength bars ──────────────────────────────
class _RssiIndicator extends StatelessWidget {
  final double proximityFactor; // 0 = far, 1 = close

  const _RssiIndicator({required this.proximityFactor});

  @override
  Widget build(BuildContext context) {
    final bars = (proximityFactor * 3).ceil().clamp(0, 3);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(3, (i) {
        final active = i < bars;
        return Container(
          width: 3,
          height: 4.0 + i * 2.5,
          margin: const EdgeInsets.only(left: 1),
          decoration: BoxDecoration(
            color: active
                ? Color.lerp(
              const Color(0xFF2d6e5c),
              const Color(0xFF34d399),
              proximityFactor,
            )
                : const Color(0xFF1e3a4a),
            borderRadius: BorderRadius.circular(1),
          ),
        );
      }),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// _NewtonDissolveOverlay
//
// Full-screen IgnorePointer overlay hosting a Newton widget.
// Removes itself after [durationMs] ms once all stardust fades.
// ─────────────────────────────────────────────────────────────
class _NewtonDissolveOverlay extends StatefulWidget {
  final List<DeterministicEffectConfiguration> effects;
  final VoidCallback onComplete;
  final int durationMs;

  const _NewtonDissolveOverlay({
    required this.effects,
    required this.onComplete,
    this.durationMs = 1800,
  });

  @override
  State<_NewtonDissolveOverlay> createState() => _NewtonDissolveOverlayState();
}

class _NewtonDissolveOverlayState extends State<_NewtonDissolveOverlay> {
  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: widget.durationMs), () {
      if (mounted) widget.onComplete();
    });
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox.expand(
        child: Newton(
          effectConfigurations: widget.effects,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// _InputBar  (unchanged except extracted into own widget)
// ─────────────────────────────────────────────────────────────
class _InputBar extends StatelessWidget {
  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;

  const _InputBar({
    required this.controller,
    required this.sending,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        16, 8, 16, MediaQuery.of(context).padding.bottom + 8,
      ),
      decoration: const BoxDecoration(
        color: Color(0xFF0a0f1a),
        border: Border(top: BorderSide(color: Color(0xFF1a2340))),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              style: const TextStyle(color: Color(0xFFe2e8f0), fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Message…',
                hintStyle: const TextStyle(color: Color(0xFF374151)),
                filled: true,
                fillColor: const Color(0xFF0f1628),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10,
                ),
              ),
              onSubmitted: (_) => onSend(),
              textInputAction: TextInputAction.send,
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: onSend,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 44, height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: sending
                    ? const Color(0xFF1e3a4a)
                    : const Color(0xFF38bdf8),
              ),
              child: sending
                  ? const Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(
                  strokeWidth: 2, color: Color(0xFF38bdf8),
                ),
              )
                  : const Icon(
                Icons.send_rounded,
                color: Color(0xFF05080f),
                size: 20,
              ),
            ),
          ),
        ],
      ),
    );
  }
}