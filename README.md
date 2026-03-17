# Ripple 🌊

A peer-to-peer BLE chat app built in Flutter — inspired by [Bitchat by Jack Dorsey](https://github.com/permissionlesstech/bitchat). No servers. No internet. No accounts. Just two phones whispering to each other over Bluetooth.

## 🎯 What is Ripple?

Ever wanted to chat with someone nearby without touching the internet? That's Ripple. Instead of routing messages through a server, devices discover each other over Bluetooth Low Energy, exchange encrypted keys, and talk directly — completely offline.

This project demonstrates the same class of offline-first, peer-to-peer communication used in apps like Apple's AirDrop and the concept behind mesh networking tools like Meshtastic — built from scratch in Flutter with native Android BLE via Platform Channels.

## 🛠️ Tech Stack

- **Frontend**: Flutter (Dart) with custom `CustomPainter` radar UI
- **Native Layer**: Kotlin with Android BLE APIs (Advertiser + Scanner + GATT)
- **Bridge**: Flutter ↔ Android Platform Channels (`MethodChannel` + `EventChannel`)
- **Encryption**: ECDH Key Exchange for end-to-end encrypted messages
- **Architecture**: Clean separation — models, services, and UI layers

## ✨ Features

- **Radar UI**: Pulsing, animated radar that shows nearby devices by proximity (RSSI-mapped)
- **BLE Discovery**: Advertise your nickname and scan for nearby Ripple users simultaneously
- **E2E Encryption**: ECDH key exchange on every connection before any message is sent
- **Stealth Mode**: Stop advertising — go invisible while still receiving messages
- **Auto-Delete Messages**: Messages fade and delete after 60 seconds. No trace left behind
- **RSSI Proximity Mapping**: The closer the device, the nearer their dot on your radar
- **No Internet Required**: Works entirely over Bluetooth Low Energy
- **No Accounts**: Pick a nickname and go. That's it

## 📹 Demo

[![Ripple Demo](https://img.shields.io/badge/Watch%20Demo-Click%20Here-blue?style=for-the-badge)](https://drive.google.com/file/d/1LUip7Crtj8LtryXLxf8h09vFzpzlH4E4/view?usp=sharing)

## 🏗️ Architecture

```
┌────────────────┐     Platform Channel      ┌──────────────────┐
│  Flutter (Dart)│ ─────────────────────>    │  Kotlin (Android)│
│                │  MethodChannel calls       │                  │
│  RadarScreen   │  startScan / connectTo /   │  BleManager      │
│  ChatScreen    │  sendMessage / stealth     │  Advertiser      │
│  DropChannel   │ <─────────────────────     │  Scanner         │
│  (service)     │  EventChannel streams      │  GATT Server     │
└────────────────┘  peers / messages          └──────────────────┘
```

### What the Native Layer Controls

- **BLE Advertising**: Broadcasts your nickname so nearby devices can find you
- **BLE Scanning**: Continuously discovers other Ripple users within range
- **GATT Server/Client**: Handles actual data transfer between connected peers
- **ECDH Handshake**: Exchanges public keys on first connect
- **Message DB**: Stores messages locally in Room/SQLite (and deletes on command)

## 📂 Project Structure

```
ripple/
├── lib/
│   ├── models/
│   │   ├── peer.dart           # Peer model with RSSI proximity logic
│   │   └── message.dart        # RippleMessage model
│   ├── services/
│   │   └── drop_channel.dart   # Platform Channel service layer
│   └── screens/
│       ├── nickname_screen.dart # First launch — pick your name
│       ├── radar_screen.dart    # Main radar / discovery screen
│       ├── radar_painter.dart   # CustomPainter for radar + peer bubbles
│       └── chat_screen.dart     # 1-on-1 encrypted chat
└── android/
    └── app/src/main/
        ├── kotlin/com/example/ripple/
        │   ├── MainActivity.kt  # Platform Channel hub
        │   └── BleManager.kt    # All BLE logic lives here
        └── AndroidManifest.xml
```

## 🚀 Getting Started

### Prerequisites

- Flutter 3.24+
- Android device with BLE support (API 26+)
- Two physical Android devices to test (BLE doesn't work on emulators)

### Running the App

```bash
# Clone the repository
git clone https://github.com/YOUR_USERNAME/ripple.git
cd ripple

# Install Flutter dependencies
flutter pub get

# Run on a connected Android device
flutter run
```

> ⚠️ **Important**: You need two physical Android devices to test peer discovery and messaging. BLE scanning and advertising do not work on emulators.

### Permissions

The app will request the following on first launch:

| Permission | Reason |
|---|---|
| `BLUETOOTH_SCAN` | Discover nearby Ripple users |
| `BLUETOOTH_ADVERTISE` | Broadcast your nickname |
| `BLUETOOTH_CONNECT` | Connect to peers for messaging |
| `ACCESS_FINE_LOCATION` | Required by Android for BLE scanning |

## 🔐 How Encryption Works

```
Device A                          Device B
   │                                  │
   │── BLE Advertise (nickname) ──>   │
   │<─ BLE Advertise (nickname) ───   │
   │                                  │
   │──── GATT Connect ────────────>   │
   │<─── ECDH Public Key ──────────   │
   │──── ECDH Public Key ──────────>  │
   │  (shared secret derived)         │
   │                                  │
   │<──── Encrypted Message ───────   │
   │───── Encrypted Message ───────>  │
```

All messages are encrypted using a shared secret derived from ECDH before they ever leave the device. Even if someone intercepts the BLE packets, they can't read the content.

## 🕵️ Stealth Mode

When Stealth Mode is enabled:
- BLE **Advertiser stops** → you become invisible to nearby scanners
- BLE **Scanner keeps running** → you can still see and receive from others
- Your dot disappears from everyone else's radar within ~8 seconds

Toggle it back off to reappear.

## ⚠️ Scope & Limitations

This is a **proof-of-concept** inspired by Bitchat. A production system would need:

- **Mesh Routing**: Currently only supports direct 1-on-1 connections, not multi-hop relaying
- **iOS Support**: BLE Advertiser background behavior differs significantly on iOS
- **Key Persistence**: ECDH keys are currently session-only; re-keying happens on every connect
- **Group Chat**: No broadcast/group channel support yet
- **Battery Optimization**: Continuous BLE scanning has real battery costs at scale
- **MAC Rotation Handling**: Android rotates BLE MAC addresses; nickname is used as stable ID

## 📚 Resources

- [Bitchat by Jack Dorsey](https://github.com/permissionlesstech/bitchat) — the original inspiration
- [Android BLE Guide](https://developer.android.com/develop/connectivity/bluetooth/ble/ble-overview)
- [Flutter Platform Channels](https://docs.flutter.dev/platform-integration/platform-channels)

## 🤝 Contributing

This is a learning project, but contributions are welcome! Feel free to:
- Report bugs
- Add iOS support
- Implement mesh routing
- Improve encryption key management
- Enhance the radar UI

## 📄 License

MIT License — free to use for learning and experimentation.
