import 'dart:async';

import 'package:alarm/utils/alarm_set.dart' as plugin;
import 'package:alarm_app/l10n/gen/app_localizations.dart';
import 'package:alarm_app/models/app_settings.dart';
import 'package:alarm_app/models/history_entry.dart';
import 'package:alarm_app/models/upcoming_alarm.dart';
import 'package:alarm_app/providers/providers.dart';
import 'package:alarm_app/screens/home_shell.dart';
import 'package:alarm_app/screens/ringing/good_morning_screen.dart';
import 'package:alarm_app/screens/ringing/ringing_screen.dart';
import 'package:alarm_app/screens/ringing/sunrise_screen.dart';
import 'package:alarm_app/services/alarm_scheduler_service.dart';
import 'package:alarm_app/services/alarm_sync_coordinator.dart';
import 'package:alarm_app/services/reminder_notification_service.dart';
import 'package:alarm_app/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();

final navigatorKey = GlobalKey<NavigatorState>();

/// Formats a time-of-day for the homescreen widget. Deliberately
/// context-free (unlike `formatTimeOfDay`, which needs `MaterialLocalizations`
/// via `BuildContext`): this runs from `syncNow`, called from a `ref.listen`
/// callback registered on `AlarmApp` itself — a context above `MaterialApp`
/// in the tree, where `Localizations.of` can't resolve anything.
String _formatWidgetTime(int hour, int minute, Locale locale) {
  final time = DateTime(2000, 1, 1, hour, minute);
  return DateFormat.jm(locale.toString()).format(time);
}

class AlarmApp extends ConsumerStatefulWidget {
  const AlarmApp({super.key});

  @override
  ConsumerState<AlarmApp> createState() => _AlarmAppState();
}

class _AlarmAppState extends ConsumerState<AlarmApp> with WidgetsBindingObserver {
  StreamSubscription<plugin.AlarmSet>? _ringingSub;
  bool _showingRingScreen = false;
  bool _initStarted = false;

  /// The sunrise currently on screen, if any — replaced by the ringing
  /// screen once its alarm actually rings.
  Route<void>? _sunriseRoute;

  /// The sunrise (alarm id + ring time) last shown, so closing it doesn't
  /// make it pop right back up on the next app resume.
  (String, DateTime)? _sunriseShownFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReminderNotificationService.onSunriseTapped = _maybeShowSunrise;
    ReminderNotificationService.onAwakeConfirmed =
        (alarmId) => unawaited(confirmAwake(ref, alarmId));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The sunrise notification's full-screen intent brings the app up;
    // whether to show the sunrise is decided here, from the alarms alone.
    if (state == AppLifecycleState.resumed) _maybeShowSunrise();
  }

  void _ensureInit() {
    if (_initStarted) return;
    _initStarted = true;
    unawaited(_init());
  }

  Future<void> _init() async {
    final scheduler = ref.read(schedulerServiceProvider);
    await scheduler.init();
    await ref.read(reminderNotificationServiceProvider).init();
    _ringingSub = scheduler.ringing.listen(_onRingingChanged);
  }

  void _maybeShowSunrise() {
    if (_showingRingScreen || _sunriseRoute != null) return;
    final navigator = navigatorKey.currentState;
    final alarms = ref.read(alarmsProvider).valueOrNull;
    if (navigator == null || alarms == null) return;
    final paused = ref.read(settingsProvider).valueOrNull?.alarmsPaused ?? false;
    final active = activeSunrise(alarms, DateTime.now(), paused: paused);
    if (active == null) return;
    final key = (active.alarm.id, active.ringsAt);
    if (_sunriseShownFor == key) return;
    _sunriseShownFor = key;

    unawaited(ref.read(reminderNotificationServiceProvider).cancelSunrise(active.alarm.id));
    unawaited(ref.read(lockscreenServiceProvider).showOverLockscreen(dismissKeyguard: false));
    final route = MaterialPageRoute<void>(
      builder: (_) => SunriseScreen(
        alarmId: active.alarm.id,
        startsAt: active.startsAt,
        ringsAt: active.ringsAt,
      ),
      fullscreenDialog: true,
    );
    _sunriseRoute = route;
    navigator.push(route).then((_) {
      if (_sunriseRoute == route) _sunriseRoute = null;
      if (!_showingRingScreen) {
        unawaited(ref.read(lockscreenServiceProvider).restoreLockscreen());
      }
    });
  }

  void _onRingingChanged(plugin.AlarmSet alarmSet) {
    if (_showingRingScreen || alarmSet.alarms.isEmpty) return;
    final settings = alarmSet.alarms.first;
    final ringingRef = RingingRef.tryDecode(settings.payload);
    if (ringingRef == null) return;

    _showingRingScreen = true;
    final sunrise = _sunriseRoute;
    if (sunrise != null) {
      _sunriseRoute = null;
      navigatorKey.currentState?.removeRoute(sunrise);
    }
    if (!ringingRef.isWakeCheck) {
      unawaited(ref.read(historyProvider.notifier).record(
            HistoryEntry(
              id: _uuid.v4(),
              kind: ringingRef.kind,
              refId: ringingRef.refId,
              label: _labelFor(ringingRef),
              action: HistoryAction.rang,
              timestamp: DateTime.now(),
            ),
          ));
    }
    // Guarantees the ringing screen is visible/usable even if the device was
    // fully locked and asleep when the alarm fired — see LockscreenService.
    // No unlock prompt yet: that would push the ringing screen aside for
    // the fingerprint/PIN screen.
    unawaited(ref.read(lockscreenServiceProvider).showOverLockscreen());
    if (ringingRef.kind == RingingKind.alarm && !ringingRef.isWakeCheck) {
      // The reminder notification's job is done once the alarm itself rings.
      final reminders = ref.read(reminderNotificationServiceProvider);
      unawaited(reminders.cancelReminder(ringingRef.refId));
      unawaited(reminders.cancelSunrise(ringingRef.refId));
    }
    navigatorKey.currentState
        ?.push<bool>(
          MaterialPageRoute(
            builder: (_) => RingingScreen(ringingRef: ringingRef),
            fullscreenDialog: true,
          ),
        )
        .then((showGoodMorning) async {
      _showingRingScreen = false;
      if (showGoodMorning == true) {
        await navigatorKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => GoodMorningScreen(alarmId: ringingRef.refId),
            fullscreenDialog: true,
          ),
        );
      }
      // Another alarm may have started ringing while good morning showed.
      if (!_showingRingScreen) {
        final lockscreen = ref.read(lockscreenServiceProvider);
        // "Start your day" is the moment to unlock; after a snooze or a
        // plain dismiss the phone just goes back to its lock screen.
        unawaited(showGoodMorning == true
            ? lockscreen.unlockAndRestore()
            : lockscreen.restoreLockscreen());
      }
    });
  }

  String _labelFor(RingingRef ringingRef) {
    if (ringingRef.kind == RingingKind.alarm) {
      final alarms = ref.read(alarmsProvider).valueOrNull ?? const [];
      for (final a in alarms) {
        if (a.id == ringingRef.refId) return a.label;
      }
    } else {
      final timers = ref.read(timersProvider).valueOrNull ?? const [];
      for (final t in timers) {
        if (t.id == ringingRef.refId) return t.label;
      }
    }
    return '';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReminderNotificationService.onSunriseTapped = null;
    ReminderNotificationService.onAwakeConfirmed = null;
    _ringingSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _ensureInit();

    final settings = ref.watch(settingsProvider).valueOrNull ?? const AppSettings();
    final locale = resolveEffectiveLocale(settings);

    void syncNow() {
      final alarms = ref.read(alarmsProvider).valueOrNull;
      final customSounds = ref.read(customSoundsProvider).valueOrNull;
      if (alarms == null || customSounds == null) return;
      final paused = ref.read(settingsProvider).valueOrNull?.alarmsPaused ?? false;
      unawaited(
        syncAlarmsWithScheduler(
          alarms: alarms,
          customSounds: customSounds,
          scheduler: ref.read(schedulerServiceProvider),
          l10n: lookupAppLocalizations(locale),
          paused: paused,
        ),
      );
      unawaited(
        syncReminderNotifications(
          alarms: alarms,
          reminders: ref.read(reminderNotificationServiceProvider),
          l10n: lookupAppLocalizations(locale),
          paused: paused,
        ),
      );

      final upcoming = paused ? null : nextUpcomingAlarm(alarms, DateTime.now());
      unawaited(
        ref.read(homeWidgetServiceProvider).updateNextAlarm(
              timeText: upcoming != null
                  ? _formatWidgetTime(upcoming.alarm.hour, upcoming.alarm.minute, locale)
                  : null,
              labelText: upcoming?.alarm.label,
            ),
      );
    }

    // Re-sync whenever the alarm list changes, or when the custom sound
    // catalog or pause setting changes (e.g. a sound an alarm points to gets
    // deleted, or "pause all" gets toggled).
    ref.listen(alarmsProvider, (previous, next) {
      syncNow();
      // A cold start from the sunrise notification has no "resumed" event
      // to hook into, so check once the alarms first finish loading.
      // Post-frame, so the navigator exists even on the very first frame.
      if (previous?.hasValue != true && next.hasValue) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowSunrise());
      }
    });
    ref.listen(customSoundsProvider, (previous, next) => syncNow());
    ref.listen(
      settingsProvider.select((s) => s.valueOrNull?.alarmsPaused),
      (previous, next) => syncNow(),
    );

    return MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: settings.themeMode,
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: const HomeShell(),
    );
  }
}
