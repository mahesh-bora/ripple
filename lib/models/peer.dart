/// Represents a discovered BLE peer running Ripple.
class Peer {
  final String id;          // BLE MAC address
  final String nickname;    // e.g. "Arjun's Pixel"
  final int rssi;           // signal strength: -40 (close) to -90 (far)
  final String? publicKey;  // base64 ECDH public key (set after connect)
  final bool isConnected;

  const Peer({
    required this.id,
    required this.nickname,
    required this.rssi,
    this.publicKey,
    this.isConnected = false,
  });

  Peer copyWith({
    String? nickname,
    int? rssi,
    String? publicKey,
    bool? isConnected,
  }) =>
      Peer(
        id: id,
        nickname: nickname ?? this.nickname,
        rssi: rssi ?? this.rssi,
        publicKey: publicKey ?? this.publicKey,
        isConnected: isConnected ?? this.isConnected,
      );

  /// Maps RSSI to a 0.0–1.0 proximity value (1.0 = closest).
  /// Used to position the bubble on the radar.
  double get proximity {
    const minRssi = -90.0;
    const maxRssi = -40.0;
    return ((rssi - minRssi) / (maxRssi - minRssi)).clamp(0.0, 1.0);
  }

  factory Peer.fromMap(Map<dynamic, dynamic> map) => Peer(
    id: map['id'] as String,
    nickname: map['name'] as String,
    rssi: (map['rssi'] as num).toInt(),
    publicKey: map['publicKey'] as String?,
  );

  @override
  String toString() => 'Peer($nickname, rssi=$rssi)';
}