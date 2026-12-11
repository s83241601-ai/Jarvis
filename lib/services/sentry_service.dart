import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import 'personality_service.dart';
import 'settings_service.dart';
import 'telegram_service.dart';
import 'voice_service.dart';

/// One motion event: the phone was lifted or moved.
class SentryAlert {
  final DateTime time;
  final String frontBase64;
  final String backBase64;
  final String frontPath;
  final String backPath;
  final bool gallerySaved;
  final double delta;

  const SentryAlert({
    required this.time,
    this.frontBase64 = '',
    this.backBase64 = '',
    this.frontPath = '',
    this.backPath = '',
    this.gallerySaved = false,
    this.delta = 0,
  });

  bool get hasFront => frontBase64.isNotEmpty || frontPath.isNotEmpty;
  bool get hasBack => backBase64.isNotEmpty || backPath.isNotEmpty;

  List<String> get photoPaths => [
    if (frontPath.isNotEmpty) frontPath,
    if (backPath.isNotEmpty) backPath,
  ];

  String get cameraSummary {
    if (hasFront && hasBack) return 'front and back photos';
    if (hasFront) return 'front photo only';
    if (hasBack) return 'back photo only';
    return 'no photo (camera busy or blocked)';
  }

  /// Parses the native payload. Missing back-camera data is allowed.
  static SentryAlert fromArgs(Map? args) {
    final stamp = (args?['timestamp'] as num?)?.toInt() ?? 0;
    return SentryAlert(
      time: stamp > 0
          ? DateTime.fromMillisecondsSinceEpoch(stamp)
          : DateTime.now(),
      frontBase64:
          args?['frontBase64']?.toString() ?? args?['base64']?.toString() ?? '',
      backBase64: args?['backBase64']?.toString() ?? '',
      frontPath:
          args?['frontPath']?.toString() ?? args?['path']?.toString() ?? '',
      backPath: args?['backPath']?.toString() ?? '',
      gallerySaved: args?['gallerySaved'] == true,
      delta: (args?['delta'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// Tactical Sentry Mode Anti-Theft Watchdog.
///
/// Flow:
///  1. Say "Jarvis, keep my phone safe" or "activate sentry protocol".
///  2. The native accelerometer watcher detects a lift or movement.
///  3. The front camera takes a photo, then the back camera takes a photo.
///  4. Both photos are saved in Pictures/JARVIS Sentry on the phone.
///  5. The alert goes to Telegram if a chat is paired, and to WhatsApp
///     through the Android share sheet.
///
/// Honest limits:
///  - WhatsApp has no public way for an app to post to a personal chat in the
///    background. The share sheet opens and the user picks the chat and taps
///    send. When the screen is locked, the photos wait in the alert list.
///  - The front and back cameras cannot open at the same moment. JARVIS takes
///    one, waits, then takes the other, so one frame can be blurry.
///  - A phone in a pocket, in a bag, or on a washing machine can trigger false
///    movement alerts. There is a 6 second cooldown between alerts.
class SentryService extends ChangeNotifier {
  SentryService._();
  static final SentryService instance = SentryService._();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  bool _isArmed = false;
  bool get isArmed => _isArmed;

  bool _breachDetected = false;
  bool get breachDetected => _breachDetected;

  String? _lastBreachPhotoBase64;
  String? get lastBreachPhotoBase64 => _lastBreachPhotoBase64;

  DateTime? _lastBreachTime;
  DateTime? get lastBreachTime => _lastBreachTime;

  final List<SentryAlert> _alerts = [];
  List<SentryAlert> get alerts => List.unmodifiable(_alerts);
  SentryAlert? get lastAlert => _alerts.isEmpty ? null : _alerts.first;

  /// Handles incoming native sentry call dispatched by [NativeBridgeService].
  Future<void> handleNativeCall(MethodCall call) async {
    if (call.method == 'onSentryMovementDetected') {
      await _handleBreach(SentryAlert.fromArgs(call.arguments as Map?));
    }
  }

  Future<bool> armSentry() async {
    try {
      final success =
          await _channel.invokeMethod<bool>('startSentryMode') ?? false;
      _isArmed = success;
      _breachDetected = false;
      notifyListeners();

      if (success) {
        final msg = PersonalityService.instance.getSentryAck(arm: true);
        await VoiceService.instance.speak(
          '$msg I will take a front photo, then a back photo, and save both '
          'to your gallery. Say "sentry alert" to send them on WhatsApp.',
        );
      }
      return success;
    } catch (e) {
      debugPrint('[SentryService] Arm failed: $e');
      _isArmed = false;
      notifyListeners();
      return false;
    }
  }

  Future<bool> disarmSentry() async {
    try {
      await _channel.invokeMethod('stopSentryMode');
    } catch (e) {
      debugPrint('[SentryService] stopSentryMode channel warning: $e');
    }
    _isArmed = false;
    _breachDetected = false;
    notifyListeners();

    final msg = PersonalityService.instance.getSentryAck(arm: false);
    await VoiceService.instance.speak(msg);
    return true;
  }

  Future<void> toggleSentry() async {
    if (_isArmed) {
      await disarmSentry();
    } else {
      await armSentry();
    }
  }

  Future<void> _handleBreach(SentryAlert alert) async {
    if (!_isArmed) return;
    _breachDetected = true;
    _lastBreachPhotoBase64 = alert.frontBase64.isNotEmpty
        ? alert.frontBase64
        : null;
    _lastBreachTime = alert.time;
    _alerts.insert(0, alert);
    if (_alerts.length > 10) _alerts.removeRange(10, _alerts.length);
    notifyListeners();

    HapticFeedback.heavyImpact();

    // 1. Vocal deterrence
    unawaited(
      VoiceService.instance.speak(
        'Security violation detected. Front and back photos captured and logged.',
      ),
    );

    // 2. Telegram, when the owner chat is paired.
    final settings = SettingsService.instance;
    final ownerChat = settings.telegramOwnerChatId;
    if (ownerChat.isNotEmpty) {
      final timeFormatted = DateFormat(
        'yyyy-MM-dd HH:mm:ss',
      ).format(alert.time);
      final caption =
          '🚨 *J.A.R.V.I.S. SENTRY ALERT*\n'
          '⚠️ *Unauthorized Movement Detected!*\n'
          '⏱ *Timestamp*: $timeFormatted\n'
          '📷 *Cameras*: ${alert.cameraSummary}\n'
          '🛡 *Status*: Photos saved in Pictures/JARVIS Sentry.';
      try {
        if (alert.frontBase64.isNotEmpty) {
          await TelegramService.instance.sendPhoto(
            ownerChat,
            alert.frontBase64,
            caption: caption,
          );
        } else {
          await TelegramService.instance.sendMessage(ownerChat, caption);
        }
        if (alert.backBase64.isNotEmpty) {
          await TelegramService.instance.sendPhoto(
            ownerChat,
            alert.backBase64,
            caption: 'Back camera view, sir.',
          );
        }
      } catch (e) {
        debugPrint('[SentryService] Telegram alert failed: $e');
      }
    }

    // 3. WhatsApp. The share sheet cannot run while the app is in the
    // background, so only try when the app is open.
    final appOpen =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (appOpen) {
      unawaited(sendAlertOnWhatsApp(alert));
    }
  }

  /// Opens the Android share sheet with both photos. The user picks WhatsApp.
  Future<String> sendAlertOnWhatsApp([SentryAlert? alert]) async {
    final target = alert ?? lastAlert;
    if (target == null) {
      return 'There is no sentry alert yet, sir.';
    }
    final timeFormatted = DateFormat(
      'dd MMM yyyy, HH:mm:ss',
    ).format(target.time);
    final text =
        'JARVIS SENTRY ALERT\n'
        'Phone lifted at $timeFormatted.\n'
        'Cameras: ${target.cameraSummary}.\n'
        'Saved in Pictures/JARVIS Sentry.';

    final files = <XFile>[];
    for (final path in target.photoPaths) {
      try {
        if (File(path).existsSync()) files.add(XFile(path));
      } catch (_) {}
    }

    try {
      await SharePlus.instance.share(
        ShareParams(
          files: files.isEmpty ? const [] : files,
          text: text,
          subject: 'JARVIS Sentry alert',
        ),
      );
      if (files.isEmpty) {
        return 'No photo file found, sir, so I shared the alert text only.';
      }
      return 'Share sheet open, sir. Pick WhatsApp and send.';
    } catch (e) {
      debugPrint('[SentryService] WhatsApp share failed: $e');
      return 'I could not open the share sheet, sir. The photos are in '
          'Pictures/JARVIS Sentry.';
    }
  }

  /// Handles "sentry alert" / "send sentry photos on whatsapp".
  Future<String> handleVoiceCommand(String text) async {
    final lower = text.toLowerCase();
    if (lower.contains('disarm') ||
        lower.contains('stop') ||
        lower.contains('turn off') ||
        lower.contains('off')) {
      await disarmSentry();
      return 'Sentry disarmed, sir.';
    }
    if (lower.contains('whatsapp') ||
        lower.contains('send') ||
        lower.contains('alert') ||
        lower.contains('photo') ||
        lower.contains('picture')) {
      return sendAlertOnWhatsApp();
    }
    if (lower.contains('status') || lower.contains('armed')) {
      return _isArmed
          ? 'Sentry is armed, sir. ${_alerts.length} alerts recorded.'
          : 'Sentry is not armed, sir.';
    }
    final armed = await armSentry();
    return armed
        ? 'Sentry is armed, sir.'
        : 'I could not arm the motion sensor, sir.';
  }

  void clearAlerts() {
    _alerts.clear();
    _breachDetected = false;
    _lastBreachPhotoBase64 = null;
    notifyListeners();
  }
}
