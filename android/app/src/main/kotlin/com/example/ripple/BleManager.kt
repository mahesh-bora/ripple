package com.example.ripple

import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.util.Log
import org.json.JSONObject
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PublicKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.X509EncodedKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.*
import java.util.concurrent.ConcurrentHashMap

@SuppressLint("MissingPermission")
class BleManager(private val context: Context) {

    companion object {
        private const val TAG = "Ripple.BleManager"

        // Use standard UUID format
        val SERVICE_UUID: UUID = UUID.fromString("6e400001-b5a3-f393-e0a9-e50e24dcca9e")
        val MSG_CHAR_UUID: UUID = UUID.fromString("6e400002-b5a3-f393-e0a9-e50e24dcca9e")
        val KEY_CHAR_UUID: UUID = UUID.fromString("6e400003-b5a3-f393-e0a9-e50e24dcca9e")

        // Reduced MTU size for better compatibility
        private const val MTU_SIZE = 256
    }

    private val bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
    private val bluetoothAdapter: BluetoothAdapter? = bluetoothManager.adapter

    // ── ECDH key material for this session ────────────────────────
    // We generate a fresh EC key pair on each startDiscovery() call.
    // The public key is served via KEY_CHAR_UUID so peers can read it.
    // Once we have a peer's public key we derive a shared AES-256-GCM
    // session key with ECDH and cache it in sessionKeys[peerMac].
    private val secureRandom = SecureRandom()
    private var myKeyPair = generateEcKeyPair()
    // peerMac → AES-256 session key (derived via ECDH)
    private val sessionKeys = ConcurrentHashMap<String, SecretKeySpec>()
    // peerMac → their raw X.509 public key bytes (stored until ECDH done)
    private val pendingPeerKeys = ConcurrentHashMap<String, ByteArray>()

    private var scanner: BluetoothLeScanner? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var gattServer: BluetoothGattServer? = null

    // Thread-safe maps
    private val gattClients = ConcurrentHashMap<String, BluetoothGatt>()
    private val serverDevices = ConcurrentHashMap<String, BluetoothDevice>()
    private val lastReportedRssi = ConcurrentHashMap<String, Int>()
    private val pendingConnections = ConcurrentHashMap<String, BluetoothGatt>()

    // Store discovered devices
    private val discoveredDevices = ConcurrentHashMap<String, BluetoothDevice>()

    // ── MAC-randomisation dedup ───────────────────────────────
    // Android can rotate a device's BLE MAC address, making the
    // same physical peer appear under several different addresses.
    // We treat the nickname (from service-data payload) as the
    // stable identity and suppress duplicate emissions.
    //   nameToMac  : nickname → most-recently-seen MAC address
    //   macToName  : MAC      → nickname (reverse lookup)
    private val nameToMac = ConcurrentHashMap<String, String>()
    private val macToName = ConcurrentHashMap<String, String>()

    var onPeerFound: ((id: String, name: String, rssi: Int) -> Unit)? = null
    var onMessageReceived: ((fromId: String, fromName: String, text: String, rssi: Int) -> Unit)? = null
    var onConnected: ((peerId: String, success: Boolean) -> Unit)? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var myNickname = "Ripple User"

    // ── Public API ────────────────────────────────────────────

    fun startDiscovery(nickname: String) {
        myNickname = nickname
        // Fresh ECDH key pair for this session
        myKeyPair = generateEcKeyPair()
        sessionKeys.clear()
        pendingPeerKeys.clear()
        startGattServer()
        // Small delay to ensure server is ready
        mainHandler.postDelayed({
            startAdvertising(nickname)
            startScanning()
        }, 500)
        Log.d(TAG, "Discovery started as '$nickname'")
    }

    fun stopDiscovery() {
        try {
            scanner?.stopScan(scanCallback)
            advertiser?.stopAdvertising(advertiseCallback)
            gattServer?.close()
            gattClients.values.forEach {
                try {
                    it.disconnect()
                    it.close()
                } catch (e: Exception) {
                    Log.e(TAG, "Error closing client: $e")
                }
            }
            gattClients.clear()
            pendingConnections.clear()
            lastReportedRssi.clear()
            serverDevices.clear()
            discoveredDevices.clear()
            nameToMac.clear()
            macToName.clear()
            sessionKeys.clear()
            pendingPeerKeys.clear()
        } catch (e: Exception) {
            Log.e(TAG, "Error stopping discovery: $e")
        }
        Log.d(TAG, "Discovery stopped")
    }

    fun connectTo(peerId: String) {
        // Check if already connected
        if (gattClients.containsKey(peerId)) {
            Log.d(TAG, "Already connected to $peerId")
            mainHandler.post { onConnected?.invoke(peerId, true) }
            return
        }

        // Check if connection is pending
        if (pendingConnections.containsKey(peerId)) {
            Log.d(TAG, "Connection already pending to $peerId")
            return
        }

        // Try to get device from discovered devices first
        var device = discoveredDevices[peerId]
        if (device == null) {
            device = bluetoothAdapter?.getRemoteDevice(peerId)
        }

        if (device == null) {
            Log.e(TAG, "Device not found: $peerId")
            mainHandler.post { onConnected?.invoke(peerId, false) }
            return
        }

        Log.d(TAG, "Connecting to $peerId")

        try {
            val gatt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                device.connectGatt(context, false, gattClientCallback, BluetoothDevice.TRANSPORT_LE)
            } else {
                device.connectGatt(context, false, gattClientCallback)
            }
            pendingConnections[peerId] = gatt
        } catch (e: Exception) {
            Log.e(TAG, "Failed to connect to $peerId: $e")
            mainHandler.post { onConnected?.invoke(peerId, false) }
        }
    }

    fun sendMessage(peerId: String, text: String) {
        val gatt = gattClients[peerId]
        if (gatt == null) {
            Log.e(TAG, "sendMessage: no outgoing GATT connection to $peerId")
            return
        }

        try {
            val service = gatt.getService(SERVICE_UUID)
            if (service == null) {
                Log.e(TAG, "sendMessage: Service not found for $peerId")
                return
            }

            val char = service.getCharacteristic(MSG_CHAR_UUID)
            if (char == null) {
                Log.e(TAG, "sendMessage: MSG_CHAR not found for $peerId")
                return
            }

            val payload = buildPayload(text, peerId)

            // Set write type
            char.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT

            // For Android 9+ (API 28+)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) { // API 33+
                gatt.writeCharacteristic(char, payload, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
            }
            else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) { // API 26-32
                @Suppress("DEPRECATION")
                gatt.writeCharacteristic(char, payload, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
            }
            else {
                // For older Android versions
                @Suppress("DEPRECATION")
                char.value = payload
                @Suppress("DEPRECATION")
                gatt.writeCharacteristic(char)
            }

            Log.d(TAG, "Message sent to $peerId: '$text' (${payload.size} bytes)")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to send message to $peerId: $e")
        }
    }

    fun disconnect(peerId: String) {
        try {
            gattClients[peerId]?.let { gatt ->
                gatt.disconnect()
                gatt.close()
            }
            gattClients.remove(peerId)
            pendingConnections.remove(peerId)
        } catch (e: Exception) {
            Log.e(TAG, "Error disconnecting $peerId: $e")
        }
    }

    fun getMyDeviceId(): String = bluetoothAdapter?.address ?: "02:00:00:00:00:00"

    // ── GATT Server ─────────────────────────────────────────────

    private fun startGattServer() {
        try {
            gattServer = bluetoothManager.openGattServer(context, gattServerCallback)

            val service = BluetoothGattService(
                SERVICE_UUID,
                BluetoothGattService.SERVICE_TYPE_PRIMARY
            )

            // MSG characteristic: write-only (with write request for better reliability)
            val msgChar = BluetoothGattCharacteristic(
                MSG_CHAR_UUID,
                BluetoothGattCharacteristic.PROPERTY_WRITE,
                BluetoothGattCharacteristic.PERMISSION_WRITE
            )
            service.addCharacteristic(msgChar)

            // KEY characteristic: read+write
            val keyChar = BluetoothGattCharacteristic(
                KEY_CHAR_UUID,
                BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_WRITE,
                BluetoothGattCharacteristic.PERMISSION_READ or BluetoothGattCharacteristic.PERMISSION_WRITE
            )
            service.addCharacteristic(keyChar)

            gattServer?.addService(service)
            Log.d(TAG, "GATT server started")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start GATT server: $e")
        }
    }

    private val gattServerCallback = object : BluetoothGattServerCallback() {

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> {
                    Log.d(TAG, "Server: ${device.address} connected")
                    serverDevices[device.address] = device
                }
                BluetoothProfile.STATE_DISCONNECTED -> {
                    Log.d(TAG, "Server: ${device.address} disconnected")
                    serverDevices.remove(device.address)
                }
            }
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?
        ) {
            // Always send response first
            if (responseNeeded) {
                try {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                } catch (e: Exception) {
                    Log.e(TAG, "Failed to send response: $e")
                }
            }

            // Process the value
            val bytes = value
            if (bytes == null || bytes.isEmpty()) {
                Log.w(TAG, "Empty write request from ${device.address}")
                return
            }

            when (characteristic.uuid) {
                MSG_CHAR_UUID -> {
                    val parsed = parsePayload(bytes, device.address)
                    Log.d(TAG, "📨 Received message from ${device.address}: '${parsed.text}'")
                    val rssi = lastReportedRssi[device.address] ?: -100
                    mainHandler.post {
                        onMessageReceived?.invoke(device.address, parsed.fromName, parsed.text, rssi)
                    }
                }
                KEY_CHAR_UUID -> {
                    Log.d(TAG, "Received public key from ${device.address} (${bytes.size} bytes)")
                    deriveSessionKey(device.address, bytes)
                }
                else -> Log.w(TAG, "Write to unknown UUID: ${characteristic.uuid}")
            }
        }

        override fun onCharacteristicReadRequest(
            device: BluetoothDevice,
            requestId: Int,
            offset: Int,
            characteristic: BluetoothGattCharacteristic
        ) {
            try {
                if (characteristic.uuid == KEY_CHAR_UUID) {
                    gattServer?.sendResponse(
                        device, requestId, BluetoothGatt.GATT_SUCCESS, offset, getMyPublicKey()
                    )
                } else {
                    gattServer?.sendResponse(
                        device, requestId, BluetoothGatt.GATT_READ_NOT_PERMITTED, 0, null
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error handling read request: $e")
            }
        }
    }

    // ── GATT Client ────────────────────────────────────────────────

    private val gattClientCallback = object : BluetoothGattCallback() {

        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            val peerId = gatt.device.address

            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> {
                    Log.d(TAG, "Client: connected to $peerId")
                    // Request MTU first, then discover services
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                        gatt.requestMtu(MTU_SIZE)
                    } else {
                        gatt.discoverServices()
                    }
                }
                BluetoothProfile.STATE_DISCONNECTED -> {
                    Log.d(TAG, "Client: disconnected from $peerId")
                    pendingConnections.remove(peerId)
                    gattClients.remove(peerId)
                    mainHandler.post { onConnected?.invoke(peerId, false) }
                    try {
                        gatt.close()
                    } catch (e: Exception) {
                        Log.e(TAG, "Error closing gatt: $e")
                    }
                }
            }
        }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            Log.d(TAG, "MTU changed to $mtu for ${gatt.device.address}")
            // Always discover services, even if MTU change failed
            gatt.discoverServices()
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val peerId = gatt.device.address
            pendingConnections.remove(peerId)

            if (status == BluetoothGatt.GATT_SUCCESS) {
                val service = gatt.getService(SERVICE_UUID)
                if (service != null) {
                    gattClients[peerId] = gatt
                    Log.d(TAG, "✅ Services discovered for $peerId")

                    // ── Key exchange: read peer's public key ──────────
                    // Step 1: read their KEY_CHAR so we can do ECDH.
                    // onCharacteristicRead will complete the handshake and
                    // then fire onConnected once the session key is derived.
                    val keyChar = service.getCharacteristic(KEY_CHAR_UUID)
                    if (keyChar != null) {
                        try {
                            gatt.readCharacteristic(keyChar)
                            // onConnected fires after key exchange completes
                            return
                        } catch (e: Exception) {
                            Log.e(TAG, "Failed to read key char: $e")
                        }
                    }

                    // Enable notifications if needed (for future use)
                    val msgChar = service.getCharacteristic(MSG_CHAR_UUID)
                    if (msgChar != null) {
                        try {
                            gatt.setCharacteristicNotification(msgChar, true)
                        } catch (e: Exception) {
                            Log.e(TAG, "Failed to enable notification: $e")
                        }
                    }

                    mainHandler.post { onConnected?.invoke(peerId, true) }
                } else {
                    Log.e(TAG, "Service not found for $peerId")
                    mainHandler.post { onConnected?.invoke(peerId, false) }
                    gatt.disconnect()
                }
            } else {
                Log.e(TAG, "Service discovery failed for $peerId: $status")
                mainHandler.post { onConnected?.invoke(peerId, false) }
                gatt.disconnect()
            }
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int
        ) {
            val peerId = gatt.device.address
            val success = status == BluetoothGatt.GATT_SUCCESS
            Log.d(TAG, "Write to $peerId: ${if (success) "✅ Success" else "❌ Failed ($status)"}")

            // If this was our KEY_CHAR write, key exchange is complete → notify connected
            if (characteristic.uuid == KEY_CHAR_UUID && success) {
                Log.d(TAG, "🔑 Key exchange complete with $peerId")
                mainHandler.post { onConnected?.invoke(peerId, true) }
            }
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int
        ) {
            val peerId = gatt.device.address
            Log.d(TAG, "Read from $peerId: status=$status uuid=${characteristic.uuid}")

            if (characteristic.uuid == KEY_CHAR_UUID && status == BluetoothGatt.GATT_SUCCESS) {
                val peerKeyBytes = characteristic.value
                if (peerKeyBytes != null && peerKeyBytes.isNotEmpty()) {
                    // Derive shared session key via ECDH
                    val derived = deriveSessionKey(peerId, peerKeyBytes)
                    if (derived) {
                        // Step 2: write our own public key to the peer so they
                        // can also derive the shared secret from their side.
                        val service = gatt.getService(SERVICE_UUID)
                        val keyChar = service?.getCharacteristic(KEY_CHAR_UUID)
                        if (keyChar != null) {
                            val myPubKeyBytes = myKeyPair.public.encoded
                            keyChar.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                gatt.writeCharacteristic(keyChar, myPubKeyBytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
                            } else {
                                @Suppress("DEPRECATION")
                                keyChar.value = myPubKeyBytes
                                @Suppress("DEPRECATION")
                                gatt.writeCharacteristic(keyChar)
                            }
                            // onConnected fires in onCharacteristicWrite above
                            return
                        }
                    }
                }
                // Fallback: no encryption possible, still connect
                Log.w(TAG, "Key exchange failed for $peerId — connecting without encryption")
                mainHandler.post { onConnected?.invoke(peerId, true) }
            }
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int
        ) {
            Log.d(TAG, "Descriptor write: ${gatt.device.address}, status=$status")
        }
    }

    // ── Advertising ───────────────────────────────────────────

    private fun startAdvertising(nickname: String) {
        try {
            advertiser = bluetoothAdapter?.bluetoothLeAdvertiser
            if (advertiser == null) {
                Log.e(TAG, "BLE advertising not supported")
                return
            }

            val settings = AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                .setConnectable(true)
                .setTimeout(0)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
                .build()

            val nameBytes = nickname.toByteArray(Charsets.UTF_8).take(20).toByteArray()

            val data = AdvertiseData.Builder()
                .addServiceUuid(ParcelUuid(SERVICE_UUID))
                .setIncludeDeviceName(false)
                .build()

            val scanResponse = AdvertiseData.Builder()
                .addServiceData(ParcelUuid(SERVICE_UUID), nameBytes)
                .build()

            advertiser?.startAdvertising(settings, data, scanResponse, advertiseCallback)
            Log.d(TAG, "Advertising started")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start advertising: $e")
        }
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settings: AdvertiseSettings) {
            Log.d(TAG, "✅ Advertising started successfully")
        }
        override fun onStartFailure(errorCode: Int) {
            Log.e(TAG, "❌ Advertising failed: $errorCode")
        }
    }

    // ── Scanning ──────────────────────────────────────────────

    private fun startScanning() {
        try {
            scanner = bluetoothAdapter?.bluetoothLeScanner
            if (scanner == null) {
                Log.e(TAG, "BLE scanner not available")
                return
            }

            val filter = ScanFilter.Builder()
                .setServiceUuid(ParcelUuid(SERVICE_UUID))
                .build()

            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .setCallbackType(ScanSettings.CALLBACK_TYPE_ALL_MATCHES)
                .setMatchMode(ScanSettings.MATCH_MODE_AGGRESSIVE)
                .build()

            scanner?.startScan(listOf(filter), settings, scanCallback)
            Log.d(TAG, "Scanning started")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start scanning: $e")
        }
    }

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val mac = result.device.address

            // Skip our own device
            if (mac == getMyDeviceId()) return

            val nameBytes = result.scanRecord?.getServiceData(ParcelUuid(SERVICE_UUID))
            val name = if (nameBytes != null && nameBytes.isNotEmpty()) {
                String(nameBytes, Charsets.UTF_8).trim()
            } else {
                result.device.name?.trim() ?: "Unknown"
            }

            // ── MAC-randomisation dedup ───────────────────
            // If we already know this nickname under a different
            // MAC, update our address book but do NOT emit a new
            // peer — it's the same physical device.
            val knownMac = nameToMac[name]
            if (knownMac != null && knownMac != mac) {
                // MAC rotated: remap without emitting a duplicate
                Log.d(TAG, "MAC rotated for '$name': $knownMac → $mac")
                discoveredDevices.remove(knownMac)
                lastReportedRssi.remove(knownMac)
                macToName.remove(knownMac)
            }

            // Update address book
            nameToMac[name] = mac
            macToName[mac]  = name
            discoveredDevices[mac] = result.device

            // ── RSSI throttle (per stable name, not per MAC) ─
            val prevRssi = lastReportedRssi[name]
            if (prevRssi != null && Math.abs(result.rssi - prevRssi) <= 5) return

            lastReportedRssi[name] = result.rssi
            Log.d(TAG, "Found: $name ($mac) RSSI=${result.rssi}")

            mainHandler.post {
                // Emit the current MAC as the id so connectTo() works,
                // but Flutter keys peers by name so no duplicate appears.
                onPeerFound?.invoke(mac, name, result.rssi)
            }
        }

        override fun onScanFailed(errorCode: Int) {
            Log.e(TAG, "Scan failed: $errorCode")
        }
    }

    // ── Message payload ──────────────────────────

    data class ParsedMessage(val fromName: String, val text: String)

    /**
     * Build the BLE payload for [text].
     * If a session key has been established for [peerId] the JSON is
     * AES-256-GCM encrypted and wrapped as:
     *   { "enc": "<base64(iv+ciphertext)>" }
     * Otherwise (no key yet — shouldn't normally happen post-handshake)
     * it falls back to plain JSON so the message is never silently lost.
     */
    private fun buildPayload(text: String, peerId: String? = null): ByteArray {
        return try {
            val safeName = myNickname.replace("\"", "\\\"").replace("\n", " ")
            val safeText = text.replace("\"", "\\\"").replace("\n", " ")
            val plainJson = """{"name":"$safeName","text":"$safeText","time":${System.currentTimeMillis()}}"""
            val plainBytes = plainJson.toByteArray(Charsets.UTF_8)

            val key = peerId?.let { sessionKeys[it] }
            if (key != null) {
                val encrypted = aesGcmEncrypt(key, plainBytes)
                val b64 = android.util.Base64.encodeToString(encrypted, android.util.Base64.NO_WRAP)
                """{"enc":"$b64"}""".toByteArray(Charsets.UTF_8)
                    .also { Log.d(TAG, "📤 Encrypted ${plainBytes.size}B → ${it.size}B for $peerId") }
            } else {
                Log.w(TAG, "⚠️ No session key for $peerId — sending plaintext")
                plainBytes
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error building payload: $e")
            text.toByteArray(Charsets.UTF_8)
        }
    }

    /**
     * Parse (and decrypt if needed) an incoming BLE payload.
     * Detects the { "enc": "..." } wrapper and decrypts with the
     * session key for [senderMac], falling back to plain parse if
     * the key is missing or decryption fails.
     */
    private fun parsePayload(bytes: ByteArray, senderMac: String = ""): ParsedMessage {
        return try {
            val raw = String(bytes, Charsets.UTF_8)
            val outer = JSONObject(raw)

            val plainJson: String = if (outer.has("enc")) {
                // Encrypted message — decrypt with the session key
                val key = sessionKeys[senderMac]
                if (key == null) {
                    Log.w(TAG, "No session key for $senderMac — cannot decrypt")
                    return ParsedMessage("Unknown", "<encrypted>")
                }
                val cipherData = android.util.Base64.decode(outer.getString("enc"), android.util.Base64.NO_WRAP)
                String(aesGcmDecrypt(key, cipherData), Charsets.UTF_8)
                    .also { Log.d(TAG, "🔓 Decrypted message from $senderMac") }
            } else {
                raw
            }

            val json = JSONObject(plainJson)
            ParsedMessage(
                fromName = json.optString("name", "Unknown"),
                text = json.optString("text", plainJson)
            )
        } catch (e: Exception) {
            Log.e(TAG, "Parse/decrypt failed from $senderMac: ${e.message}")
            ParsedMessage("Unknown", String(bytes, Charsets.UTF_8))
        }
    }

    // ── Real public key (X.509 DER-encoded EC key) ───────────────
    private fun getMyPublicKey(): ByteArray = myKeyPair.public.encoded

    // ── Crypto helpers ────────────────────────────────────────────

    /**
     * Generate a fresh ECDH key pair using the P-256 curve.
     * Android's BouncyCastle-backed JCA supports this on all API levels.
     */
    private fun generateEcKeyPair(): java.security.KeyPair {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"), secureRandom)
        return kpg.generateKeyPair()
    }

    /**
     * Derive a 256-bit AES session key from our private key + peer's public key
     * using ECDH, then SHA-256 the raw secret to get a uniform key.
     * Returns true on success.
     */
    private fun deriveSessionKey(peerMac: String, peerPublicKeyBytes: ByteArray): Boolean {
        return try {
            val peerPublicKey: PublicKey = KeyFactory.getInstance("EC")
                .generatePublic(X509EncodedKeySpec(peerPublicKeyBytes))

            val ka = KeyAgreement.getInstance("ECDH")
            ka.init(myKeyPair.private)
            ka.doPhase(peerPublicKey, true)
            val rawSecret: ByteArray = ka.generateSecret()

            // Hash to get a uniform 256-bit AES key
            val keyBytes = MessageDigest.getInstance("SHA-256").digest(rawSecret)
            sessionKeys[peerMac] = SecretKeySpec(keyBytes, "AES")
            Log.d(TAG, "🔑 Session key derived for $peerMac")
            true
        } catch (e: Exception) {
            Log.e(TAG, "ECDH failed for $peerMac: $e")
            false
        }
    }

    /**
     * Encrypt plaintext with AES-256-GCM.
     * Output format: [12-byte IV][ciphertext+16-byte tag]
     */
    private fun aesGcmEncrypt(key: SecretKeySpec, plaintext: ByteArray): ByteArray {
        val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, iv))
        val ciphertext = cipher.doFinal(plaintext)
        return iv + ciphertext          // prepend IV for receiver
    }

    /**
     * Decrypt AES-256-GCM ciphertext.
     * Expects input format: [12-byte IV][ciphertext+16-byte tag]
     */
    private fun aesGcmDecrypt(key: SecretKeySpec, data: ByteArray): ByteArray {
        require(data.size > 12) { "Ciphertext too short" }
        val iv         = data.copyOfRange(0, 12)
        val ciphertext = data.copyOfRange(12, data.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
        return cipher.doFinal(ciphertext)
    }

    // ── Stealth Mode ──────────────────────────────────────────
    // Called by MainActivity when Dart sends setStealthMode().

    /** Stop advertising only — scanner keeps running. */
    fun stopAdvertising() {
        try {
            advertiser?.stopAdvertising(advertiseCallback)
            Log.d(TAG, "Advertising stopped (stealth on)")
        } catch (e: Exception) {
            Log.e(TAG, "stopAdvertising error: $e")
        }
    }

    /** Restart advertising — become discoverable again. */
    fun startAdvertising() {
        startAdvertising(myNickname)
    }

    // ── Delete message from local store ───────────────────────
    // Ripple currently keeps messages in memory only, so this
    // is a no-op until a persistence layer is added.
    // If you add Room/SQLite later, call messageDao.deleteById()
    // inside a coroutine here.
    fun deleteMessage(messageId: String) {
        Log.d(TAG, "deleteMessage: $messageId (no-op — in-memory only)")
    }
}