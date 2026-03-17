/// A single chat message in Ripple.
class RippleMessage {
  final String id;
  final String fromId;
  final String fromName;
  final String text;
  final DateTime timestamp;
  final bool isMine;

  /// Signal strength (dBm) at the time the message was received.
  /// Typical range: -100 (far) to -40 (very close).
  /// Own outgoing messages use 0 (no meaningful RSSI).
  final int rssi;

  const RippleMessage({
    required this.id,
    required this.fromId,
    required this.fromName,
    required this.text,
    required this.timestamp,
    required this.isMine,
    this.rssi = 0,
  });

  factory RippleMessage.fromMap(Map<dynamic, dynamic> map, String myId) =>
      RippleMessage(
        id       : map['msgId']   as String,
        fromId   : map['fromId']  as String,
        fromName : map['fromName'] as String,
        text     : map['text']    as String,
        timestamp: DateTime.fromMillisecondsSinceEpoch(
          (map['ts'] as num).toInt(),
        ),
        isMine   : (map['fromId'] as String) == myId,
        // Defaults to 0 if Android hasn't been updated yet — safe fallback.
        rssi     : (map['rssi'] as num?)?.toInt() ?? 0,
      );
}