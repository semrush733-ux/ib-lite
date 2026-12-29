package com.b1g.b1gtv

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import androidx.core.content.FileProvider
import java.io.File
import java.net.NetworkInterface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // Play vitals: the Impeller renderer crashed on 32-bit devices (many Fire sticks and low-end TV boxes).
    // Only those use the older Skia renderer; 64-bit devices keep Impeller.
    override fun getFlutterShellArgs(): FlutterShellArgs {
        val args = super.getFlutterShellArgs()
        if (!android.os.Process.is64Bit()) args.add("--enable-impeller=false")
        return args
    }

    // ExoPlayer engine: draws into a Flutter texture under the app's own player controls.
    private var exo: ExoEngine? = null
    private val net by lazy { NetHelper(this) }
    private val vpn by lazy { VpnHelper(this) }
    // Alexa / Google Assistant commands for the player, and the app's own microphone.
    private var voice: VoiceHelper? = null
    // Picture-in-Picture: the player screen arms it; Home then shrinks the video into a small window.
    private var pipChannel: MethodChannel? = null
    private var pipArmed = false

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)

    @android.annotation.SuppressLint("NewApi")
    private fun enterPip(): Boolean {
        if (!pipSupported()) return false
        return try {
            // Flutter hears about it before the activity pauses, so the player does not let go of the stream.
            pipChannel?.invokeMethod("pip", true)
            val params = android.app.PictureInPictureParams.Builder()
                .setAspectRatio(android.util.Rational(16, 9))
                .build()
            val ok = enterPictureInPictureMode(params)
            if (!ok) pipChannel?.invokeMethod("pip", false)
            ok
        } catch (e: Exception) {
            pipChannel?.invokeMethod("pip", false)
            false
        }
    }

    @android.annotation.SuppressLint("NewApi")
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipArmed && !isInPictureInPictureMode) enterPip()
    }

    @android.annotation.SuppressLint("NewApi")
    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("pip", isInPictureInPictureMode)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Video chips that pad their pictures (Fire TV 4K / 4K Max...): MPV's textures too must
        // apply the crop (see VideoCrop). Set before any player makes a texture.
        if (VideoCrop.needed(applicationContext)) VideoCrop.useSurfaceTexturesInFlutter(true)
        super.onCreate(savedInstanceState)
        // The app draws its own focus highlight; Android's outline around the whole screen is not wanted.
        hideSystemFocusOutline(window.decorView)
    }

    override fun onResume() {
        super.onResume()
        VideoCrop.foreground = true
    }

    override fun onPause() {
        VideoCrop.foreground = false
        super.onPause()
    }

    /**
     * Frame rate matching: puts the TV's screen on a refresh rate that is a whole multiple of the
     * video's (25/50 fps on 50 Hz, 30/60 fps on 60 Hz, 24 fps on 24 Hz) at the same resolution,
     * so no picture is shown longer than the next one (the slight judder on pans). Only modes the
     * TV itself lists are used; nothing changes when the screen already fits or none fits.
     * Returns the refresh rate now asked for, or 0 when nothing was changed.
     */
    private fun matchFrameRate(fps: Double): Double {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || fps < 20 || fps > 121) return 0.0
        @Suppress("DEPRECATION")
        val display = windowManager.defaultDisplay ?: return 0.0
        val current = display.mode
        // A 4K screen: another mode there can make the TV (Fire TV) jump into HDR and blank for seconds. Stay put.
        if (current.physicalWidth >= 3000 || current.physicalHeight >= 2000) return 0.0
        fun fits(rate: Float): Boolean {
            val k = Math.round(rate / fps)
            if (k < 1) return false
            return Math.abs(rate / (fps * k) - 1.0) < 0.0025
        }
        if (fits(current.refreshRate)) return 0.0
        val same = display.supportedModes.filter {
            it.physicalWidth == current.physicalWidth && it.physicalHeight == current.physicalHeight && fits(it.refreshRate)
        }
        if (same.isEmpty()) return 0.0
        // Prefer 48 Hz and above (the app's own screens stay smooth), the lowest of those.
        val pick = same.filter { it.refreshRate >= 47f }.minByOrNull { it.refreshRate } ?: same.minByOrNull { it.refreshRate }!!
        val lp = window.attributes
        if (lp.preferredDisplayModeId == pick.modeId) return 0.0
        lp.preferredDisplayModeId = pick.modeId
        window.attributes = lp
        return pick.refreshRate.toDouble()
    }

    private fun resetFrameRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val lp = window.attributes
        if (lp.preferredDisplayModeId == 0) return
        lp.preferredDisplayModeId = 0
        window.attributes = lp
    }

    private fun hideSystemFocusOutline(view: View) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            view.defaultFocusHighlightEnabled = false
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                hideSystemFocusOutline(view.getChildAt(i))
            }
        }
    }

    @Suppress("DEPRECATION")
    /** A system property (Fire OS version...), '' when there is none. */
    private fun systemProperty(name: String): String {
        return try {
            val p = Runtime.getRuntime().exec(arrayOf("getprop", name))
            val text = p.inputStream.bufferedReader().use { it.readLine() ?: "" }.trim()
            p.destroy()
            text
        } catch (_: Exception) {
            ""
        }
    }

    private fun deviceInfo(): Map<String, Any> {
        val out = HashMap<String, Any>()
        out["manufacturer"] = Build.MANUFACTURER ?: ""
        out["brand"] = Build.BRAND ?: ""
        out["model"] = Build.MODEL ?: ""
        out["device"] = Build.DEVICE ?: ""
        out["product"] = Build.PRODUCT ?: ""
        out["android"] = Build.VERSION.RELEASE ?: ""
        out["sdk"] = Build.VERSION.SDK_INT
        out["build"] = Build.DISPLAY ?: ""
        out["abi"] = if (Build.SUPPORTED_ABIS.isNotEmpty()) Build.SUPPORTED_ABIS[0] else ""
        out["cores"] = Runtime.getRuntime().availableProcessors()
        try {
            val am = getSystemService(android.content.Context.ACTIVITY_SERVICE) as android.app.ActivityManager
            val mi = android.app.ActivityManager.MemoryInfo()
            am.getMemoryInfo(mi)
            out["ramMb"] = mi.totalMem / (1024L * 1024L)
            out["freeRamMb"] = mi.availMem / (1024L * 1024L)
            out["lowRam"] = am.isLowRamDevice
        } catch (_: Exception) {
        }
        try {
            val dm = resources.displayMetrics
            out["screen"] = "${dm.widthPixels}x${dm.heightPixels} @${dm.densityDpi}dpi"
        } catch (_: Exception) {
        }
        val fire = systemProperty("ro.build.version.name")
        if (fire.contains("Fire", ignoreCase = true)) out["fireOs"] = fire
        try {
            val v = appVersion()
            out["app"] = "${v["name"]} (${v["code"]})"
        } catch (_: Exception) {
        }
        return out
    }

    private fun appVersion(): Map<String, Any> {
        val info = packageManager.getPackageInfo(packageName, 0)
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode.toInt() else info.versionCode
        return mapOf("code" to code, "name" to (info.versionName ?: ""))
    }

    /**
     * What the website uses to recognise this TV after a reinstall: Android's device ID and the
     * addresses of the wired and Wi-Fi network cards as far as this Android version shows them
     * (newer versions hide them; the app then sends the device ID alone).
     */
    private fun deviceIds(): Map<String, Any> {
        var hwid = ""
        try {
            hwid = Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
        } catch (e: Exception) {
        }
        val macs = ArrayList<String>()
        for (name in listOf("eth0", "wlan0")) {
            var mac: String? = null
            try {
                val bytes = NetworkInterface.getByName(name)?.hardwareAddress
                if (bytes != null && bytes.size == 6) {
                    mac = bytes.joinToString(":") { String.format("%02X", it.toInt() and 0xFF) }
                }
            } catch (e: Exception) {
            }
            if (mac == null) {
                try {
                    mac = File("/sys/class/net/$name/address").readText().trim().uppercase()
                } catch (e: Exception) {
                }
            }
            if (!mac.isNullOrEmpty()) macs.add(mac)
        }
        return mapOf("hwid" to hwid, "macs" to macs)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        exo = ExoEngine(applicationContext, flutterEngine.renderer, flutterEngine.dartExecutor.binaryMessenger)
        voice = VoiceHelper(this, flutterEngine.dartExecutor.binaryMessenger)
        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "b1g/pip").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "supported" -> result.success(pipSupported())
                    "arm" -> {
                        pipArmed = call.arguments == true
                        result.success(null)
                    }
                    "enter" -> result.success(enterPip())
                    else -> result.notImplemented()
                }
            }
        }
        // The player asks to keep the screen awake while a stream is open.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "b1g/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "keepScreenOn") {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(null)
                } else if (call.method == "openUrl") {
                    // Opens a link (a YouTube trailer) in whatever app the device has for it.
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String))
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else if (call.method == "appVersion") {
                    try {
                        result.success(appVersion())
                    } catch (e: Exception) {
                        result.success(null)
                    }
                } else if (call.method == "deviceIds") {
                    result.success(deviceIds())
                } else if (call.method == "matchFrameRate") {
                    try {
                        result.success(matchFrameRate((call.arguments as? Number)?.toDouble() ?: 0.0))
                    } catch (e: Exception) {
                        result.success(0.0)
                    }
                } else if (call.method == "resetFrameRate") {
                    try {
                        resetFrameRate()
                    } catch (_: Exception) {
                    }
                    result.success(null)
                } else if (call.method == "deviceClass") {
                    // How strong this TV box is: decides whether "Picture Enhance" starts by itself.
                    try {
                        val am = getSystemService(android.content.Context.ACTIVITY_SERVICE) as android.app.ActivityManager
                        val mi = android.app.ActivityManager.MemoryInfo()
                        am.getMemoryInfo(mi)
                        result.success(mapOf(
                            "ramMb" to (mi.totalMem / (1024L * 1024L)),
                            "cores" to Runtime.getRuntime().availableProcessors(),
                            "lowRam" to am.isLowRamDevice,
                            "sdk" to android.os.Build.VERSION.SDK_INT,
                        ))
                    } catch (e: Exception) {
                        result.success(null)
                    }
                } else if (call.method == "deviceInfo") {
                    // For "Report a problem": which TV / box this is.
                    try {
                        result.success(deviceInfo())
                    } catch (e: Exception) {
                        result.success(null)
                    }
                } else if (call.method == "cacheDir") {
                    result.success(cacheDir.absolutePath)
                } else if (call.method == "clearCache") {
                    // "Clear app cache" from the website: empties the app's cache folder
                    // (downloaded updates, image and player caches). App data stays.
                    try {
                        cacheDir.listFiles()?.forEach { it.deleteRecursively() }
                        externalCacheDir?.listFiles()?.forEach { it.deleteRecursively() }
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else if (call.method == "netInfo") {
                    result.success(try { net.info() } catch (e: Exception) { mapOf("type" to "none") })
                } else if (call.method == "wifiScan") {
                    result.success(try { net.scan() } catch (e: Exception) { mapOf("permission" to true, "list" to emptyList<Any>()) })
                } else if (call.method == "wifiPermission") {
                    net.requestLocation()
                    result.success(null)
                } else if (call.method == "wifiJoin") {
                    @Suppress("UNCHECKED_CAST")
                    val a = call.arguments as Map<String, Any?>
                    result.success(net.join(a["ssid"] as? String ?: "", a["password"] as? String ?: "", a["secured"] as? Boolean ?: true))
                } else if (call.method == "wifiSettings") {
                    net.openSettings()
                    result.success(null)
                } else if (call.method == "vpnCheck") {
                    result.success(vpn.check(call.arguments as? String ?: ""))
                } else if (call.method == "vpnState") {
                    result.success(vpn.state())
                } else if (call.method == "vpnUp") {
                    vpn.up(call.arguments as? String ?: "", result)
                } else if (call.method == "vpnDown") {
                    vpn.down(result)
                } else if (call.method == "canInstall") {
                    // From Android 8 the customer allows "install unknown apps" per app, once.
                    result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
                    )
                } else if (call.method == "installApk") {
                    // "Update now": hands the downloaded APK to Android's installer.
                    try {
                        val file = File(call.arguments as String)
                        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
                        val intent = Intent(Intent.ACTION_VIEW)
                        intent.setDataAndType(uri, "application/vnd.android.package-archive")
                        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        exo?.disposeAll()
        exo = null
        pipChannel?.setMethodCallHandler(null)
        pipChannel = null
        voice?.release()
        voice = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (voice?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode == VpnHelper.PERMISSION_REQUEST) vpn.onPermission(resultCode == RESULT_OK)
    }
}
