package dev.pages.tingyou

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.UUID

/** 独立的统计本地状态，不随系统备份或换机恢复。 */
internal object StatisticsIdentity {
    fun register(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(
            messenger, "tingyou/statistics", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            try {
                val file = AtomicFile(File(app.noBackupFilesDir, "statistics.json"))
                when (call.method) {
                    "read" -> {
                        val saved = try {
                            file.readFully().toString(Charsets.UTF_8)
                        } catch (e: FileNotFoundException) {
                            if (file.baseFile.exists()) throw e
                            null
                        }
                        result.success(saved)
                    }
                    "write" -> {
                        val body = (call.arguments as String).toByteArray(Charsets.UTF_8)
                        val output = file.startWrite()
                        try {
                            output.write(body)
                            file.finishWrite(output)
                        } catch (e: Exception) {
                            file.failWrite(output)
                            throw e
                        }
                        result.success(file.readFully().contentEquals(body))
                    }
                    "derive" -> result.success(derive(app))
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                // 不返回底层异常、原始系统标识或存储内容。
                result.error("STATS_UNAVAILABLE", "无法访问本机统计设置", null)
            }
        }
    }

    // 仅返回按包名与用途隔离的 UUIDv8，系统原值不进入 Flutter 或持久化文件。
    private fun derive(context: Context): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val value = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)
            ?.lowercase() ?: return null
        if (!value.matches(Regex("[0-9a-f]{1,16}")) || value.all { it == '0' } ||
            value == "9774d56d682e549c") return null
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update("tingyou:usage:v1\u0000".toByteArray(Charsets.UTF_8))
        digest.update(context.packageName.toByteArray(Charsets.UTF_8))
        digest.update(0.toByte())
        val bytes = digest.digest(value.toByteArray(Charsets.US_ASCII))
        bytes[6] = ((bytes[6].toInt() and 0x0f) or 0x80).toByte()
        bytes[8] = ((bytes[8].toInt() and 0x3f) or 0x80).toByte()
        val buffer = ByteBuffer.wrap(bytes)
        return UUID(buffer.getLong(), buffer.getLong()).toString()
    }
}
