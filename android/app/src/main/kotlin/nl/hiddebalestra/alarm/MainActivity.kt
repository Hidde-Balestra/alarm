package nl.hiddebalestra.alarm

import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Bridges two things the `alarm` plugin and `permission_handler` don't cover:
/// Android 14+'s USE_FULL_SCREEN_INTENT runtime toggle, and forcing this
/// Activity to actually show over the lock screen (and wake the display)
/// while an alarm/timer is ringing. The plugin re-launches this same
/// launcher Activity via a full-screen-intent PendingIntent, but without
/// show-when-locked/turn-screen-on the OS can leave the screen off/locked on
/// many devices even though the Activity technically started.
class MainActivity : FlutterActivity() {
    private val channelName = "nl.hiddebalestra.alarm/full_screen_intent"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "isGranted" -> result.success(isFullScreenIntentGranted())
                "openSettings" -> {
                    openFullScreenIntentSettings()
                    result.success(null)
                }
                "showOverLockscreen" -> {
                    showOverLockscreen(call.argument<Boolean>("dismissKeyguard") ?: true)
                    result.success(null)
                }
                "restoreLockscreen" -> {
                    restoreLockscreen()
                    result.success(null)
                }
                "unlockAndRestore" -> {
                    unlockAndRestore()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Called right before the ringing (or sunrise) screen is shown, so it's
    /// visible and usable even when the device was fully locked/asleep, and
    /// the display doesn't time out while it's up. [dismissKeyguard] is off
    /// for the sunrise: it should glow over the lock screen without
    /// prompting for a PIN while someone is still dozing.
    private fun showOverLockscreen(dismissKeyguard: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }
        if (dismissKeyguard && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val keyguardManager = getSystemService(KeyguardManager::class.java)
            keyguardManager?.requestDismissKeyguard(this, null)
        }
    }

    /// Called once the ringing screen is dismissed, so the app doesn't keep
    /// bypassing the lock screen outside of an actual alarm/timer ringing.
    private fun restoreLockscreen() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(false)
            setTurnScreenOn(false)
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            @Suppress("DEPRECATION")
            window.clearFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }
    }

    /// Called when the user is done with the good-morning screen: asks the
    /// OS to unlock (fingerprint/PIN) now that they're actually up, and only
    /// then stops bypassing the lock screen. Cancelling the unlock just
    /// drops back to the lock screen.
    private fun unlockAndRestore() {
        val keyguardManager = getSystemService(KeyguardManager::class.java)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || keyguardManager == null ||
            !keyguardManager.isKeyguardLocked
        ) {
            restoreLockscreen()
            return
        }
        keyguardManager.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() = restoreLockscreen()
            override fun onDismissCancelled() = restoreLockscreen()
            override fun onDismissError() = restoreLockscreen()
        })
    }

    private fun isFullScreenIntentGranted(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return true
        val notificationManager = getSystemService(NotificationManager::class.java)
        return notificationManager?.canUseFullScreenIntent() ?: true
    }

    private fun openFullScreenIntentSettings() {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).apply {
                data = Uri.parse("package:$packageName")
            }
        } else {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            }
        }
        startActivity(intent)
    }
}
