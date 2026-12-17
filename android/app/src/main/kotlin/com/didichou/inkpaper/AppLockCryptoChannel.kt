package com.didichou.inkpaper

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec

/**
 * 启动锁凭据派生（PBKDF2-HMAC-SHA256）的原生实现，Dart 侧见
 * `lib/services/app_lock/app_lock_crypto.dart` 的 `deriveAsync`。
 *
 * 纯 Dart 的 HMAC 循环跑 30000 次迭代要一两百毫秒；丢进 isolate 只是不卡 UI，
 * 用户还是要等那一下。系统 Conscrypt 的原生实现快一个数量级，结果与 Dart 的
 * `AppLockCrypto.derive` 逐字节一致：secret 只可能是 6 位数字或 `0-3-6-7`
 * 这样的图案串，都是 ASCII，和 Dart 侧 `utf8.encode` 的结果相同。
 *
 * 派生放到单线程后台队列里跑（不占主线程），结果回主线程给 Flutter。
 */
object AppLockCryptoChannel {
    const val CHANNEL = "com.didichou.inkpaper/app_lock_crypto"

    /** 与 Dart 侧 AppLockCrypto.keyLength 保持一致。 */
    private const val DEFAULT_KEY_LENGTH = 32

    /** 防御性上限：迭代次数来自已落盘的记录，异常大值时直接拒绝，让 Dart 侧回退。 */
    private const val MAX_ITERATIONS = 5_000_000

    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "derive") {
            result.notImplemented()
            return
        }
        val secret = call.argument<String>("secret")
        val salt = call.argument<ByteArray>("salt")
        val iterations = call.argument<Int>("iterations")
        val keyLength = call.argument<Int>("keyLength") ?: DEFAULT_KEY_LENGTH
        if (secret == null || salt == null || salt.isEmpty() ||
            iterations == null || iterations < 1 || iterations > MAX_ITERATIONS ||
            keyLength < 1
        ) {
            result.error("INVALID_ARGUMENT", "secret / salt / iterations 不合法", null)
            return
        }
        worker.execute {
            try {
                val spec = PBEKeySpec(secret.toCharArray(), salt, iterations, keyLength * 8)
                val bytes = try {
                    SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
                        .generateSecret(spec)
                        .encoded
                } finally {
                    spec.clearPassword()
                }
                mainHandler.post { result.success(bytes) }
            } catch (t: Throwable) {
                mainHandler.post { result.error("DERIVE_FAILED", t.message, null) }
            }
        }
    }
}
