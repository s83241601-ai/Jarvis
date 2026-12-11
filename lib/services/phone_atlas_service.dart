import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'permission_manager_service.dart';
import 'screen_automation_service.dart';

/// A known Android settings page that JARVIS can find and open.
class AtlasSetting {
  final String key;
  final String title;
  final String category;
  final String description;
  final List<String> keywords;

  /// Token understood by the native `openSettingsPage` bridge.
  final String page;

  const AtlasSetting({
    required this.key,
    required this.title,
    required this.category,
    required this.description,
    required this.keywords,
    required this.page,
  });

  String get searchBlob =>
      '$title $category $description ${keywords.join(' ')}'.toLowerCase();

  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title,
    'category': category,
    'description': description,
    'page': page,
    'openedAt': DateTime.now().toIso8601String(),
  };
}

/// One element read from the live screen.
class AtlasElement {
  final String label;
  final String type;
  final String action;
  final int x;
  final int y;

  const AtlasElement({
    required this.label,
    required this.type,
    required this.action,
    required this.x,
    required this.y,
  });

  Map<String, dynamic> toJson() => {
    'label': label,
    'type': type,
    'action': action,
    'x': x,
    'y': y,
  };

  factory AtlasElement.fromJson(Map<String, dynamic> map) => AtlasElement(
    label: '${map['label'] ?? ''}',
    type: '${map['type'] ?? 'View'}',
    action: '${map['action'] ?? 'tap'}',
    x: (map['x'] as num?)?.toInt() ?? 0,
    y: (map['y'] as num?)?.toInt() ?? 0,
  );
}

/// A saved map of one application screen.
class ScreenAtlasEntry {
  final String packageName;
  final String appName;
  final String title;
  final List<AtlasElement> elements;
  final DateTime capturedAt;

  const ScreenAtlasEntry({
    required this.packageName,
    required this.appName,
    required this.title,
    required this.elements,
    required this.capturedAt,
  });

  Map<String, dynamic> toJson() => {
    'package': packageName,
    'app': appName,
    'title': title,
    'capturedAt': capturedAt.toIso8601String(),
    'elements': elements.map((e) => e.toJson()).toList(),
  };

  factory ScreenAtlasEntry.fromJson(Map<String, dynamic> map) =>
      ScreenAtlasEntry(
        packageName: '${map['package'] ?? ''}',
        appName: '${map['app'] ?? ''}',
        title: '${map['title'] ?? ''}',
        capturedAt: DateTime.tryParse('${map['capturedAt']}') ?? DateTime.now(),
        elements: ((map['elements'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => AtlasElement.fromJson(m.cast<String, dynamic>()))
            .toList(),
      );
}

/// A linked record in the phone knowledge atlas.
class AtlasKnowledge {
  final String id;
  final String title;
  final String body;
  final List<String> tags;
  final List<String> links;
  final DateTime createdAt;

  const AtlasKnowledge({
    required this.id,
    required this.title,
    required this.body,
    required this.tags,
    required this.links,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'tags': tags,
    'links': links,
    'createdAt': createdAt.toIso8601String(),
  };

  factory AtlasKnowledge.fromJson(Map<String, dynamic> map) => AtlasKnowledge(
    id: '${map['id'] ?? ''}',
    title: '${map['title'] ?? ''}',
    body: '${map['body'] ?? ''}',
    tags: ((map['tags'] as List?) ?? const []).map((t) => '$t').toList(),
    links: ((map['links'] as List?) ?? const []).map((t) => '$t').toList(),
    createdAt: DateTime.tryParse('${map['createdAt']}') ?? DateTime.now(),
  );
}

/// One phone operation recorded for the operation history.
class AtlasOperation {
  final String action;
  final String detail;
  final DateTime at;
  const AtlasOperation({
    required this.action,
    required this.detail,
    required this.at,
  });

  Map<String, dynamic> toJson() => {
    'action': action,
    'detail': detail,
    'at': at.toIso8601String(),
  };

  factory AtlasOperation.fromJson(Map<String, dynamic> map) => AtlasOperation(
    action: '${map['action'] ?? ''}',
    detail: '${map['detail'] ?? ''}',
    at: DateTime.tryParse('${map['at']}') ?? DateTime.now(),
  );
}

/// JARVIS PHONE ATLAS.
///
/// Builds and keeps four connected phone knowledge systems:
///  - Screen Atlas: maps of screens seen through the accessibility service.
///  - Settings Atlas: a searchable catalog of Android settings pages.
///  - App Atlas: inventory of installed applications and their features.
///  - Knowledge Atlas: linked notes about phone operations, settings and apps.
///
/// All data stays in SharedPreferences on the device.
class PhoneAtlasService extends ChangeNotifier {
  PhoneAtlasService._();
  static final PhoneAtlasService instance = PhoneAtlasService._();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  static const String _screensKey = 'atlas_screens_v1';
  static const String _knowledgeKey = 'atlas_knowledge_v1';
  static const String _operationsKey = 'atlas_operations_v1';
  static const String _scanKey = 'atlas_last_scan_v1';

  SharedPreferences? _prefs;
  bool _ready = false;

  final Map<String, ScreenAtlasEntry> _screens = {};
  final List<AtlasKnowledge> _knowledge = [];
  final List<AtlasOperation> _operations = [];
  Map<String, dynamic> _lastDeviceProfile = {};
  DateTime? _lastScanAt;

  bool get isReady => _ready;
  List<ScreenAtlasEntry> get screens =>
      _screens.values.toList()
        ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
  List<AtlasKnowledge> get knowledge => List.unmodifiable(_knowledge);
  List<AtlasOperation> get operations => List.unmodifiable(_operations);
  Map<String, dynamic> get lastDeviceProfile =>
      Map.unmodifiable(_lastDeviceProfile);
  DateTime? get lastScanAt => _lastScanAt;

  // ------------------------------------------------------------------
  // Settings Atlas — curated catalog of real Android settings pages
  // ------------------------------------------------------------------

  static const List<AtlasSetting> settings = [
    AtlasSetting(
      key: 'wifi',
      title: 'Wi-Fi',
      category: 'Connectivity',
      description:
          'Turn Wi-Fi on or off, pick a network, change saved networks.',
      keywords: ['wifi', 'wireless', 'network', 'internet', 'ssid', 'router'],
      page: 'wifi',
    ),
    AtlasSetting(
      key: 'bluetooth',
      title: 'Bluetooth',
      category: 'Connectivity',
      description: 'Pair headphones, watches, speakers and other devices.',
      keywords: ['pair', 'earbuds', 'headset', 'device', 'wireless'],
      page: 'bluetooth',
    ),
    AtlasSetting(
      key: 'mobile_data',
      title: 'Mobile data',
      category: 'Connectivity',
      description: 'Control cellular data, roaming and data limits.',
      keywords: ['sim', 'carrier', '4g', '5g', 'internet', 'data'],
      page: 'mobile_data',
    ),
    AtlasSetting(
      key: 'hotspot',
      title: 'Hotspot and tethering',
      category: 'Connectivity',
      description: 'Share the phone connection over Wi-Fi or USB.',
      keywords: ['tether', 'share', 'portable', 'usb', 'wifi hotspot'],
      page: 'hotspot',
    ),
    AtlasSetting(
      key: 'vpn',
      title: 'VPN',
      category: 'Connectivity',
      description: 'View and configure virtual private network profiles.',
      keywords: ['proxy', 'privacy', 'tunnel', 'secure'],
      page: 'vpn',
    ),
    AtlasSetting(
      key: 'airplane',
      title: 'Airplane mode',
      category: 'Connectivity',
      description: 'Stop all wireless radios for flights.',
      keywords: ['flight', 'offline', 'radio', 'network'],
      page: 'airplane',
    ),
    AtlasSetting(
      key: 'data_usage',
      title: 'Data usage',
      category: 'Connectivity',
      description: 'See data used per app and set a monthly limit.',
      keywords: ['mobile data', 'limit', 'usage', 'quota'],
      page: 'data_usage',
    ),
    AtlasSetting(
      key: 'display',
      title: 'Display',
      category: 'Display',
      description: 'Brightness, dark theme, refresh rate and display options.',
      keywords: ['screen', 'brightness', 'dark mode', 'theme', 'refresh'],
      page: 'display',
    ),
    AtlasSetting(
      key: 'screen_timeout',
      title: 'Screen timeout',
      category: 'Display',
      description: 'Set how long the screen stays on without input.',
      keywords: ['sleep', 'turn off', 'screen', 'lock'],
      page: 'screen_timeout',
    ),
    AtlasSetting(
      key: 'font_size',
      title: 'Font size and display size',
      category: 'Display',
      description: 'Make text or items on the screen larger or smaller.',
      keywords: ['text', 'zoom', 'accessibility', 'size'],
      page: 'font_size',
    ),
    AtlasSetting(
      key: 'auto_rotate',
      title: 'Auto-rotate screen',
      category: 'Display',
      description: 'Allow the screen to rotate when the phone turns.',
      keywords: ['rotation', 'orientation', 'portrait', 'landscape'],
      page: 'auto_rotate',
    ),
    AtlasSetting(
      key: 'sound',
      title: 'Sound and vibration',
      category: 'Audio',
      description: 'Ringtone, volume, vibration and sound effects.',
      keywords: ['volume', 'ringtone', 'vibrate', 'media', 'audio'],
      page: 'sound',
    ),
    AtlasSetting(
      key: 'do_not_disturb',
      title: 'Do Not Disturb',
      category: 'Notifications',
      description: 'Silence calls and alerts for a chosen time.',
      keywords: ['silent', 'dnd', 'mute', 'quiet', 'focus'],
      page: 'do_not_disturb',
    ),
    AtlasSetting(
      key: 'notifications',
      title: 'Notifications',
      category: 'Notifications',
      description: 'Manage app notification channels and history.',
      keywords: ['alerts', 'channel', 'popup', 'banner'],
      page: 'notifications',
    ),
    AtlasSetting(
      key: 'battery',
      title: 'Battery',
      category: 'Power',
      description: 'Battery level, usage and charging information.',
      keywords: ['charge', 'power', 'drain', 'percentage'],
      page: 'battery',
    ),
    AtlasSetting(
      key: 'battery_saver',
      title: 'Battery saver',
      category: 'Power',
      description: 'Limit background work to make the battery last longer.',
      keywords: ['power saving', 'endurance', 'saver'],
      page: 'battery_saver',
    ),
    AtlasSetting(
      key: 'storage',
      title: 'Storage',
      category: 'Storage',
      description: 'See free space and what uses internal storage.',
      keywords: ['memory', 'space', 'files', 'clean', 'disk'],
      page: 'storage',
    ),
    AtlasSetting(
      key: 'apps',
      title: 'Apps',
      category: 'Apps',
      description: 'List installed apps, open app info and uninstall apps.',
      keywords: ['applications', 'installed', 'uninstall', 'manage'],
      page: 'apps',
    ),
    AtlasSetting(
      key: 'default_apps',
      title: 'Default apps',
      category: 'Apps',
      description: 'Choose the default browser, dialer, SMS app and more.',
      keywords: ['default', 'browser', 'dialer', 'launcher', 'open with'],
      page: 'default_apps',
    ),
    AtlasSetting(
      key: 'app_notifications',
      title: 'App notifications',
      category: 'Apps',
      description: 'Turn notifications on or off for each app.',
      keywords: ['alerts', 'channels', 'silence app'],
      page: 'app_notifications',
    ),
    AtlasSetting(
      key: 'usage_access',
      title: 'Usage access',
      category: 'Privacy',
      description: 'Allow apps to read app usage history.',
      keywords: ['usage stats', 'app history', 'permission'],
      page: 'usage_access',
    ),
    AtlasSetting(
      key: 'location',
      title: 'Location',
      category: 'Privacy',
      description: 'Location on/off, mode and recent access by apps.',
      keywords: ['gps', 'permission', 'maps', 'tracking'],
      page: 'location',
    ),
    AtlasSetting(
      key: 'privacy',
      title: 'Privacy dashboard',
      category: 'Privacy',
      description: 'See which apps used camera, microphone and location.',
      keywords: ['permission', 'camera', 'microphone', 'sensors'],
      page: 'privacy',
    ),
    AtlasSetting(
      key: 'permissions',
      title: 'Permission manager',
      category: 'Privacy',
      description: 'Review app permissions by type.',
      keywords: ['permission', 'allow', 'deny', 'camera', 'mic'],
      page: 'permissions',
    ),
    AtlasSetting(
      key: 'security',
      title: 'Security',
      category: 'Security',
      description: 'Screen lock, biometrics and device security status.',
      keywords: ['lock', 'fingerprint', 'face', 'pin', 'pattern'],
      page: 'security',
    ),
    AtlasSetting(
      key: 'device_admin',
      title: 'Device admin apps',
      category: 'Security',
      description: 'Review apps with device administrator rights.',
      keywords: ['admin', 'administrator', 'security', 'management'],
      page: 'device_admin',
    ),
    AtlasSetting(
      key: 'unknown_sources',
      title: 'Install unknown apps',
      category: 'Security',
      description: 'Control which apps may install other apps.',
      keywords: ['sideload', 'apk', 'install', 'sources'],
      page: 'unknown_sources',
    ),
    AtlasSetting(
      key: 'accessibility',
      title: 'Accessibility',
      category: 'Accessibility',
      description: 'Screen readers, magnification and accessibility services.',
      keywords: ['magnifier', 'talkback', 'service', 'vision'],
      page: 'accessibility',
    ),
    AtlasSetting(
      key: 'captioning',
      title: 'Live Caption',
      category: 'Accessibility',
      description: 'Show captions for speech and sound on the device.',
      keywords: ['subtitle', 'caption', 'hearing'],
      page: 'captioning',
    ),
    AtlasSetting(
      key: 'overlay',
      title: 'Display over other apps',
      category: 'Special access',
      description: 'Allow an app to draw over other apps.',
      keywords: ['overlay', 'floating', 'bubble', 'draw over'],
      page: 'overlay',
    ),
    AtlasSetting(
      key: 'notification_listener',
      title: 'Notification access',
      category: 'Special access',
      description: 'Allow an app to read notifications.',
      keywords: ['listener', 'notification', 'inbox'],
      page: 'notification_listener',
    ),
    AtlasSetting(
      key: 'battery_optimization',
      title: 'Battery optimization',
      category: 'Special access',
      description: 'Stop Android from restricting an app in the background.',
      keywords: ['background', 'unrestricted', 'doze'],
      page: 'battery_optimization',
    ),
    AtlasSetting(
      key: 'language',
      title: 'Language and input',
      category: 'System',
      description: 'Change device language, keyboard and text input.',
      keywords: ['keyboard', 'hindi', 'english', 'language', 'input'],
      page: 'language',
    ),
    AtlasSetting(
      key: 'keyboard',
      title: 'On-screen keyboard',
      category: 'System',
      description: 'Pick the keyboard app and its settings.',
      keywords: ['gboard', 'typing', 'input', 'keyboard'],
      page: 'keyboard',
    ),
    AtlasSetting(
      key: 'date_time',
      title: 'Date and time',
      category: 'System',
      description: 'Set automatic time, time zone and clock format.',
      keywords: ['clock', 'time zone', 'automatic', '24 hour'],
      page: 'date_time',
    ),
    AtlasSetting(
      key: 'accounts',
      title: 'Accounts',
      category: 'System',
      description: 'Manage Google and other signed-in accounts and sync.',
      keywords: ['google', 'sync', 'sign in', 'account'],
      page: 'accounts',
    ),
    AtlasSetting(
      key: 'system_update',
      title: 'System update',
      category: 'System',
      description: 'Check for Android security and system updates.',
      keywords: ['update', 'ota', 'upgrade', 'patch'],
      page: 'system_update',
    ),
    AtlasSetting(
      key: 'developer',
      title: 'Developer options',
      category: 'System',
      description: 'USB debugging, animation scale and developer tools.',
      keywords: ['adb', 'debug', 'usb', 'developer'],
      page: 'developer',
    ),
    AtlasSetting(
      key: 'cast',
      title: 'Cast screen',
      category: 'Connectivity',
      description: 'Mirror the screen to a TV or display.',
      keywords: ['chromecast', 'mirror', 'tv', 'display'],
      page: 'cast',
    ),
    AtlasSetting(
      key: 'nfc',
      title: 'NFC and contactless payments',
      category: 'Connectivity',
      description: 'Turn NFC on or off and manage payment apps.',
      keywords: ['tap to pay', 'google pay', 'nfc'],
      page: 'nfc',
    ),
    AtlasSetting(
      key: 'print',
      title: 'Printing',
      category: 'System',
      description: 'Add and manage printer services.',
      keywords: ['printer', 'print service', 'document'],
      page: 'print',
    ),
  ];

  // ------------------------------------------------------------------
  // Lifecycle and storage
  // ------------------------------------------------------------------

  Future<void> init() async {
    if (_ready) return;
    _prefs = await SharedPreferences.getInstance();
    _load();
    _ready = true;
    notifyListeners();
  }

  void _load() {
    final p = _prefs;
    if (p == null) return;

    try {
      final raw = p.getString(_screensKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final entry = ScreenAtlasEntry.fromJson(
              item.cast<String, dynamic>(),
            );
            _screens[entry.packageName.isEmpty
                    ? entry.title
                    : entry.packageName] =
                entry;
          }
        }
      }
    } catch (_) {}

    try {
      final raw = p.getString(_knowledgeKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _knowledge
            ..clear()
            ..addAll(
              decoded.whereType<Map>().map(
                (m) => AtlasKnowledge.fromJson(m.cast<String, dynamic>()),
              ),
            );
        }
      }
    } catch (_) {}

    try {
      final raw = p.getString(_operationsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _operations
            ..clear()
            ..addAll(
              decoded.whereType<Map>().map(
                (m) => AtlasOperation.fromJson(m.cast<String, dynamic>()),
              ),
            );
        }
      }
    } catch (_) {}

    try {
      final raw = p.getString(_scanKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _lastDeviceProfile = decoded.cast<String, dynamic>();
          _lastScanAt = DateTime.tryParse('${decoded['scannedAt']}');
        }
      }
    } catch (_) {}
  }

  Future<void> _saveScreens() async {
    final p = _prefs;
    if (p == null) return;
    // Keep the map small: newest 60 screens only.
    final entries = screens.take(60).toList();
    await p.setString(
      _screensKey,
      jsonEncode(entries.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveKnowledge() async {
    await _prefs?.setString(
      _knowledgeKey,
      jsonEncode(_knowledge.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveOperations() async {
    final kept = _operations.take(80).toList();
    await _prefs?.setString(
      _operationsKey,
      jsonEncode(kept.map((e) => e.toJson()).toList()),
    );
  }

  void _record(String action, String detail) {
    _operations.insert(
      0,
      AtlasOperation(action: action, detail: detail, at: DateTime.now()),
    );
    if (_operations.length > 80) {
      _operations.removeRange(80, _operations.length);
    }
    _saveOperations();
  }

  // ------------------------------------------------------------------
  // Settings Atlas operations
  // ------------------------------------------------------------------

  /// Ranked search across the settings catalog. Empty query returns all.
  List<AtlasSetting> searchSettings(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return settings;

    final tokens = q
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length > 1)
        .toList();
    // Compare with punctuation removed so "wi-fi" matches "wifi".
    String norm(String value) =>
        value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
    final nq = norm(q);

    int score(AtlasSetting s) {
      final title = norm(s.title);
      var value = 0;
      if (title == nq) value += 100;
      if (title.startsWith(nq)) value += 40;
      if (title.contains(nq)) value += 25;
      if (norm(s.category).contains(nq)) value += 12;
      if (s.keywords.any((k) => norm(k) == nq)) value += 30;
      for (final t in tokens) {
        if (title.contains(t)) value += 8;
        if (s.keywords.any((k) => k.contains(t))) value += 6;
        if (s.description.toLowerCase().contains(t)) value += 3;
      }
      return value;
    }

    final ranked = settings.where((s) => score(s) > 0).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    return ranked;
  }

  AtlasSetting? findSetting(String query) {
    final results = searchSettings(query);
    return results.isEmpty ? null : results.first;
  }

  /// Opens a settings page through the native bridge.
  /// Returns a short human-readable result message.
  Future<String> openSetting(AtlasSetting setting) async {
    try {
      final ok =
          await _channel.invokeMethod<bool>('openSettingsPage', {
            'page': setting.page,
          }) ??
          false;
      if (ok) {
        _record('open_setting', '${setting.title} (${setting.category})');
        return 'Opened ${setting.title}.';
      }
    } catch (_) {}
    return 'Could not open ${setting.title}. Open Settings and go to ${setting.category}.';
  }

  /// Opens the system app-info page for [packageName].
  Future<bool> openAppInfo(String packageName) async {
    try {
      final ok =
          await _channel.invokeMethod<bool>('openPackageSettings', {
            'package': packageName,
          }) ??
          false;
      if (ok) _record('open_app_info', packageName);
      return ok;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------
  // Screen Atlas
  // ------------------------------------------------------------------

  /// Reads the live accessibility tree and returns a compact element list.
  Future<List<ScreenNode>> readScreen() async {
    try {
      return await ScreenAutomationService.instance.dumpScreen();
    } catch (_) {
      return const [];
    }
  }

  Future<String?> foregroundPackage() async {
    try {
      return await _channel.invokeMethod<String>('getForegroundPackage');
    } catch (_) {
      return null;
    }
  }

  Future<String> appLabelFor(String? packageName) async {
    if (packageName == null || packageName.isEmpty) return 'Current screen';
    try {
      final apps = await AppLauncherService.instance.installedApps();
      for (final app in apps) {
        if (app.packageName == packageName) return app.name;
      }
    } catch (_) {}
    return packageName;
  }

  /// Captures the current screen into the Screen Atlas.
  Future<ScreenAtlasEntry?> captureScreen() async {
    final nodes = await readScreen();
    if (nodes.isEmpty) return null;

    final pkg = await foregroundPackage() ?? '';
    final appName = await appLabelFor(pkg);
    final elements = <AtlasElement>[];

    for (final n in nodes) {
      if (!n.hasLabel && !n.isInteractive) continue;
      final label = n.label.trim();
      if (label.isEmpty && !n.isInteractive) continue;
      final action = n.isEditable
          ? 'type'
          : n.isScrollable && !n.isClickable
          ? 'scroll'
          : 'tap';
      elements.add(
        AtlasElement(
          label: label.isEmpty ? '${n.shortClass} control' : label,
          type: n.shortClass,
          action: action,
          x: n.centerX,
          y: n.centerY,
        ),
      );
      if (elements.length >= 80) break;
    }

    final title = _guessScreenTitle(nodes, appName);
    final entry = ScreenAtlasEntry(
      packageName: pkg.isEmpty ? appName : pkg,
      appName: appName,
      title: title,
      elements: elements,
      capturedAt: DateTime.now(),
    );

    _screens[entry.packageName] = entry;
    if (_screens.length > 60) {
      final oldest = _screens.values.toList()
        ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
      _screens.remove(oldest.first.packageName);
    }
    await _saveScreens();
    _record('capture_screen', '$appName — $title');
    notifyListeners();
    return entry;
  }

  String _guessScreenTitle(List<ScreenNode> nodes, String fallback) {
    for (final n in nodes.take(12)) {
      final label = n.label.trim();
      if (label.length >= 3 &&
          label.length <= 48 &&
          !n.isEditable &&
          !n.isScrollable) {
        return label;
      }
    }
    return fallback;
  }

  /// What the current screen can do, as a step list.
  List<String> currentScreenActions(List<ScreenNode> nodes) {
    final actions = <String>[];
    for (final n in nodes) {
      if (!n.isInteractive || !n.isEnabled) continue;
      final label = n.label.trim();
      if (label.isEmpty) continue;
      if (n.isEditable) {
        actions.add('Type in "$label".');
      } else if (n.isCheckable) {
        actions.add('Toggle "$label".');
      } else if (n.isScrollable && !n.isClickable) {
        actions.add('Scroll the "$label" area.');
      } else {
        actions.add('Tap "$label".');
      }
      if (actions.length >= 12) break;
    }
    if (actions.isEmpty) {
      actions.add('No controls are readable on this screen.');
    }
    return actions;
  }

  /// Full spoken-style report of the visible screen.
  Future<String> inspectScreen() async {
    final entry = await captureScreen();
    if (entry == null) {
      return 'I cannot read this screen, sir. Turn on the accessibility service first.';
    }
    final actions = currentScreenActions(await readScreen());
    final buffer = StringBuffer()
      ..writeln('Screen: ${entry.title} — ${entry.appName}')
      ..writeln('Interactive elements: ${entry.elements.length}')
      ..writeln('Available actions:');
    for (final a in actions) {
      buffer.writeln('- $a');
    }
    return buffer.toString().trimRight();
  }

  ScreenAtlasEntry? screenMapFor(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    for (final e in screens) {
      if (e.packageName.toLowerCase() == q ||
          e.appName.toLowerCase() == q ||
          e.title.toLowerCase().contains(q)) {
        return e;
      }
    }
    return null;
  }

  // ------------------------------------------------------------------
  // App Atlas
  // ------------------------------------------------------------------

  /// Finds the best installed app for a task description.
  Future<String> recommendApp(String task) async {
    final tokens = task
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length > 2)
        .toSet();
    if (tokens.isEmpty) return 'Tell me the task and I will pick an app.';

    final taskAppHints = <String, List<String>>{
      'message': ['whatsapp', 'messages', 'telegram', 'signal'],
      'text': ['messages', 'whatsapp'],
      'call': ['phone', 'dialer', 'contacts'],
      'email': ['gmail', 'outlook', 'mail'],
      'photo': ['photos', 'gallery', 'camera'],
      'video': ['youtube', 'photos', 'player'],
      'music': ['youtube music', 'spotify', 'music'],
      'map': ['maps', 'waze'],
      'ride': ['uber', 'ola', 'rapido'],
      'pay': ['pay', 'phonepe', 'wallet', 'bank'],
      'note': ['keep', 'notes'],
      'file': ['files', 'documents'],
      'browse': ['chrome', 'firefox', 'browser'],
      'shop': ['amazon', 'flipkart', 'store'],
    };

    final hints = <String>{};
    for (final entry in taskAppHints.entries) {
      if (tokens.any((t) => t.startsWith(entry.key))) {
        hints.addAll(entry.value);
      }
    }

    dynamic best;
    var bestScore = 0;
    try {
      final apps = await AppLauncherService.instance.installedApps();
      for (final app in apps) {
        final name = app.name.toLowerCase();
        var score = 0;
        for (final t in tokens) {
          if (name.contains(t)) score += 4;
        }
        for (final h in hints) {
          if (name.contains(h)) score += 10;
        }
        if (score > bestScore) {
          bestScore = score;
          best = app;
        }
      }
      if (best != null && bestScore > 0) {
        return 'Use ${best.name} for this task.';
      }
    } catch (_) {}
    return 'I found no clear app for this task. Open the app you want and tell me the next step.';
  }

  // ------------------------------------------------------------------
  // Knowledge Atlas
  // ------------------------------------------------------------------

  Future<AtlasKnowledge> addKnowledge({
    required String title,
    required String body,
    List<String> tags = const [],
    List<String> links = const [],
  }) async {
    final record = AtlasKnowledge(
      id: 'k${DateTime.now().microsecondsSinceEpoch}',
      title: title,
      body: body,
      tags: tags,
      links: links,
      createdAt: DateTime.now(),
    );
    _knowledge.insert(0, record);
    if (_knowledge.length > 300) _knowledge.removeLast();
    await _saveKnowledge();
    notifyListeners();
    return record;
  }

  List<AtlasKnowledge> searchKnowledge(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return knowledge;
    return _knowledge
        .where(
          (k) =>
              k.title.toLowerCase().contains(q) ||
              k.body.toLowerCase().contains(q) ||
              k.tags.any((t) => t.toLowerCase().contains(q)),
        )
        .toList();
  }

  Future<void> deleteKnowledge(String id) async {
    _knowledge.removeWhere((k) => k.id == id);
    await _saveKnowledge();
    notifyListeners();
  }

  /// Related records for [id], by shared tags and explicit links.
  List<AtlasKnowledge> relatedKnowledge(String id) {
    final base = _knowledge.where((k) => k.id == id).toList();
    if (base.isEmpty) return const [];
    final source = base.first;
    return _knowledge
        .where(
          (k) =>
              k.id != id &&
              (k.links.contains(id) ||
                  source.links.contains(k.id) ||
                  k.tags.any(source.tags.contains)),
        )
        .toList();
  }

  // ------------------------------------------------------------------
  // Device profile and reports
  // ------------------------------------------------------------------

  Future<Map<String, dynamic>> deviceProfile() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceProfile',
      );
      if (map != null && map.isNotEmpty) return map;
    } catch (_) {}
    return const {};
  }

  Future<List<Map<String, dynamic>>> installedPackages() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>(
        'getInstalledPackages',
      );
      return ((raw ?? const []).whereType<Map>().map(
        (m) => m.cast<String, dynamic>(),
      )).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Scans the phone, saves the profile and returns a short summary.
  Future<String> scanDevice() async {
    final profile = await deviceProfile();
    _lastDeviceProfile = profile;
    _lastScanAt = DateTime.now();
    if (_lastScanAt != null) {
      profile['scannedAt'] = _lastScanAt!.toIso8601String();
    }
    await _prefs?.setString(_scanKey, jsonEncode(profile));
    final apps = await installedPackages();
    _record(
      'scan_device',
      '${profile['model'] ?? 'device'} — ${apps.length} apps',
    );
    notifyListeners();

    final parts = <String>[
      if ('${profile['manufacturer'] ?? ''}'.isNotEmpty)
        '${profile['manufacturer']} ${profile['model'] ?? ''}'.trim(),
      if ('${profile['androidVersion'] ?? ''}'.isNotEmpty)
        'Android ${profile['androidVersion']}',
      if ('${profile['freeStorageGb'] ?? ''}'.isNotEmpty)
        '${profile['freeStorageGb']} GB free',
      '${apps.length} apps visible',
    ];
    return parts.isEmpty
        ? 'Device scan done. Some details are not available on this phone.'
        : 'Device scan done: ${parts.join(', ')}.';
  }

  String _yesNo(Object? value) => value == true ? 'yes' : 'no';

  String formatDeviceReport() {
    final p = _lastDeviceProfile;
    if (p.isEmpty) {
      return 'No device scan yet. Run a scan first.';
    }
    final buffer = StringBuffer()
      ..writeln('JARVIS DEVICE CAPABILITY REPORT')
      ..writeln('Manufacturer: ${p['manufacturer'] ?? 'unknown'}')
      ..writeln('Model: ${p['model'] ?? 'unknown'}')
      ..writeln(
        'Android: ${p['androidVersion'] ?? '?'} '
        '(API ${p['sdkInt'] ?? '?'})',
      )
      ..writeln('CPU cores: ${p['cpuCores'] ?? '?'} — ${p['cpuAbi'] ?? ''}')
      ..writeln(
        'RAM: ${p['totalRamMb'] ?? '?'} MB total, '
        '${p['availRamMb'] ?? '?'} MB free',
      )
      ..writeln(
        'Storage: ${p['totalStorageGb'] ?? '?'} GB total, '
        '${p['freeStorageGb'] ?? '?'} GB free',
      )
      ..writeln(
        'Screen: ${p['screenWidth'] ?? '?'} x '
        '${p['screenHeight'] ?? '?'} at '
        '${p['densityDpi'] ?? '?'} dpi',
      )
      ..writeln(
        'Battery: ${p['batteryPercent'] ?? '?'}% — '
        'charging: ${_yesNo(p['charging'])}',
      )
      ..writeln(
        'Wi-Fi: ${_yesNo(p['wifi'])} — Mobile data: '
        '${_yesNo(p['mobileData'])}',
      )
      ..writeln(
        'Bluetooth: ${_yesNo(p['bluetooth'])} — NFC: '
        '${_yesNo(p['nfc'])}',
      )
      ..writeln('Sensors: ${p['sensors'] ?? 'unknown'}')
      ..writeln('Scanned: ${_lastScanAt ?? 'not recorded'}');
    return buffer.toString().trimRight();
  }

  Future<String> formatAppInventoryReport() async {
    final apps = await installedPackages();
    if (apps.isEmpty) {
      return 'No app list available. The package manager returned no apps.';
    }
    final buffer = StringBuffer()
      ..writeln('JARVIS APPLICATION INVENTORY (${apps.length} apps)');
    for (final app in apps.take(200)) {
      final flag = app['system'] == true ? 'system' : 'user';
      buffer.writeln(
        '- ${app['label'] ?? app['package']} '
        '(${app['package']}) v${app['version'] ?? '?'} — $flag',
      );
    }
    return buffer.toString().trimRight();
  }

  Future<String> formatPrivacyReport() async {
    final manager = PermissionManagerService.instance;
    await manager.refresh();
    final buffer = StringBuffer()
      ..writeln('JARVIS PRIVACY CONFIGURATION REPORT')
      ..writeln('Granted: ${manager.grantedCount} of ${manager.totalCount}');
    for (final p in manager.permissions) {
      buffer.writeln(
        '- ${p.isGranted ? 'ON ' : 'OFF'} ${p.title}: ${p.description}',
      );
    }
    return buffer.toString().trimRight();
  }

  String exportAtlas() {
    final data = {
      'exportedAt': DateTime.now().toIso8601String(),
      'device': _lastDeviceProfile,
      'settingsCatalog': settings.map((s) => s.toJson()).toList(),
      'screens': screens.map((s) => s.toJson()).toList(),
      'knowledge': _knowledge.map((k) => k.toJson()).toList(),
      'operations': _operations.map((o) => o.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  Future<void> clearAtlas() async {
    _screens.clear();
    _knowledge.clear();
    _operations.clear();
    _lastDeviceProfile = {};
    _lastScanAt = null;
    final p = _prefs;
    if (p != null) {
      await p.remove(_screensKey);
      await p.remove(_knowledgeKey);
      await p.remove(_operationsKey);
      await p.remove(_scanKey);
    }
    notifyListeners();
  }
}
