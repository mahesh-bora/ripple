import 'dart:async';
import 'package:flutter/services.dart';
import '../models/peer.dart';
import '../models/message.dart';

/// ─────────────────────────────────────────────────────────────
/// DropChannel — the single source of truth for all
/// Platform Channel communication in Ripple.
///
/// NEW FEATURES:
///   • setStealthMode(bool)  — toggles "Stealth Mode".
///     When stealth = true  → BLE Advertiser stops  (invisible)
///     When stealth = false → BLE Advertiser restarts (visible)
///     The BLE Scanner keeps running in both modes so you can
///     still *receive* messages without being discoverable.
///
///   • deleteMessage(String id) — asks native DB to delete a
///     message after its 60-second fade-out completes.
///
/// Channel names (must match MainActivity.kt exactly):
///   METHOD  → "com.example.ripple/drop"
///   EVENT 1 → "com.example.ripple/peers"      (discovered peers)
///   EVENT 2 → "com.example.ripple/messages"   (incoming messages)
/// ─────────────────────────────────────────────────────────────
class DropChannel {
  DropChannel._();
  static final DropChannel instance = DropChannel._();

  // ── Channel declarations ──────────────────────────────────
  static const _method = MethodChannel('com.example.ripple/drop');
  static const _peerCh = EventChannel('com.example.ripple/peers');
  static const _msgCh  = EventChannel('com.example.ripple/messages');

  // ── Internal state ────────────────────────────────────────
  String? _myDeviceId;
  String  _myNickname  = 'Unknown';
  bool    _stealthMode = false;

  String? get myDeviceId  => _myDeviceId;
  String  get myNickname  => _myNickname;

  /// True when the BLE Advertiser is suppressed (stealth on).
  bool    get isStealthMode => _stealthMode;

  // ── Lazy streams (created once, reused) ───────────────────
  Stream<Peer>?   _peerStream;
  Stream<String>? _peerLostStream;
  late final Stream<Map> _peerRawStream = _peerCh
      .receiveBroadcastStream()
      .cast<Map>()
      .asBroadcastStream();  // fan-out to both found + lost
  Stream<RippleMessage>? _messageStream;

  // ══════════════════════════════════════════════════════════
  // METHOD CHANNEL CALLS  (Dart → Android)
  // ══════════════════════════════════════════════════════════

  /// Starts BLE advertising + scanning.
  Future<void> startScan(String nickname) async {
    _myNickname = nickname;
    await _method.invokeMethod<void>('startScan', {'nickname': nickname});
  }

  /// Stops BLE scanner + advertiser.
  Future<void> stopScan() async {
    await _method.invokeMethod<void>('stopScan');
  }

  /// Connects to [peerId] and performs ECDH key exchange.
  Future<bool> connectTo(String peerId) async {
    final result = await _method.invokeMethod<bool>(
      'connectTo',
      {'peerId': peerId},
    );
    return result ?? false;
  }

  /// Encrypts [text] and writes it to [peerId]'s GATT characteristic.
  Future<void> sendMessage(String peerId, String text) async {
    await _method.invokeMethod<void>('sendMessage', {
      'peerId': peerId,
      'text'  : text,
    });
  }

  /// Gracefully disconnects from [peerId].
  Future<void> disconnect(String peerId) async {
    await _method.invokeMethod<void>('disconnect', {'peerId': peerId});
  }

  /// Returns this device's BLE address (used as unique ID).
  Future<String> getMyDeviceId() async {
    final id = await _method.invokeMethod<String>('getMyDeviceId');
    _myDeviceId = id;
    return id ?? 'unknown';
  }

  // ──────────────────────────────────────────────────────────
  // STEALTH MODE
  //
  // Passes a boolean flag to Kotlin which stops/starts the
  // BLE Advertiser while leaving the Scanner untouched.
  //
  // Usage:
  //   await DropChannel.instance.setStealthMode(true);   // go dark
  //   await DropChannel.instance.setStealthMode(false);  // reappear
  // ──────────────────────────────────────────────────────────
  Future<void> setStealthMode(bool enabled) async {
    await _method.invokeMethod<void>('setStealthMode', {'enabled': enabled});
    _stealthMode = enabled;
  }

  // ──────────────────────────────────────────────────────────
  // DELETE MESSAGE  (called after 60-second fade completes)
  //
  // Tells the native layer to remove the message record from
  // the local SQLite / Room DB so it leaves no trace.
  // ──────────────────────────────────────────────────────────
  Future<void> deleteMessage(String messageId) async {
    await _method.invokeMethod<void>(
      'deleteMessage',
      {'messageId': messageId},
    );
  }

  // ══════════════════════════════════════════════════════════
  // EVENT CHANNEL STREAMS  (Android → Dart)
  // ══════════════════════════════════════════════════════════

  /// Stream of [Peer] objects as BLE discovers nearby devices.
  Stream<Peer> get peerStream {
    _peerStream ??= _peerRawStream
        .where((map) => map['lost'] != true)          // only "found" events
        .map((map) => Peer.fromMap(map))
        .handleError((e) {
      // ignore: avoid_print
      print('[DropChannel] peerStream error: $e');
    });
    return _peerStream!;
  }

  /// Stream of peer nicknames that have gone dark (stealth / out of range).
  /// RadarScreen listens to this to remove the dot from the radar.
  Stream<String> get peerLostStream {
    _peerLostStream ??= _peerRawStream
        .where((map) => map['lost'] == true)          // only "lost" tombstones
        .map((map) => map['name'] as String)
        .handleError((e) {
      // ignore: avoid_print
      print('[DropChannel] peerLostStream error: $e');
    });
    return _peerLostStream!;
  }

  /// Stream of decrypted [RippleMessage] objects as they arrive.
  /// The raw map from Android now includes "rssi" (int, dBm).
  Stream<RippleMessage> get messageStream {
    _messageStream ??= _msgCh
        .receiveBroadcastStream()
        .map((event) =>
        RippleMessage.fromMap(event as Map, _myDeviceId ?? ''))
        .handleError((e) {
      // ignore: avoid_print
      print('[DropChannel] messageStream error: $e');
    });
    return _messageStream!;
  }
}