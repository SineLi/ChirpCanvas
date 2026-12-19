package com.chirpcanvas.chirpcanvas

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.SecureRandom
import java.util.UUID

@SuppressLint("MissingPermission") // Radio operations follow the platform permission check in handle().
@Suppress("DEPRECATION") // The lower Android APIs use the old value/write callbacks.
internal class AndroidBleBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger
) : EventChannel.StreamHandler {
    private val handler = Handler(Looper.getMainLooper())
    private val methods = MethodChannel(messenger, "chirpcanvas/android_ble")
    private val eventChannel = EventChannel(messenger, "chirpcanvas/android_ble_events")
    private var events: EventChannel.EventSink? = null
    private var permissionContinuation: Pair<MethodCall, MethodChannel.Result>? = null
    private var pending: MethodChannel.Result? = null
    private var deadline: Runnable? = null
    private var scan: Pair<BluetoothLeScanner, ScanCallback>? = null
    private var finishDiscovery: (() -> Unit)? = null
    private var gatt: BluetoothGatt? = null
    private var output: BluetoothGattCharacteristic? = null
    private var input: BluetoothGattCharacteristic? = null
    private var ready = false
    private var linkId = 0
    private var writeBytes: ByteArray? = null
    private var writeOffset = 0
    private val ownerFile = AtomicFile(File(activity.noBackupFilesDir, "ble_owner"))
    private val addressFile = AtomicFile(File(activity.noBackupFilesDir, "ble_address"))

    init {
        methods.setMethodCallHandler(::handle)
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "owner" -> result.success(owner())
                "boundAddress" -> result.success(read(addressFile)?.toString(Charsets.US_ASCII))
                "rememberAddress" -> {
                    val address = call.arguments as? String
                    if (!BluetoothAdapter.checkBluetoothAddress(address)) {
                        result.error("badAddress", null, null)
                    } else {
                        write(addressFile, requireNotNull(address).toByteArray(Charsets.US_ASCII))
                        result.success(null)
                    }
                }
                "disconnect" -> {
                    failLink("disconnected")
                    result.success(null)
                }
                "scan", "connect", "restoreConnection", "write" -> {
                    // A pairing sheet can restart passive discovery while the
                    // already-bound link is sending the first configuration.
                    // Give GATT operations priority over that device list.
                    if (call.method != "scan") finishDiscovery?.invoke()
                    if (pending != null || permissionContinuation != null) {
                        result.error("busy", null, null)
                        return
                    }
                    val missing = radioPermissions.filter {
                        activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
                    }
                    when {
                        missing.isEmpty() -> radio(call, result)
                        call.method == "write" || call.method == "restoreConnection" ->
                            result.error("permissionDenied", null, null)
                        else -> {
                            permissionContinuation = call to result
                            activity.requestPermissions(missing.toTypedArray(), REQUEST_PERMISSION)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        } catch (_: IOException) {
            result.error("storageUnavailable", null, null)
        } catch (_: SecurityException) {
            if (pending === result) failLink("permissionDenied")
            else {
                permissionContinuation = null
                result.error("permissionDenied", null, null)
            }
        }
    }

    fun onPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST_PERMISSION) return false
        val (call, result) = permissionContinuation ?: return true
        permissionContinuation = null
        if (radioPermissions.all { activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) {
            handle(call, result)
        } else {
            result.error("permissionDenied", null, null)
        }
        return true
    }

    private fun radio(call: MethodCall, result: MethodChannel.Result) {
        val adapter = activity.getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter?.isEnabled != true) {
            result.error("bluetoothOff", null, null)
            return
        }
        when (call.method) {
            "scan", "connect", "restoreConnection" -> {
                val address = call.arguments as? String
                if (call.method != "scan" && !BluetoothAdapter.checkBluetoothAddress(address)) {
                    result.error("badAddress", null, null)
                    return
                }
                if (address != null) releaseLink()
                val scanner = adapter.bluetoothLeScanner
                if (scanner == null) result.error("bluetoothOff", null, null)
                else scan(scanner, address, result)
            }
            "write" -> {
                val bytes = call.arguments as? ByteArray
                if (!ready || bytes == null || bytes.isEmpty() || bytes.size > MAX_FRAME_BYTES) {
                    result.error("writeUnavailable", null, null)
                    return
                }
                begin(result, 8_000) { failLink("writeTimeout") }
                writeBytes = bytes
                writeOffset = 0
                writeChunk()
            }
        }
    }

    private fun scan(scanner: BluetoothLeScanner, address: String?, result: MethodChannel.Result) {
        val found = linkedMapOf<String, Map<String, String>>()
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                handler.post {
                    if (scan?.second !== this) return@post
                    val device = result.device
                    val name = result.scanRecord?.deviceName ?: return@post
                    if (name != "E104-BT5005A" && !name.startsWith("ChirpCanvas")) return@post
                    if (address == null) {
                        found[device.address] = mapOf("address" to device.address, "name" to name)
                    } else if (device.address == address) {
                        stopScan()
                        try {
                            schedule(12_000) { failLink("connectTimeout") }
                            gatt = device.connectGatt(activity, false, callbackForGatt, BluetoothDevice.TRANSPORT_LE)
                            if (gatt == null) failLink("connectFailed")
                        } catch (_: SecurityException) {
                            failLink("permissionDenied")
                        }
                    }
                }
            }

            override fun onScanFailed(errorCode: Int) {
                handler.post {
                    if (scan?.second !== this) return@post
                    if (address == null) {
                        stopScan()
                        finish(error = "scanFailed")
                    } else {
                        failLink("scanFailed")
                    }
                }
            }
        }
        if (address == null) {
            finishDiscovery = {
                stopScan()
                finish(found.values.toList())
            }
        }
        begin(result, if (address == null) 3_500 else 8_000) {
            if (address == null) {
                finishDiscovery?.invoke()
            } else {
                stopScan()
                finish(error = "notFound")
            }
        }
        scan = scanner to callback
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build()
        scanner.startScan(
            listOf(filter),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),
            callback
        )
    }

    private val callbackForGatt = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            withLink(gatt) {
                if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                    failLink(if (ready) "disconnected" else "connectFailed")
                } else if (newState == BluetoothProfile.STATE_CONNECTED && !gatt.discoverServices()) {
                    failLink("discoverFailed")
                }
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            withLink(gatt) {
                val service = gatt.getService(SERVICE)
                val notify = service?.getCharacteristic(NOTIFY)
                val tx = service?.getCharacteristic(WRITE)
                val cccd = notify?.getDescriptor(CCCD)
                if (status != BluetoothGatt.GATT_SUCCESS || notify == null || tx == null || cccd == null ||
                    tx.properties and BluetoothGattCharacteristic.PROPERTY_WRITE == 0 ||
                    !gatt.setCharacteristicNotification(notify, true)
                ) {
                    failLink("serviceUnavailable")
                    return@withLink
                }
                input = notify
                output = tx
                val value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    gatt.writeDescriptor(cccd, value) == BluetoothStatusCodes.SUCCESS
                } else {
                    cccd.value = value
                    gatt.writeDescriptor(cccd)
                }
                if (!started) failLink("subscribeFailed")
            }
        }

        override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            withLink(gatt) {
                if (descriptor.uuid != CCCD || descriptor.characteristic.uuid != NOTIFY || ready) return@withLink
                if (status != BluetoothGatt.GATT_SUCCESS) failLink("subscribeFailed")
                else {
                    ready = true
                    finish(++linkId)
                }
            }
        }

        override fun onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            withLink(gatt) {
                if (characteristic.uuid != WRITE || writeBytes == null) return@withLink
                if (status != BluetoothGatt.GATT_SUCCESS) failLink("writeFailed") else writeChunk()
            }
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray
        ) {
            val copy = value.copyOf()
            withLink(gatt) {
                if (ready && characteristic.uuid == input?.uuid) events?.success(listOf(linkId, copy))
            }
        }

        override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                characteristic.value?.let { onCharacteristicChanged(gatt, characteristic, it) }
            }
        }
    }

    private fun withLink(link: BluetoothGatt, block: () -> Unit) {
        handler.post {
            if (gatt !== link) return@post
            try {
                block()
            } catch (_: SecurityException) {
                failLink("permissionDenied")
            }
        }
    }

    private fun writeChunk() {
        val bytes = writeBytes ?: return
        if (writeOffset == bytes.size) {
            writeBytes = null
            finish()
            return
        }
        val link = requireNotNull(gatt)
        val tx = requireNotNull(output)
        val next = minOf(bytes.size, writeOffset + DEFAULT_ATT_PAYLOAD)
        val chunk = bytes.copyOfRange(writeOffset, next)
        writeOffset = next
        val type = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            link.writeCharacteristic(tx, chunk, type) == BluetoothStatusCodes.SUCCESS
        } else {
            tx.writeType = type
            tx.value = chunk
            link.writeCharacteristic(tx)
        }
        if (!started) failLink("writeFailed")
    }

    private fun begin(result: MethodChannel.Result, limitMs: Long, expire: () -> Unit) {
        pending = result
        schedule(limitMs, expire)
    }

    private fun schedule(limitMs: Long, expire: () -> Unit) {
        deadline?.let(handler::removeCallbacks)
        val timer = Runnable(expire)
        deadline = timer
        handler.postDelayed(timer, limitMs)
    }

    private fun finish(value: Any? = null, error: String? = null) {
        deadline?.let(handler::removeCallbacks)
        deadline = null
        val result = pending
        pending = null
        if (error == null) result?.success(value) else result?.error(error, null, null)
    }

    private fun stopScan() {
        finishDiscovery = null
        val (scanner, callback) = scan ?: return
        scan = null
        try {
            scanner.stopScan(callback)
        } catch (_: SecurityException) {
            // Android may already have revoked the permission while scanning.
        }
    }

    private fun failLink(error: String) {
        stopScan()
        releaseLink()
        finish(error = error)
    }

    private fun releaseLink() {
        val previous = gatt
        gatt = null
        input = null
        output = null
        writeBytes = null
        if (ready) events?.success(listOf(linkId, null))
        ready = false
        try {
            previous?.disconnect()
            previous?.close()
        } catch (_: SecurityException) {
            // Android may already have revoked the permission before teardown.
        }
    }

    private fun owner(): ByteArray {
        val saved = read(ownerFile)
        if (saved != null) {
            if (saved.size != 16 || saved.all { it == 0.toByte() }) throw IOException("Invalid owner")
            return saved
        }
        val created = ByteArray(16)
        val random = SecureRandom()
        do {
            random.nextBytes(created)
        } while (created.all { it == 0.toByte() })
        write(ownerFile, created)
        return created
    }

    private fun read(file: AtomicFile): ByteArray? = try {
        file.readFully()
    } catch (_: FileNotFoundException) {
        null
    }

    private fun write(file: AtomicFile, bytes: ByteArray) {
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            file.finishWrite(stream)
        } catch (error: IOException) {
            file.failWrite(stream)
            throw error
        }
    }

    fun close() {
        permissionContinuation?.second?.error("disconnected", null, null)
        permissionContinuation = null
        failLink("disconnected")
        events = null
        methods.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    companion object {
        private const val REQUEST_PERMISSION = 3722
        private const val DEFAULT_ATT_PAYLOAD = 20
        private const val MAX_FRAME_BYTES = 1032
        private val radioPermissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        private fun uuid(id: String) = UUID.fromString("0000$id-0000-1000-8000-00805f9b34fb")
        private val SERVICE = uuid("fff0")
        private val NOTIFY = uuid("fff1")
        private val WRITE = uuid("fff2")
        private val CCCD = uuid("2902")
    }
}
