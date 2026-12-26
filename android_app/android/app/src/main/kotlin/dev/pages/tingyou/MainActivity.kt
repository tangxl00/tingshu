package dev.pages.tingyou

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.ComponentName
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.app.NotificationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import java.io.File
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {

    companion object {
        private const val CACHE_CHANNEL_ID = "dev.pages.tingyou.channel.cache"
        private const val CACHE_NOTIFY_ID = 4201
        // v2.5.9：App 图标切换（0 经典 / 1-9 备选）
        private const val ICON_PREFS = "app_icon_prefs"
        private val ICON_ALIASES = arrayOf(
            ".MainActivityCurrent",
            ".MainActivityModern",
            ".MainActivityOrangeDark",
            ".MainActivityPink",
            ".MainActivityCyan",
            ".MainActivityPurpleDark",
            ".MainActivityCyanDark",
            ".MainActivityColorful",
            ".MainActivityColorfulDark",
            ".MainActivityModern2",
        )
        // v2.2.6：深链带来的网关 token（Activity 重建/Dart 未就绪时缓存）
        private var pendingGatewayToken: String? = null
    }

    /// v2.2.6：从 tingshu://settoken?jwt=... 深链提取 token 并缓存，等 Dart 拉取。
    private fun consumeGatewayToken(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme != "tingshu" || data.host != "settoken") return
        val jwt = data.getQueryParameter("jwt")
        if (!jwt.isNullOrEmpty()) pendingGatewayToken = jwt
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        consumeGatewayToken(intent)
    }

    private var audioManager: AudioManager? = null
    private var focusCallback: EventChannel.EventSink? = null
    private var focusRequest: AudioFocusRequest? = null
    private var cacheNotifyManager: NotificationManager? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        consumeGatewayToken(intent)
        disableSystemFocusHighlight(window.decorView)
    }

    override fun onPostResume() {
        super.onPostResume()
        // FlutterView 在 onCreate 后挂载，这里再扫一遍，确保系统焦点框被关掉
        disableSystemFocusHighlight(window.decorView)
    }

    // v2.5.9：切 App 图标（activity-alias）。切完 launcher 可能短暂消失，属系统行为。
    private fun setAppIcon(mode: Int): Boolean {
        val safeMode = if (mode < 0 || mode >= ICON_ALIASES.size) 0 else mode
        val target = ICON_ALIASES[safeMode]
        return try {
            val pm = packageManager
            for (alias in ICON_ALIASES) {
                val state = if (alias == target) {
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                } else {
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                }
                pm.setComponentEnabledSetting(
                    ComponentName(packageName, MainActivity::class.java.name.substringBeforeLast(".") + alias),
                    state,
                    PackageManager.DONT_KILL_APP,
                )
            }
            getSharedPreferences(ICON_PREFS, Context.MODE_PRIVATE)
                .edit().putInt("mode", safeMode).apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    /// Flutter 自己绘制焦点态；关掉 Android 给 FlutterView 套的默认焦点框，
    /// 否则电视上用遥控器操作时整个画面四周会出现一圈系统配色的边框。
    private fun disableSystemFocusHighlight(view: View) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        view.defaultFocusHighlightEnabled = false
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                disableSystemFocusHighlight(view.getChildAt(i))
            }
        }
    }

    /// 拔耳机 / 蓝牙断开：系统广播 AUDIO_BECOMING_NOISY，通知 Dart 侧暂停
    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                focusCallback?.success("noisy")
            }
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                // 打断结束：通知 Dart 侧续播
                focusCallback?.success("gained")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                // 来电/导航等暂时打断：暂停并等待恢复
                focusCallback?.success("interrupted")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                // 短暂提示音：仅降低音量，不中断播放
                focusCallback?.success("ducked")
            }

            AudioManager.AUDIOFOCUS_LOSS -> {
                // 被其他播放器永久抢占：暂停且不自动恢复
                focusCallback?.success("lost")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        StatisticsIdentity.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        if (!flutterEngine.plugins.has(UpdateConnectivity::class.java)) {
            flutterEngine.plugins.add(UpdateConnectivity())
        }
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager

        // 注册「即将变噪音」广播（拔耳机/蓝牙断开）→ 自动暂停
        try {
            val noisyFilter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // targetSdk 33+ 必须显式声明导出属性；系统受保护广播照常送达
                registerReceiver(noisyReceiver, noisyFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(noisyReceiver, noisyFilter)
            }
        } catch (e: Exception) {
            // 个别 ROM 限制隐式广播时忽略，不影响播放
        }

        // v2.5.9：App 图标切换
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/app_icon",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getMode" -> {
                    val mode = getSharedPreferences(ICON_PREFS, Context.MODE_PRIVATE)
                        .getInt("mode", 0)
                    result.success(mode)
                }
                "setMode" -> {
                    val mode = call.argument<Int>("mode") ?: 0
                    result.success(setAppIcon(mode))
                }
                else -> result.notImplemented()
            }
        }

        // v2.2.6：网关 token 深链消费（Dart 冷启动主动拉取一次）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/deeplink",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeGatewayToken" -> {
                    result.success(pendingGatewayToken)
                    pendingGatewayToken = null
                }
                else -> result.notImplemented()
            }
        }

        // 音频焦点
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/audio_focus",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> result.success(requestFocus())
                "abandon" -> {
                    abandonFocus()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/audio_focus_events",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                focusCallback = events
            }

            override fun onCancel(arguments: Any?) {
                focusCallback = null
            }
        })

        // 保存图片到相册
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/gallery",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "saveImage" -> {
                    val base64 = call.argument<String>("base64")
                    val name = call.argument<String>("name") ?: "image"
                    if (base64 == null) {
                        result.success(null)
                    } else {
                        result.success(saveImageToGallery(base64, name))
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 打开外部链接（浏览器）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/browser",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        result.success(openExternal(url))
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 离线缓存进度通知（后台缓存时显示）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/cache_notify",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    val title = call.argument<String>("title") ?: "正在缓存"
                    val text = call.argument<String>("text") ?: ""
                    val progress = call.argument<Int>("progress") ?: -1
                    updateCacheNotification(title, text, progress)
                    result.success(true)
                }

                "cancel" -> {
                    cacheNotifyManager?.cancel(CACHE_NOTIFY_ID)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        // 存储可用空间（缓存前预检，避免下到一半才失败）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/storage",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "freeBytes" -> {
                    try {
                        // 传入路径时按该分区算（缓存切到 SD 卡后要检测对应分区）；
                        // 不传就按应用内部存储算
                        val path = call.argument<String>("path")
                        val stat = if (path.isNullOrBlank()) {
                            StatFs(filesDir.absolutePath)
                        } else {
                            StatFs(path)
                        }
                        result.success(if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR2) {
                            stat.availableBytes
                        } else {
                            @Suppress("DEPRECATION")
                            stat.availableBlocks.toLong() * stat.blockSize.toLong()
                        })
                    } catch (e: Exception) {
                        result.success(-1L)
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 设备形态（电视端判定：leanback 特性且无触摸屏）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/device",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isTv" -> {
                    try {
                        val pm = packageManager
                        val leanback =
                            pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                                pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK_ONLY)
                        val touch =
                            pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
                        // 部分盒子未声明 leanback 特性，但用方向键导航且无触摸屏，同样按 TV 对待
                        val dpad = resources.configuration.navigation ==
                            android.content.res.Configuration.NAVIGATION_DPAD
                        result.success((leanback && !touch) || (!touch && dpad))
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 电池优化（后台留存）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/battery",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isIgnoring" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(pm.isIgnoringBatteryOptimizations(packageName))
                }

                "requestIgnore" -> {
                    try {
                        startActivity(
                            Intent(
                                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS))
                        } catch (_: Exception) {
                            // 系统无对应设置页时忽略
                        }
                    }
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        // v2.2.1：应用内直接下载并安装 APK（对齐「读书」UpdaterPlugin）
        // download 在后台线程下载到 getExternalFilesDir("downloads")；
        // install 用 FileProvider 授予临时读权限后拉起系统安装器。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/apk_installer",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "download" -> {
                    val url = call.argument<String>("url")
                    val fileName = call.argument<String>("fileName") ?: "tingyou-update.apk"
                    if (url.isNullOrBlank()) {
                        result.error("MISSING_URL", "missing url", null)
                        return@setMethodCallHandler
                    }
                    java.util.concurrent.Executors.newSingleThreadExecutor().execute {
                        try {
                            var dir = getExternalFilesDir("downloads")
                            if (dir == null) dir = File(cacheDir, "downloads")
                            if (!dir.exists() && !dir.mkdirs()) {
                                throw java.io.IOException("cannot create download directory")
                            }
                            val out = File(dir, fileName)
                            if (out.exists() && !out.delete()) {
                                throw java.io.IOException("cannot replace existing update file")
                            }
                            val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
                            conn.requestMethod = "GET"
                            conn.connectTimeout = 20000
                            conn.readTimeout = 60000
                            conn.instanceFollowRedirects = true
                            val code = conn.responseCode
                            if (code < 200 || code >= 300) {
                                throw java.io.IOException("HTTP $code")
                            }
                            conn.inputStream.use { input ->
                                java.io.FileOutputStream(out).use { fos ->
                                    val buffer = ByteArray(8192)
                                    var read: Int
                                    while (input.read(buffer).also { read = it } > 0) {
                                        fos.write(buffer, 0, read)
                                    }
                                }
                            }
                            val path = out.absolutePath
                            val size = out.length()
                            runOnUiThread {
                                result.success(mapOf("path" to path, "size" to size))
                            }
                        } catch (e: Exception) {
                            val message = e.message ?: e.toString()
                            runOnUiThread { result.error("DOWNLOAD_FAILED", message, null) }
                        }
                    }
                }

                "install" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("MISSING_PATH", "missing path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "update file not found", null)
                            return@setMethodCallHandler
                        }
                        // 拦截页的镜像下载必须是预期版本的当前应用。系统安装器再校验签名。
                        val expected = call.argument<String>("expectedVersion")
                        if (expected != null) {
                            @Suppress("DEPRECATION")
                            val archive = packageManager.getPackageArchiveInfo(path, 0)
                            if (archive == null || archive.packageName != packageName ||
                                archive.versionName != expected) {
                                result.error("INVALID_APK", "unexpected app or version", null)
                                return@setMethodCallHandler
                            }
                        }
                        // Android 8+：安装未知来源应用需用户授权，先引导到设置页
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            try {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName"),
                                    ),
                                )
                            } catch (_: Exception) {
                                // 部分 TV/定制 ROM 无该设置页，忽略后仍尝试安装
                            }
                            result.success(mapOf("needPermission" to true))
                            return@setMethodCallHandler
                        }
                        val uri = androidx.core.content.FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file,
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(mapOf("installed" to true))
                    } catch (e: Exception) {
                        val message = e.message ?: e.toString()
                        result.error("INSTALL_FAILED", message, null)
                    }
                }

                "supportsOfficialRelease" -> result.success(
                    packageName == "dev.pages.tingyou" && Build.SUPPORTED_ABIS.contains("arm64-v8a"),
                )

                "canInstallUnknownApps" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(ok)
                }

                "openInstallSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                ),
                            )
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }

                else -> result.notImplemented()
            }
        }

        // v2.0.10：桌面/锁屏快捷入口（长按桌面图标显示动态快捷方式）
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tingyou/shortcuts",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setDynamicShortcuts" -> {
                    try {
                        val lastTitle = call.argument<String>("lastAlbumTitle") ?: ""
                        val sm = getSystemService(Context.SHORTCUT_SERVICE) as android.content.pm.ShortcutManager
                        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.N_MR1) {
                            val intent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                                action = Intent.ACTION_MAIN
                            }
                            if (intent != null) {
                                val resume = android.content.pm.ShortcutInfo.Builder(this, "resume")
                                    .setShortLabel("继续收听")
                                    .setLongLabel(if (lastTitle.isNotEmpty()) "继续收听：$lastTitle" else "继续收听")
                                    .setIcon(android.graphics.drawable.Icon.createWithResource(this, android.R.drawable.ic_media_play))
                                    .setIntent(intent)
                                    .build()
                                sm.setDynamicShortcuts(listOf(resume))
                            }
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        try {
            unregisterReceiver(noisyReceiver)
        } catch (e: Exception) {
            // 未注册过则忽略
        }
        super.onDestroy()
    }

    private fun requestFocus(): Boolean {
        val am = audioManager ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build(),
                )
                .setOnAudioFocusChangeListener(focusListener)
                .setAcceptsDelayedFocusGain(true)
                .build()
            focusRequest = request
            val r = am.requestAudioFocus(request)
            r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED || r == AudioManager.AUDIOFOCUS_REQUEST_DELAYED
        } else {
            val r = am.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            )
            r == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
    }

    private fun abandonFocus() {
        val am = audioManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // 必须使用同一个 AudioFocusRequest 实例才能真正释放
            val request = focusRequest ?: return
            am.abandonAudioFocusRequest(request)
            focusRequest = null
        } else {
            am.abandonAudioFocus(focusListener)
        }
    }

    /** 用系统浏览器打开链接；没有可用浏览器时返回 false */
    private fun openExternal(url: String): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun updateCacheNotification(title: String, text: String, progress: Int) {
        try {
            val nm = cacheNotifyManager ?: run {
                val n = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                createCacheChannel(n)
                cacheNotifyManager = n
                n
            }
            val b = android.app.Notification.Builder(this, CACHE_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
            if (progress >= 0) {
                b.setProgress(100, progress, false)
            }
            nm.notify(CACHE_NOTIFY_ID, b.build())
        } catch (e: Exception) {
            // 没有通知权限等情况，忽略即可，不影响下载
        }
    }

    private fun createCacheChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = android.app.NotificationChannel(
                CACHE_CHANNEL_ID,
                "离线缓存",
                NotificationManager.IMPORTANCE_LOW,
            )
            ch.setShowBadge(false)
            ch.enableVibration(false)
            ch.setSound(null, null)
            nm.createNotificationChannel(ch)
        }
    }

    /** 保存 PNG 到系统相册，返回保存路径；失败返回 null */
    private fun saveImageToGallery(base64: String, name: String): String? {
        return try {
            val bytes = android.util.Base64.decode(base64, android.util.Base64.DEFAULT)
            val bitmap = android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: return null
            val fileName = if (name.endsWith(".png")) name else "$name.png"

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = android.content.ContentValues().apply {
                    put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, fileName)
                    put(android.provider.MediaStore.Images.Media.MIME_TYPE, "image/png")
                    put(
                        android.provider.MediaStore.Images.Media.RELATIVE_PATH,
                        "Pictures/听书",
                    )
                    put(android.provider.MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(
                    android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    values,
                ) ?: return null
                contentResolver.openOutputStream(uri)?.use { os ->
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, os)
                }
                values.clear()
                values.put(android.provider.MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                uri.toString()
            } else {
                @Suppress("DEPRECATION")
                val dir = java.io.File(
                    android.os.Environment.getExternalStoragePublicDirectory(
                        android.os.Environment.DIRECTORY_PICTURES,
                    ),
                    "听书",
                )
                if (!dir.exists() && !dir.mkdirs()) return null
                val file = java.io.File(dir, fileName)
                java.io.FileOutputStream(file).use { os ->
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, os)
                }
                android.media.MediaScannerConnection.scanFile(
                    this,
                    arrayOf(file.absolutePath),
                    arrayOf("image/png"),
                    null,
                )
                file.absolutePath
            }
        } catch (e: Exception) {
            null
        }
    }
}
