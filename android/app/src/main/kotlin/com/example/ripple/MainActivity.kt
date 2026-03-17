package com.example.ripple

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

// ─────────────────────────────────────────────────────────────
// MainActivity — the Platform Channel hub for Ripple.
//
// NEW FEATURES:
//
//   1. setStealthMode(enabled: Boolean)
//      When enabled=true  → stops BLE Advertiser only.
//                            Scanner stays running so we can
//                            still receive messages invisibly.
//      When enabled=false → restarts BLE Advertiser so we
//                            become discoverable again.
//
//   2. deleteMessage(messageId: String)
//      Delegates to BleManager which removes the row from the
//      local Room/SQLite DB. Called by Flutter after the
//      60-second fade animation completes.
//
//   3. RSSI forwarded in message events
//      onMessageReceived now receives an rssi: Int parameter.
//      It is included in the map sent to Dart so Flutter can
//      use it to tint message bubbles brighter when close.
//
// Channel names (must match drop_channel.dart exactly):
//   METHOD  → "com.example.ripple/drop"
//   EVENT 1 → "com.example.ripple/peers"
//   EVENT 2 → "com.example.ripple/messages"
// ─────────────────────────────────────────────────────────────
class MainActivity : FlutterActivity() {

    // ── Channel name constants ─────────────────────────────
    private val METHOD_CHANNEL = "com.example.ripple/drop"
    private val PEER_EVENT_CH  = "com.example.ripple/peers"
    private val MSG_EVENT_CH   = "com.example.ripple/messages"

    // ── Core manager ───────────────────────────────────────
    private lateinit var bleManager: BleManager

    // ── EventChannel sinks ─────────────────────────────────
    private var peerSink: EventChannel.EventSink? = null
    private var msgSink:  EventChannel.EventSink? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    // ══════════════════════════════════════════════════════
    // Flutter Engine Setup
    // ══════════════════════════════════════════════════════

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        bleManager = BleManager(this)
        wireBleBallbacks()

        registerMethodChannel(flutterEngine)
        registerPeerEventChannel(flutterEngine)
        registerMessageEventChannel(flutterEngine)

        requestBlePermissions()
    }

    // ══════════════════════════════════════════════════════
    // METHOD CHANNEL — Dart → Android
    // ══════════════════════════════════════════════════════

    private fun registerMethodChannel(engine: FlutterEngine) {
        MethodChannel(
            engine.dartExecutor.binaryMessenger,
            METHOD_CHANNEL,
        ).setMethodCallHandler { call, result ->

            when (call.method) {

                // ── Start BLE scan + advertise ─────────────
                "startScan" -> {
                    val nickname = call.argument<String>("nickname") ?: "Ripple User"
                    bleManager.startDiscovery(nickname)
                    result.success(null)
                }

                // ── Stop BLE ──────────────────────────────
                "stopScan" -> {
                    bleManager.stopDiscovery()
                    result.success(null)
                }

                // ── Connect to a peer ─────────────────────
                "connectTo" -> {
                    val peerId = call.argument<String>("peerId")
                    if (peerId == null) {
                        result.error("INVALID_ARGS", "peerId is required", null)
                        return@setMethodCallHandler
                    }
                    pendingConnectResults[peerId] = result
                    bleManager.connectTo(peerId)
                }

                // ── Send encrypted message ─────────────────
                "sendMessage" -> {
                    val peerId = call.argument<String>("peerId")
                    val text   = call.argument<String>("text")
                    if (peerId == null || text == null) {
                        result.error("INVALID_ARGS", "peerId and text required", null)
                        return@setMethodCallHandler
                    }
                    bleManager.sendMessage(peerId, text)
                    result.success(null)
                }

                // ── Disconnect ────────────────────────────
                "disconnect" -> {
                    val peerId = call.argument<String>("peerId") ?: ""
                    bleManager.disconnect(peerId)
                    result.success(null)
                }

                // ── Get this device's BLE ID ───────────────
                "getMyDeviceId" -> {
                    result.success(bleManager.getMyDeviceId())
                }

                // ── STEALTH MODE ──────────────────────────
                // When enabled=true:
                //   • bleManager.stopAdvertising() — we go dark (invisible)
                //   • Scanner remains active so incoming messages still arrive
                // When enabled=false:
                //   • bleManager.startAdvertising() — we reappear
                "setStealthMode" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled) {
                        // Stop advertising so nobody can see us
                        bleManager.stopAdvertising()
                    } else {
                        // Resume advertising — become discoverable again
                        bleManager.startAdvertising()
                    }
                    result.success(null)
                }

                // ── DELETE MESSAGE ────────────────────────
                // Called by Flutter when the 60-second fade
                // animation reaches 0; removes the record from
                // the local Room/SQLite database permanently.
                "deleteMessage" -> {
                    val messageId = call.argument<String>("messageId")
                    if (messageId == null) {
                        result.error("INVALID_ARGS", "messageId is required", null)
                        return@setMethodCallHandler
                    }
                    bleManager.deleteMessage(messageId)
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    // Holds pending connectTo() results until BLE callback fires
    private val pendingConnectResults = mutableMapOf<String, MethodChannel.Result>()

    // ══════════════════════════════════════════════════════
    // EVENT CHANNEL 1 — Peer discovery (Android → Dart)
    // ══════════════════════════════════════════════════════

    private fun registerPeerEventChannel(engine: FlutterEngine) {
        EventChannel(
            engine.dartExecutor.binaryMessenger,
            PEER_EVENT_CH,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                peerSink = sink
            }
            override fun onCancel(args: Any?) {
                peerSink = null
            }
        })
    }

    // ══════════════════════════════════════════════════════
    // EVENT CHANNEL 2 — Incoming messages (Android → Dart)
    // ══════════════════════════════════════════════════════

    private fun registerMessageEventChannel(engine: FlutterEngine) {
        EventChannel(
            engine.dartExecutor.binaryMessenger,
            MSG_EVENT_CH,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                msgSink = sink
            }
            override fun onCancel(args: Any?) {
                msgSink = null
            }
        })
    }

    // ══════════════════════════════════════════════════════
    // BleManager → EventChannel wiring
    // ══════════════════════════════════════════════════════

    private fun wireBleBallbacks() {

        // ── New peer found ─────────────────────────────────
        bleManager.onPeerFound = { id, name, rssi ->
            mainHandler.post {
                peerSink?.success(
                    mapOf(
                        "id"   to id,
                        "name" to name,
                        "rssi" to rssi,
                    )
                )
            }
        }

        // ── Message received ───────────────────────────────
        // onMessageReceived signature now includes rssi (Int, dBm)
        // so Flutter can use it for RSSI-based bubble brightness.
        // BleManager must be updated to provide the rssi value;
        // it can be retrieved from the last known scan result for
        // that peer's address (bleManager.lastRssiFor(fromId)).
        bleManager.onMessageReceived = { fromId, fromName, text, rssi ->
            mainHandler.post {
                msgSink?.success(
                    mapOf(
                        "msgId"    to System.currentTimeMillis().toString(),
                        "fromId"   to fromId,
                        "fromName" to fromName,
                        "text"     to text,
                        "ts"       to System.currentTimeMillis(),
                        // NEW: signal strength at time of receipt (dBm).
                        // Flutter maps this to bubble brightness.
                        "rssi"     to rssi,
                    )
                )
            }
        }

        // ── Connection result ──────────────────────────────
        bleManager.onConnected = { peerId, success ->
            mainHandler.post {
                val pending = pendingConnectResults.remove(peerId)
                pending?.success(success)
            }
        }
    }

    // ══════════════════════════════════════════════════════
    // BLE Permissions (Android 12+ requires runtime grants)
    // ══════════════════════════════════════════════════════

    private fun requestBlePermissions() {
        val needed = mutableListOf<String>()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (!hasPermission(Manifest.permission.BLUETOOTH_SCAN))
                needed += Manifest.permission.BLUETOOTH_SCAN
            if (!hasPermission(Manifest.permission.BLUETOOTH_ADVERTISE))
                needed += Manifest.permission.BLUETOOTH_ADVERTISE
            if (!hasPermission(Manifest.permission.BLUETOOTH_CONNECT))
                needed += Manifest.permission.BLUETOOTH_CONNECT
        }

        if (!hasPermission(Manifest.permission.ACCESS_FINE_LOCATION))
            needed += Manifest.permission.ACCESS_FINE_LOCATION

        if (needed.isNotEmpty()) {
            ActivityCompat.requestPermissions(this, needed.toTypedArray(), 100)
        } else {
            ensureBluetoothEnabled()
        }
    }

    private fun hasPermission(perm: String) =
        ActivityCompat.checkSelfPermission(this, perm) ==
                PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 100) ensureBluetoothEnabled()
    }

    private fun ensureBluetoothEnabled() {
        val adapter = BluetoothAdapter.getDefaultAdapter()
        if (adapter?.isEnabled == false) {
            startActivityForResult(
                Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), 101,
            )
        }
    }
}