import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/alert_rule.dart';
import '../models/notification_record.dart';
import 'notification_history_service.dart';

/// Delivers threshold alerts as Android system notifications.
///
/// Scope and limits, stated plainly:
///
/// * Local only. These fire on-device from the Firebase sensor stream (via
///   `AlertMonitorService`), so they work while the app is open or
///   backgrounded. They do *not* fire when the app is force-stopped - that
///   needs FCM, which the Flask backend has no support for.
/// * [FlutterLocalNotificationsPlugin.initialize] and `.show` both no-op on
///   web, and every call here is guarded, so the web build is unaffected.
///
/// Anti-spam properties, in addition to the monitor's cooldown/dwell:
///
/// * One id per (crop, parameter) - see [idFor] - so a parameter's
///   notification replaces rather than stacks, and two crops never collide.
/// * `onlyAlertOnce` on the alert channel, so a *replacement* (cooldown
///   refresh of the same condition) updates the existing tray entry without
///   playing the alert sound again.
/// * A global limiter: at most one notification per
///   [globalLimiterInterval] across the whole app. Excess notifications are
///   queued and drained with the required spacing rather than dropped, and
///   the history records exactly what was actually shown.
/// * Delivery gating: nothing is queued while the OS says notifications are
///   disabled (or the Android alert/recovery channel was turned down to
///   none), and the calling side learns the outcome - [showAlert] reports
///   whether the plugin accepted the post, [showAll] returns only the
///   delivered events. The monitor keys its cooldowns off that, so the
///   cooldown clock starts at *delivery*, not at decision time; blocked
///   conditions stay pending.
/// * An in-flight guard: one (crop, parameter, direction) condition cannot
///   be queued twice while a post is queued or draining.
///
/// Two channels keep the two situations separable in system settings: an
/// urgent one for alerts and a quiet one for recoveries, so a return to
/// normal never makes a noise.
///
/// A lifecycle observer re-runs the enabled check at app resume and after
/// init's permission request resolves, invoking [onNotificationsEnabled]
/// so pending deliveries can be retried. No timers, no polling: the only
/// triggers are init and `resumed`.
class NotificationService {
  static final NotificationService instance = NotificationService._();

  NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  /// Set false to mute all alerts without tearing down the plugin.
  bool enabled = true;

  /// Invoked when notifications are (back) available to show: once at the
  /// end of [init] - right after the permission request resolves - and on
  /// every app resume via a lifecycle observer. `main.dart` wires it up to
  /// `AlertMonitorService.deliverPending` (blocked conditions stay pending
  /// and deliver once the OS allows). Nullable; late failures in the hook
  /// are logged and swallowed, and no timers or polling are involved.
  Future<void> Function()? onNotificationsEnabled;

  WidgetsBindingObserver? _lifecycleObserver;

  /// Injectable clock. Tests pin it so the limiter's spacing is simulated,
  /// not waited out.
  @visibleForTesting
  DateTime Function() clock = () => DateTime.now();

  /// Injectable timer scheduler. Tests normally advance the injected
  /// [clock] and complete immediately instead of actually waiting.
  @visibleForTesting
  void Function(Duration duration, void Function() callback) scheduleImpl =
      defaultSchedule;

  /// The production scheduler: a real [Timer].
  @visibleForTesting
  static void defaultSchedule(Duration duration, void Function() callback) {
    Timer(duration, callback);
  }

  /// Minimum spacing between any two notifications. Slow enough that a
  /// multi-parameter incident is readable one after the other, fast enough
  /// that a batch drains within seconds.
  static const Duration globalLimiterInterval = Duration(seconds: 3);

  final List<_QueuedPost> _queue = [];
  DateTime? _lastPostedAt;
  bool _draining = false;

  /// (crop, parameter, direction) keys with a post queued or in the drain,
  /// so a later evaluation of the same condition cannot queue a twin.
  final Set<String> _inFlight = {};

  /// Per-id time of the last *completed* post, diagnostics only.
  final Map<int, DateTime> _postedTimes = {};

  static const String _alertChannelId = 'smartcrop_alerts';

  /// Registered at init and still nothing posts to it - recoveries are
  /// in-app-history-only - but users who relied on tray copies keep a
  /// stable, re-enablable channel instead of a vanishing one.
  static const String _recoveryChannelId = 'smartcrop_recovery';

  static const AndroidNotificationDetails
  _alertDetails = AndroidNotificationDetails(
    _alertChannelId,
    'Crop alerts',
    channelDescription:
        'Soil moisture, N, P, K and other readings leaving their safe range.',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.recommendation,
    // A cooldown refresh of the same condition replaces the existing tray
    // entry; it should not replay the alert sound.
    onlyAlertOnce: true,
  );

  /// Only used to (re)register the recovery channel at init; no recovery
  /// is ever posted as a tray notification any more.
  static const AndroidNotificationChannel _recoveryChannel =
      AndroidNotificationChannel(
        _recoveryChannelId,
        'Resolved alerts',
        description: 'Readings that returned to their safe range.',
        importance: Importance.defaultImportance,
      );

  /// Initialises the plugin and, on Android 13+ / iOS, asks for the runtime
  /// notification permission. Safe to call more than once.
  ///
  /// [onTap] runs when the user taps a tray notification, which is how the
  /// history screen gets opened from outside the app. Supplied by `main.dart`
  /// so this service stays free of any dependency on a screen.
  ///
  /// Returns false when notifications could not be enabled, which is the
  /// normal outcome on web and the case where the user has permanently
  /// denied the permission.
  Future<bool> init({void Function()? onTap}) async {
    if (_initialized || kIsWeb) return _initialized;

    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      ),
    );

    try {
      await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: onTap == null
            ? null
            : (NotificationResponse response) => onTap(),
      );
      _initialized = true;
      debugPrint('NotificationService: plugin initialized');

      // Register the recovery channel explicitly: it is no longer the
      // destination of any post, but keeping it alive preserves the
      // user's channel-level choice across app updates.
      if (defaultTargetPlatform == TargetPlatform.android && !kIsWeb) {
        try {
          await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.createNotificationChannel(_recoveryChannel);
        } catch (e) {
          debugPrint('NotificationService: recovery channel setup: $e');
        }
      }
    } catch (e) {
      debugPrint('NotificationService: init failed: $e');
      return false;
    }

    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      final granted = await requestPermission();
      debugPrint('NotificationService: permission granted: $granted');
      await _listenForEnabled();
      return granted;
    }
    await _listenForEnabled();
    return true;
  }

  /// Fires [onNotificationsEnabled] when the OS currently allows
  /// notifications: at the end of init (right after the permission request
  /// resolves) and on every app resume. Failures inside the hook must not
  /// break the caller's own flow.
  Future<void> _listenForEnabled() async {
    if (_lifecycleObserver == null && !kIsWeb) {
      _lifecycleObserver = _EnableCheckObserver(_listenForEnabled);
      WidgetsBinding.instance.addObserver(_lifecycleObserver!);
    }
    try {
      if (await areNotificationsEnabled()) {
        await onNotificationsEnabled?.call();
      }
    } catch (e) {
      debugPrint('NotificationService: enabled-hook failed: $e');
    }
  }

  /// Whether the OS currently allows notifications to be shown at all.
  ///
  /// Deliberately separate from [enabled] (our soft mute) and the
  /// (crop, parameter) channels' individual switches, which we cannot read.
  /// Returns false when the platform cannot answer, never throws.
  Future<bool> areNotificationsEnabled() async {
    if (kIsWeb || !_initialized) return false;
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final android = _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        return await android?.areNotificationsEnabled() ?? true;
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final ios = _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >();
        final permissions = await ios?.checkPermissions();
        return permissions?.isEnabled ?? true;
      }
      return true;
    } catch (e) {
      debugPrint('NotificationService: enabled-check failed: $e');
      return false;
    }
  }

  /// Asks for the platform notification permission. Returns the granted
  /// state; `true` when the platform did not report a refusal.
  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final ios = _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >();
        await ios?.requestPermissions(alert: true, badge: true, sound: true);
        return true;
      }
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final granted = await android?.requestNotificationsPermission();
      debugPrint('NotificationService: permission request result: $granted');
      return granted ?? true;
    } catch (e) {
      debugPrint('NotificationService: permission request failed: $e');
      return false;
    }
  }

  /// Stable id for a (crop, parameter) pair, so notifications replace each
  /// other in the shade within one field and never collide across two.
  @visibleForTesting
  static int idFor(String crop, String parameter) =>
      ('$crop|$parameter').hashCode & 0x7fffffff;

  /// Posts one alert, subject to delivery gating and the global limiter,
  /// and records it in the history only when the plugin accepted the post.
  ///
  /// [crop] prefixes the title so a user running several fields can tell the
  /// notifications apart (see `NotificationRecord.fromEvent`).
  ///
  /// Returns true when the notification was actually delivered (the OS
  /// check passed, nothing was already in flight for this condition, and
  /// the plugin `show` completed without error). Returns false when the
  /// post was dropped - not initialized, muted, notifications disabled,
  /// the platform channel turned off, or the same condition already
  /// queued/draining - in which case nothing is queued and no history row
  /// is written.
  Future<bool> showAlert(AlertEvent event, {String? crop}) async {
    if (!_initialized || !enabled) {
      // A muted or unfinished setup makes an event disappear; say why in
      // the log.
      debugPrint(
        'NotificationService: drop '
        '${event.rule.key} (${event.title}): '
        '${!_initialized ? 'not initialized' : 'muted'}',
      );
      return false;
    }

    final blockedBy = await _blockedReason(event);
    if (blockedBy != null) {
      debugPrint(
        'NotificationService: drop ${event.rule.key} (${event.title}): '
        '$blockedBy',
      );
      return false;
    }

    final flightKey = _flightKey(event, crop);
    if (!_inFlight.add(flightKey)) {
      debugPrint(
        'NotificationService: drop ${event.rule.key} (${event.title}): '
        'condition already queued or in flight',
      );
      return false;
    }

    try {
      // Recoveries are decision-support, not interruptions: they land in
      // the in-app history only, with no system tray post, no OS/channel
      // gating and no limiter involvement. A delivery (i.e. the history
      // write succeeded) still starts the monitor's recovered cooldown.
      if (event.resolvedDirection == 'recovered') {
        try {
          await NotificationHistoryService.instance.add(
            NotificationRecord.fromEvent(event, crop: crop),
          );
          return true;
        } catch (e) {
          debugPrint(
            'NotificationService: recovery history write failed '
            '(${event.rule.key}): $e',
          );
          return false;
        }
      }

      final record = NotificationRecord.fromEvent(event, crop: crop);
      final post = _QueuedPost(
        id: idFor(record.crop, event.rule.key),
        title: record.title,
        body: record.body,
        details: NotificationDetails(android: _alertDetails),
        payload: event.rule.key,
        record: record,
      );
      await _post(post);
      return post.delivered;
    } finally {
      _inFlight.remove(flightKey);
    }
  }

  /// Why the post must not be queued, or null when the OS and the channel
  /// state both allow one. Never throws.
  Future<String?> _blockedReason(AlertEvent event) async {
    if (!await areNotificationsEnabled()) {
      return 'notifications disabled';
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      // Recoveries never reach here (history-only path above); check the
      // alert channel only.
      final channels = await android?.getNotificationChannels();
      if (channels == null) return null;
      for (final channel in channels) {
        if (channel.id == _alertChannelId) {
          return channel.importance == Importance.none
              ? 'notification channel disabled'
              : null;
        }
      }
      return null;
    } catch (e) {
      debugPrint('NotificationService: channel check failed: $e');
      return null;
    }
  }

  /// Identifies one condition across evaluations: the cooldown keys and the
  /// in-flight guard agree on (crop, parameter, direction). The gate's pin
  /// wins over a value comparison - see [AlertEvent.resolvedDirection].
  String _flightKey(AlertEvent event, String? crop) =>
      '${crop ?? ''}|${event.rule.key}|'
      '${event.isRecovery ? 'recovered' : event.resolvedDirection}';

  /// Posts a batch, most severe first so the critical reading is the one
  /// the user notices.
  ///
  /// When three or more alert events arrive in the same batch (a multi-
  /// parameter outage - one dead or flapping sensor does this), the tray
  /// gets ONE summary notification instead of a burst, while the history
  /// still receives one row per parameter. Fewer alerts post individually
  /// as before. Recoveries follow their history-only path first.
  ///
  /// Returns the events that were actually delivered, in delivery order.
  /// Undelivered events are *not* enriched or retried here - the caller
  /// (the monitor) keeps them pending.
  Future<List<AlertEvent>> showAll(
    Iterable<AlertEvent> events, {
    String? crop,
  }) async {
    final ordered = events.toList()
      ..sort((a, b) => b.status.weight.compareTo(a.status.weight));
    final recoveries = [
      for (final e in ordered)
        if (e.resolvedDirection == 'recovered') e,
    ];
    final alerts = [
      for (final e in ordered)
        if (e.resolvedDirection != 'recovered') e,
    ];

    final delivered = <AlertEvent>[];
    for (final event in recoveries) {
      if (await showAlert(event, crop: crop)) delivered.add(event);
    }
    if (alerts.isEmpty) return delivered;

    // A summary needs the service really able to post; otherwise fall
    // through to the individual path, whose dropping rules the monitor
    // understands (blocked -> pending, no stamp).
    if (alerts.length >= 3 && _initialized && enabled) {
      final blockedBy = await _blockedReason(alerts.first);
      if (blockedBy == null) {
        final summaryPosted = await _postSummary(alerts, crop: crop);
        if (summaryPosted) {
          // History mirrors the parameters even though the tray showed
          // one row: the cooldown per parameter may stamp and the
          // history keeps its one-entry-per-alarm shape.
          for (final event in alerts) {
            try {
              await NotificationHistoryService.instance.add(
                NotificationRecord.fromEvent(event, crop: crop),
              );
            } catch (e) {
              debugPrint(
                'NotificationService: summary history row failed '
                '(${event.rule.key}): $e',
              );
            }
          }
          delivered.addAll(alerts);
          return delivered;
        }
      }
    }

    for (final event in alerts) {
      if (await showAlert(event, crop: crop)) delivered.add(event);
    }
    return delivered;
  }

  /// The one tray post for a cluster of simultaneous alerts. Returns
  /// whether the plugin accepted the post; per-parameter history rows are
  /// written by the caller ([showAll]).
  Future<bool> _postSummary(List<AlertEvent> alerts, {String? crop}) async {
    final label = crop?.trim() ?? '';
    final first = NotificationRecord.fromEvent(alerts.first, crop: crop);
    final record = NotificationRecord(
      id: '${first.timestamp.microsecondsSinceEpoch}-_summary',
      // Prefix the crop so a user with several fields can tell them apart,
      // exactly like the individual posts' titles; a saved-data batch also
      // gets the saved marker in title and row.
      title: label.isEmpty
          ? '${first.saved ? 'Saved data · ' : ''}Crop alerts: '
                '${alerts.length} parameters need attention'
          : '${first.saved ? 'Saved data · ' : ''}'
                '$label · Crop alerts: ${alerts.length} parameters need attention',
      body:
          '${[for (final e in alerts) e.rule.label].join(', ')} '
          'are out of range.',
      crop: first.crop,
      parameter: '_summary',
      parameterLabel: [for (final e in alerts) e.rule.label].join(', '),
      direction: first.direction,
      severity: first.severity,
      timestamp: first.timestamp,
      saved: first.saved,
    );
    final post = _QueuedPost(
      id: idFor(first.crop, '_summary'),
      title: record.title,
      body: record.body,
      details: NotificationDetails(android: _alertDetails),
      payload: alerts.first.rule.key,
      record: record,
    );
    await _post(post);
    return post.delivered;
  }

  /// Debug/test path: posts one alert immediately through the real record
  /// builder, real plugin and real history write, but straight past the
  /// global limiter queue and with no monitor, cooldown or dwell state
  /// involved. Used by the profile screen's debug actions to verify the
  /// pipeline end to end.
  ///
  /// Unlike [showAlert], failures are rethrown so the caller can show them
  /// to the user, and a repeat post is not replaced quietly (no onlyAlertOnce
  /// shortcut is bypassed - the alert channel behaves as always).
  Future<void> sendTestAlert(AlertEvent event, {String? crop}) async {
    if (!_initialized || !enabled) {
      throw Exception(
        !enabled
            ? 'Notifications are muted (enabled == false)'
            : 'Notifications are not initialized (init failed or not run)',
      );
    }

    final record = NotificationRecord.fromEvent(event, crop: crop);
    debugPrint(
      'NotificationService: test alert '
      'id=${idFor(record.crop, event.rule.key)} "${record.title}"',
    );
    await _plugin.show(
      idFor(record.crop, event.rule.key),
      record.title,
      record.body,
      NotificationDetails(android: _alertDetails),
      payload: event.rule.key,
    );
    await NotificationHistoryService.instance.add(record);
  }

  // ---- limiter ----

  Future<void> _post(_QueuedPost post) {
    _queue.add(post);
    unawaited(_drain());
    // Return when *this* post has been shown, not when the drain decided it
    // may resume - the drain may outlive the caller.
    return post.done.future;
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final readyAt = _lastPostedAt?.add(globalLimiterInterval);
        if (readyAt != null) {
          final now = clock();
          if (now.isBefore(readyAt)) {
            await _waitUntil(readyAt);
            continue;
          }
        }
        final post = _queue.removeAt(0);
        try {
          await _plugin.show(
            post.id,
            post.title,
            post.body,
            post.details,
            payload: post.payload,
          );
          await NotificationHistoryService.instance.add(post.record);
          _postedTimes[post.id] = clock();
          post.delivered = true;
        } catch (e) {
          // A failed notification must never break the sensor stream.
          post.delivered = false;
          debugPrint(
            'NotificationService: show failed for '
            'id=${post.id} "${post.title}": $e',
          );
        }
        _lastPostedAt = clock();
        post.done.complete();
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _waitUntil(DateTime readyAt) {
    final completer = Completer<void>();
    final wait = readyAt.difference(clock());
    if (wait <= Duration.zero) {
      completer.complete();
      return completer.future;
    }
    scheduleImpl(wait, completer.complete);
    return completer.future;
  }

  // ---- test hooks ----

  @visibleForTesting
  int get pendingPostCount => _queue.length;

  /// True once the plugin actually displayed the id, and when.
  @visibleForTesting
  Map<int, DateTime> get postedTimes => Map.of(_postedTimes);

  /// Waits until the limiter queue is empty.
  @visibleForTesting
  Future<void> flushPosts() async {
    while (_queue.isNotEmpty || _draining) {
      if (_draining) {
        // A live drain owns the queue. Let it make progress before re-check.
        await Future<void>.delayed(Duration.zero);
        continue;
      }
      await _drain();
    }
  }

  @visibleForTesting
  void resetForTest() {
    _queue.clear();
    _lastPostedAt = null;
    _postedTimes.clear();
    _inFlight.clear();
  }
}

class _QueuedPost {
  final int id;
  final String title;
  final String body;
  final NotificationDetails details;
  final String payload;
  final NotificationRecord record;
  final Completer<void> done = Completer<void>();

  /// Set by the drain: true when the plugin accepted the post, false on a
  /// failed or skipped show.
  bool delivered = false;

  _QueuedPost({
    required this.id,
    required this.title,
    required this.body,
    required this.details,
    required this.payload,
    required this.record,
  });
}

/// Re-checks availability when the app comes back to the foreground, so
/// pending alert deliveries ship as soon as the OS allows them again.
class _EnableCheckObserver extends WidgetsBindingObserver {
  _EnableCheckObserver(this.onResumed);

  final Future<void> Function() onResumed;

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.resumed) {
      await onResumed();
    }
  }
}
