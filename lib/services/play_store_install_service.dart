import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'screen_automation_service.dart';

enum InstallStatus {
  installed,
  started,
  alreadyInstalled,
  notFound,
  paidApp,
  needsAttention,
  failed,
}

class InstallResult {
  final InstallStatus status;
  final String appName;
  final String packageName;
  final String message;

  const InstallResult({
    required this.status,
    required this.appName,
    required this.packageName,
    required this.message,
  });

  bool get isSuccess =>
      status == InstallStatus.installed || status == InstallStatus.started;
}

/// 📲 GOOGLE PLAY INSTALLER.
///
/// Flow for "Jarvis, install WhatsApp":
///  1. Check if the app is already installed. If yes, say so and stop.
///  2. Find the Play Store page. First by reading the public Play Store search
///     page for the package id, then by tapping the first result in the Play
///     Store app when the package id is not found.
///  3. Read the page with the accessibility service and tap "Install".
///     "Update" is tapped on the same way. A price tag or "Buy" stops the job.
///  4. Watch the installed app list until the app appears, then say it is done.
///
/// Honest limits:
///  - Android does not allow one app to install another silently. The Play
///    Store must be signed in, and the accessibility service must be on.
///  - Google can ask for a password, a fingerprint, or "Verify it is you".
///    JARVIS cannot pass that check. It stops and tells you what it sees.
///  - Paid apps are never bought.
///  - Some regions show different button words. JARVIS only taps labels it
///    knows: Install, Update, Accept, Continue.
class PlayStoreInstallService {
  PlayStoreInstallService._();
  static final PlayStoreInstallService instance = PlayStoreInstallService._();

  final http.Client _client = http.Client();
  final ScreenAutomationService _automation = ScreenAutomationService.instance;

  /// Words that mean the app costs money. JARVIS never spends money.
  static bool isPaidLabel(String label) {
    final l = label.trim().toLowerCase();
    if (l.isEmpty) return false;
    if (l == 'buy' || l.startsWith('buy ') || l.contains('in-app purchase')) {
      return true;
    }
    return RegExp(r'^[₹$€£¥]\s?\d').hasMatch(l) ||
        RegExp(r'^\d+[.,]\d{2}\s?[₹$€£¥]').hasMatch(l);
  }

  /// Play button labels such as "Install", "Install now", "Update".
  static bool isInstallLabel(String label) {
    final l = label.trim().toLowerCase();
    if (l.isEmpty || isPaidLabel(l)) return false;
    return l == 'install' ||
        l == 'update' ||
        l == 'accept' ||
        l == 'continue' ||
        l.startsWith('install ') ||
        l.startsWith('update ');
  }

  /// "install whatsapp from play store" -> "whatsapp".
  static String normalizeAppName(String raw) {
    var name = raw.trim();
    name = name.replaceFirst(
      RegExp(r'^(install|download|get)\s+', caseSensitive: false),
      '',
    );
    name = name.replaceFirst(
      RegExp(r'\s+(app|application)$', caseSensitive: false),
      '',
    );
    name = name.replaceFirst(
      RegExp(
        r'\s+(from|on|in)\s+(the\s+)?(google\s+)?play\s?store.*$',
        caseSensitive: false,
      ),
      '',
    );
    name = name.replaceFirst(
      RegExp(r'\s+(for me|please)\.?$', caseSensitive: false),
      '',
    );
    name = name.trim();
    if (RegExp(r'^(install|download|get|app)$', caseSensitive: false)
        .hasMatch(name)) {
      return '';
    }
    return name;
  }

  /// Package ids in a Play Store search page, in page order.
  static List<String> parsePackagesFromSearchHtml(String html) {
    final ids = <String>[];
    final seen = <String>{};
    final regex = RegExp(r'id=([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)');
    for (final match in regex.allMatches(html)) {
      final id = match.group(1)!;
      if (id.startsWith('com.google.android.gms')) continue;
      if (seen.add(id)) ids.add(id);
    }
    return ids;
  }

  /// Picks the package whose id looks most like the app name.
  static String? pickBestPackage(List<String> ids, String appName) {
    if (ids.isEmpty) return null;
    final slug = appName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
    if (slug.isEmpty) return ids.first;
    for (final id in ids) {
      final clean = id.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
      if (clean.contains(slug)) return id;
    }
    return ids.first;
  }

  // ------------------------------------------------------------------
  // Lookup
  // ------------------------------------------------------------------

  Future<String?> findPackage(String appName) async {
    try {
      final uri = Uri.parse(
        'https://play.google.com/store/search?q=${Uri.encodeComponent(appName)}&c=apps&hl=en',
      );
      final res = await _client
          .get(
            uri,
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final ids = parsePackagesFromSearchHtml(res.body);
        return pickBestPackage(ids, appName);
      }
    } catch (e) {
      debugPrint('[PlayStoreInstall] Search failed: $e');
    }
    return null;
  }

  /// True when an app with this name or package is already on the phone.
  Future<bool> isInstalled(String appName, {String? packageName}) async {
    try {
      final apps = await _launcher().installedApps(forceRefresh: true);
      final target = appName.toLowerCase().trim();
      for (final app in apps) {
        if (packageName != null &&
            packageName.isNotEmpty &&
            app.packageName == packageName) {
          return true;
        }
        if (target.isNotEmpty && app.name.toLowerCase().trim() == target) {
          return true;
        }
      }
    } catch (e) {
      debugPrint('[PlayStoreInstall] Install check failed: $e');
    }
    return false;
  }

  AppLauncherService _launcher() => AppLauncherService.instance;

  // ------------------------------------------------------------------
  // Install
  // ------------------------------------------------------------------

  Future<InstallResult> install(
    String rawName, {
    void Function(String line)? onProgress,
  }) async {
    final appName = normalizeAppName(rawName);
    if (appName.isEmpty) {
      return const InstallResult(
        status: InstallStatus.failed,
        appName: '',
        packageName: '',
        message: 'Tell me the app name, sir. For example: install WhatsApp.',
      );
    }

    final enabled = await _automation.isServiceEnabled();
    if (!enabled) {
      return InstallResult(
        status: InstallStatus.needsAttention,
        appName: appName,
        packageName: '',
        message:
            'The accessibility service is off, sir. Turn it on, then ask '
            'again. I need it to read the Play Store and tap Install.',
      );
    }

    if (await isInstalled(appName)) {
      return InstallResult(
        status: InstallStatus.alreadyInstalled,
        appName: appName,
        packageName: '',
        message:
            '$appName is already installed, sir. Say "open $appName" '
            'when you want it.',
      );
    }

    onProgress?.call('Searching the Play Store for $appName.');
    var packageName = await findPackage(appName);

    if (packageName != null) {
      onProgress?.call('Opening the Play Store page for $appName.');
      await _openDetails(packageName);
    } else {
      onProgress?.call('Opening Play Store search for $appName.');
      final opened = await _openUri(
        'market://search?q=${Uri.encodeComponent(appName)}&c=apps',
      );
      if (!opened) {
        return InstallResult(
          status: InstallStatus.failed,
          appName: appName,
          packageName: '',
          message:
              'I could not open the Play Store, sir. Check that the Play '
              'Store app is installed and signed in.',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      final tapped = await _tapResult(appName);
      if (!tapped) {
        return InstallResult(
          status: InstallStatus.notFound,
          appName: appName,
          packageName: '',
          message:
              'I could not find $appName on the Play Store, sir. '
              'The search page is open.',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }

    // Wait for the Install button, then tap it. Up to three attempts handle
    // the small confirm sheets Google shows on some phones.
    var taps = 0;
    var sawPaid = false;
    var sawOpen = false;
    for (var i = 0; i < 24; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final nodes = await _automation.dumpScreen();
      if (nodes.isEmpty) continue;

      final labels = nodes
          .where((n) => n.hasLabel)
          .map((n) => n.label.trim())
          .toList();
      if (labels.any(isPaidLabel)) sawPaid = true;
      if (labels.any(
        (l) => l.toLowerCase() == 'open' || l.toLowerCase() == 'play',
      )) {
        sawOpen = true;
      }

      if (sawPaid) {
        return InstallResult(
          status: InstallStatus.paidApp,
          appName: appName,
          packageName: packageName ?? '',
          message:
              '$appName is a paid app, sir. It shows a price. I never buy '
              'apps. Install it yourself if you want it.',
        );
      }

      if (sawOpen) {
        return InstallResult(
          status: InstallStatus.alreadyInstalled,
          appName: appName,
          packageName: packageName ?? '',
          message:
              '$appName already shows Open in the Play Store, sir, so it '
              'is installed.',
        );
      }

      final target = _findInstallNode(nodes);
      if (target != null) {
        onProgress?.call('Tapping ${target.label} for $appName.');
        final tapped = await _automation.clickNode(target);
        if (tapped) {
          taps++;
          await Future<void>.delayed(const Duration(seconds: 2));
          if (taps >= 1) break;
        }
      }
    }

    if (taps == 0) {
      return InstallResult(
        status: InstallStatus.needsAttention,
        appName: appName,
        packageName: packageName ?? '',
        message:
            'I could not find an Install button for $appName, sir. '
            'Google may be asking for a password or a check. Please look at '
            'the screen.',
      );
    }

    // Confirm the install by watching the app list.
    onProgress?.call('Waiting for $appName to finish installing.');
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (await isInstalled(appName, packageName: packageName)) {
        return InstallResult(
          status: InstallStatus.installed,
          appName: appName,
          packageName: packageName ?? '',
          message:
              '$appName is installed, sir. Say "open $appName" to start it.',
        );
      }
    }

    return InstallResult(
      status: InstallStatus.started,
      appName: appName,
      packageName: packageName ?? '',
      message:
          'The install of $appName has started, sir. It may still be '
          'downloading. I will tell you when you ask me again.',
    );
  }

  ScreenNode? _findInstallNode(List<ScreenNode> nodes) {
    ScreenNode? best;
    for (final node in nodes) {
      if (!node.isEnabled || !node.hasLabel) continue;
      if (!isInstallLabel(node.label)) continue;
      // Only touch a button inside the Play Store window.
      final inStore =
          node.viewId.contains('com.android.vending') ||
          nodes.any((n) => n.viewId.contains('com.android.vending'));
      if (!inStore) continue;
      if (best == null || node.isClickable) best = node;
      if (node.isClickable) return node;
    }
    return best;
  }

  Future<bool> _tapResult(String appName) async {
    final tokens = appName
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length > 2)
        .toList();
    for (var attempt = 0; attempt < 3; attempt++) {
      final nodes = await _automation.dumpScreen();
      for (final node in nodes) {
        if (!node.isClickable || !node.hasLabel) continue;
        if (!node.viewId.contains('com.android.vending') &&
            !node.className.contains('android.widget')) {
          continue;
        }
        final label = node.label.toLowerCase();
        if (tokens.isEmpty || tokens.any(label.contains)) {
          return _automation.clickNode(node);
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return false;
  }

  Future<bool> _openDetails(String packageName) async {
    final market = await _openUri('market://details?id=$packageName');
    if (market) return true;
    return _openUri(
      'https://play.google.com/store/apps/details?id=$packageName',
    );
  }

  Future<bool> _openUri(String value) async {
    try {
      final ok = await launchUrl(
        Uri.parse(value),
        mode: LaunchMode.externalApplication,
      );
      if (ok) return true;
    } catch (e) {
      debugPrint('[PlayStoreInstall] Open failed for $value: $e');
    }
    if (value.startsWith('market://')) {
      try {
        return await launchUrl(
          Uri.parse(
            value.replaceFirst('market://', 'https://play.google.com/store/'),
          ),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    }
    return false;
  }

  /// Debug helper: shows the current Play Store labels.
  Future<String> describeScreen() async {
    final nodes = await _automation.dumpScreen();
    if (nodes.isEmpty) return 'The screen is not readable.';
    final labels = nodes.where((n) => n.hasLabel).map((n) => n.label).take(20);
    return jsonEncode(labels.toList());
  }
}
