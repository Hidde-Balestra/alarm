import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridges the native calls that force the app's Activity to show over the
/// lock screen (and wake the display) while an alarm/timer is ringing, so
/// [RingingScreen] is guaranteed to be visible and usable even if the device
/// was fully locked/asleep when it started ringing.
///
/// Android-only: a no-op everywhere else. Reuses the same MethodChannel as
/// [PermissionService]'s full-screen-intent bridge, since both live in the
/// same native `MainActivity`.
class LockscreenService {
  static const _channel = MethodChannel('nl.hiddebalestra.alarm/full_screen_intent');

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  /// [dismissKeyguard] also asks the OS to unlock right away (prompting for
  /// a fingerprint/PIN on a secure lock screen). Off by default: ringing and
  /// the good-morning screen stay on top of the lock screen, and the unlock
  /// is asked for only once the user is done ([unlockAndRestore]).
  Future<void> showOverLockscreen({bool dismissKeyguard = false}) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('showOverLockscreen', {'dismissKeyguard': dismissKeyguard});
    } on PlatformException {
      // Ignore: nothing more we can do if the OS refuses.
    } on MissingPluginException {
      // Ignore: e.g. running in a widget test without the native channel.
    }
  }

  Future<void> restoreLockscreen() => _invoke('restoreLockscreen');

  /// Asks the OS to unlock (fingerprint/PIN) and then stops showing over the
  /// lock screen: for when the user is done waking up, not while ringing.
  Future<void> unlockAndRestore() => _invoke('unlockAndRestore');

  Future<void> _invoke(String method) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod(method);
    } on PlatformException {
      // Ignore: nothing more we can do if the OS refuses.
    } on MissingPluginException {
      // Ignore: e.g. running in a widget test without the native channel.
    }
  }
}
