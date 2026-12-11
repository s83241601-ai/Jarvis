import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_launcher_service.dart';
import 'phone_atlas_service.dart';
import 'security_alert_service.dart';
import 'settings_service.dart';

enum ThreatSeverity { info, low, medium, high, critical }

extension ThreatSeverityLabel on ThreatSeverity {
  String get label => switch (this) {
    ThreatSeverity.info => 'INFO',
    ThreatSeverity.low => 'LOW',
    ThreatSeverity.medium => 'MEDIUM',
    ThreatSeverity.high => 'HIGH',
    ThreatSeverity.critical => 'CRITICAL',
  };

  int get weight => switch (this) {
    ThreatSeverity.info => 0,
    ThreatSeverity.low => 5,
    ThreatSeverity.medium => 12,
    ThreatSeverity.high => 25,
    ThreatSeverity.critical => 40,
  };
}

/// One risk found by SENTINEL.
class SentinelThreat {
  final String id;
  final String title;
  final String detail;
  final ThreatSeverity severity;
  final String category;
  final DateTime at;

  const SentinelThreat({
    required this.id,
    required this.title,
    required this.detail,
    required this.severity,
    required this.category,
    required this.at,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'detail': detail,
    'severity': severity.name,
    'category': category,
    'at': at.toIso8601String(),
  };

  factory SentinelThreat.fromJson(Map<String, dynamic> map) => SentinelThreat(
    id: '${map['id'] ?? ''}',
    title: '${map['title'] ?? ''}',
    detail: '${map['detail'] ?? ''}',
    severity: ThreatSeverity.values.firstWhere(
      (s) => s.name == '${map['severity']}',
      orElse: () => ThreatSeverity.info,
    ),
    category: '${map['category'] ?? 'general'}',
    at: DateTime.tryParse('${map['at']}') ?? DateTime.now(),
  );
}

/// Result of a website reputation check.
class WebsiteVerdict {
  final String url;
  final int riskScore; // 0 = safe, 100 = dangerous
  final String level;
  final List<String> reasons;
  final String source;
  final DateTime checkedAt;

  const WebsiteVerdict({
    required this.url,
    required this.riskScore,
    required this.level,
    required this.reasons,
    required this.source,
    required this.checkedAt,
  });

  bool get isRisky => riskScore >= 45;
}

/// Result of the Wi-Fi / network posture audit.
class NetworkGuardianReport {
  final Map<String, dynamic> profile;
  final List<String> risks;
  final int score;
  final DateTime checkedAt;

  const NetworkGuardianReport({
    required this.profile,
    required this.risks,
    required this.score,
    required this.checkedAt,
  });
}

/// Combined SENTINEL scan result.
class SentinelReport {
  final int score;
  final int appsScanned;
  final List<SentinelThreat> threats;
  final NetworkGuardianReport? network;
  final DateTime generatedAt;

  const SentinelReport({
    required this.score,
    required this.appsScanned,
    required this.threats,
    required this.network,
    required this.generatedAt,
  });
}

/// JARVIS SENTINEL — security guardian for apps, websites and networks.
///
/// Scope is honest about Android limits:
///  - App audit uses the visible package list, installation dates and
///    name heuristics. Android does not let one app read another app's
///    permission list, so SENTINEL does not claim that.
///  - Website audit uses local heuristics plus Google Safe Browsing when
///    the user adds a Safe Browsing API key in Settings.
///  - Network audit reads the active connection profile and flags VPN,
///    proxy and private-DNS settings that are unusual for the user.
class SentinelService extends ChangeNotifier {
  SentinelService._();
  static final SentinelService instance = SentinelService._();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  static const String _threatsKey = 'sentinel_threats_v1';
  static const String _baselineKey = 'sentinel_app_baseline_v1';
  static const String _scanKey = 'sentinel_last_scan_v1';

  final http.Client _client = http.Client();

  SharedPreferences? _prefs;
  bool _ready = false;
  bool _isScanning = false;

  final List<SentinelThreat> _threats = [];
  Map<String, String> _baseline = {};
  int _lastScore = 100;
  DateTime? _lastScanAt;
  int _appsScanned = 0;

  bool get isReady => _ready;
  bool get isScanning => _isScanning;
  List<SentinelThreat> get threats => List.unmodifiable(_threats);
  int get score => _lastScore;
  DateTime? get lastScanAt => _lastScanAt;
  int get appsScanned => _appsScanned;

  int get highRiskCount => _threats
      .where(
        (t) =>
            t.severity == ThreatSeverity.high ||
            t.severity == ThreatSeverity.critical,
      )
      .length;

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
      final raw = p.getString(_threatsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _threats
            ..clear()
            ..addAll(
              decoded.whereType<Map>().map(
                (m) => SentinelThreat.fromJson(m.cast<String, dynamic>()),
              ),
            );
        }
      }
    } catch (_) {}

    try {
      final raw = p.getString(_baselineKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _baseline = decoded.map((k, v) => MapEntry('$k', '$v'));
        }
      }
    } catch (_) {}

    try {
      final raw = p.getString(_scanKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _lastScore = (decoded['score'] as num?)?.toInt() ?? 100;
          _appsScanned = (decoded['appsScanned'] as num?)?.toInt() ?? 0;
          _lastScanAt = DateTime.tryParse('${decoded['at']}');
        }
      }
    } catch (_) {}
  }

  Future<void> _saveState() async {
    final p = _prefs;
    if (p == null) return;
    await p.setString(
      _threatsKey,
      jsonEncode(_threats.map((t) => t.toJson()).toList()),
    );
    await p.setString(_baselineKey, jsonEncode(_baseline));
    await p.setString(
      _scanKey,
      jsonEncode({
        'score': _lastScore,
        'appsScanned': _appsScanned,
        'at': (_lastScanAt ?? DateTime.now()).toIso8601String(),
      }),
    );
  }

  void _addThreat({
    required String title,
    required String detail,
    required ThreatSeverity severity,
    required String category,
    bool alert = false,
  }) {
    final signature = '$category|$title';
    if (_threats.any((t) => '${t.category}|${t.title}' == signature)) return;
    _threats.insert(
      0,
      SentinelThreat(
        id: 't${DateTime.now().microsecondsSinceEpoch}',
        title: title,
        detail: detail,
        severity: severity,
        category: category,
        at: DateTime.now(),
      ),
    );
    if (_threats.length > 120) _threats.removeRange(120, _threats.length);

    if (alert &&
        (severity == ThreatSeverity.high ||
            severity == ThreatSeverity.critical)) {
      SecurityAlertService.instance
          .dispatchSecurityAlert('$title\n$detail')
          .catchError((_) {});
    }
  }

  Future<void> clearThreats() async {
    _threats.clear();
    await _prefs?.remove(_threatsKey);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Website security guardian
  // ------------------------------------------------------------------

  static const Set<String> _shorteners = {
    'bit.ly',
    'tinyurl.com',
    't.co',
    'goo.gl',
    'ow.ly',
    'is.gd',
    'buff.ly',
    'cutt.ly',
    'rb.gy',
    'shorturl.at',
  };

  static const Set<String> _riskyTlds = {
    '.zip',
    '.mov',
    '.top',
    '.xyz',
    '.click',
    '.link',
    '.work',
    '.gq',
    '.tk',
    '.ml',
    '.cf',
    '.rest',
    '.monster',
    '.buzz',
    '.lol',
    '.cam',
    '.surf',
    '.quest',
    '.sbs',
  };

  static const Map<String, List<String>> _brands = {
    'google': ['google.com'],
    'gmail': ['google.com', 'gmail.com'],
    'youtube': ['youtube.com', 'youtu.be'],
    'whatsapp': ['whatsapp.com'],
    'instagram': ['instagram.com'],
    'facebook': ['facebook.com', 'fb.com'],
    'amazon': ['amazon.in', 'amazon.com'],
    'netflix': ['netflix.com'],
    'apple': ['apple.com', 'icloud.com'],
    'microsoft': ['microsoft.com', 'live.com', 'outlook.com'],
    'paypal': ['paypal.com'],
    'binance': ['binance.com'],
    'metamask': ['metamask.io'],
    'steam': ['steampowered.com', 'steamcommunity.com'],
    'paytm': ['paytm.com'],
    'phonepe': ['phonepe.com'],
    'sbi': ['onlinesbi.sbi', 'sbi.co.in'],
    'hdfc': ['hdfcbank.com'],
    'icici': ['icicibank.com'],
    'flipkart': ['flipkart.com'],
    'irctc': ['irctc.co.in'],
  };

  /// Checks a website or link. Accepts text with or without a scheme.
  Future<WebsiteVerdict> checkWebsite(String input) async {
    final reasons = <String>[];
    var risk = 0;
    var urlText = input.trim();
    if (urlText.isEmpty) {
      return WebsiteVerdict(
        url: input,
        riskScore: 0,
        level: 'unknown',
        reasons: const ['No link supplied.'],
        source: 'local',
        checkedAt: DateTime.now(),
      );
    }
    if (!urlText.contains('://')) urlText = 'https://$urlText';

    Uri? uri;
    try {
      uri = Uri.parse(urlText);
    } catch (_) {
      uri = null;
    }

    if (uri == null || uri.host.isEmpty) {
      return WebsiteVerdict(
        url: input,
        riskScore: 60,
        level: 'risky',
        reasons: const ['The link is not a valid web address.'],
        source: 'local',
        checkedAt: DateTime.now(),
      );
    }

    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final full = uri.toString().toLowerCase();

    if (scheme != 'http' && scheme != 'https') {
      risk += 25;
      reasons.add('Unusual link type: $scheme.');
    }
    if (scheme == 'http') {
      risk += 12;
      reasons.add('The link is not encrypted (no HTTPS).');
    }
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) {
      risk += 20;
      reasons.add('The link uses a raw IP address instead of a domain name.');
    }
    if (host.contains('xn--')) {
      risk += 25;
      reasons.add(
        'The domain uses encoded characters that can copy real names.',
      );
    }
    if (input.contains('@') && uri.userInfo.isNotEmpty) {
      risk += 25;
      reasons.add('The link hides its real destination before the @ sign.');
    }
    if (host.split('.').length > 5 || host.length > 45) {
      risk += 12;
      reasons.add('The domain has an unusually long or deep structure.');
    }
    if (host.split('-').length > 4) {
      risk += 10;
      reasons.add('The domain has many hyphens, a common phishing pattern.');
    }
    if (_shorteners.contains(host)) {
      risk += 18;
      reasons.add('The link is a URL shortener. Its real target is hidden.');
    }
    if (_riskyTlds.any(host.endsWith)) {
      risk += 15;
      reasons.add('The domain uses a top-level domain often used for scams.');
    }
    if (uri.hasPort && uri.port != 80 && uri.port != 443) {
      risk += 12;
      reasons.add('The link uses an unusual network port (${uri.port}).');
    }

    for (final entry in _brands.entries) {
      final brand = entry.key;
      if (!host.contains(brand)) continue;
      final legit = entry.value.any(
        (domain) => host == domain || host.endsWith('.$domain'),
      );
      if (!legit) {
        risk += 35;
        reasons.add(
          'The domain imitates the brand "$brand" but is not the real site.',
        );
      }
    }

    final loginWords = RegExp(
      r'(login|signin|sign-in|verify|verification|account|update|secure|password|otp|kyc|wallet|refund|gift)',
    );
    if (loginWords.hasMatch(full)) {
      risk += 10;
      reasons.add('The link asks for account or payment details.');
    }
    if (full.contains('.apk')) {
      risk += 30;
      reasons.add('The link points to an app install file (.apk).');
    }

    var source = 'local';
    final safeBrowsingKey = SettingsService.instance.sentinelSafeBrowsingKey;
    if (safeBrowsingKey.isNotEmpty) {
      final remote = await _safeBrowsingCheck(uri, safeBrowsingKey, reasons);
      if (remote != null) {
        source = 'Google Safe Browsing';
        risk = risk < remote ? remote : risk;
      }
    }

    risk = risk.clamp(0, 100);
    final level = risk >= 70
        ? 'dangerous'
        : risk >= 45
        ? 'risky'
        : risk >= 20
        ? 'caution'
        : 'safe';
    if (reasons.isEmpty) {
      reasons.add('No known phishing signs found in the link.');
    }

    final verdict = WebsiteVerdict(
      url: urlText,
      riskScore: risk,
      level: level,
      reasons: reasons,
      source: source,
      checkedAt: DateTime.now(),
    );

    if (verdict.isRisky) {
      _addThreat(
        title: 'Suspicious website: $host',
        detail: reasons.join(' '),
        severity: risk >= 70 ? ThreatSeverity.high : ThreatSeverity.medium,
        category: 'website',
      );
      notifyListeners();
    }
    return verdict;
  }

  Future<int?> _safeBrowsingCheck(
    Uri uri,
    String apiKey,
    List<String> reasons,
  ) async {
    try {
      final endpoint = Uri.parse(
        'https://safebrowsing.googleapis.com/v4/threatMatches:find?key=$apiKey',
      );
      final body = jsonEncode({
        'client': {'clientId': 'jarvis-sentinel', 'clientVersion': '1.2.0'},
        'threatInfo': {
          'threatTypes': [
            'MALWARE',
            'SOCIAL_ENGINEERING',
            'UNWANTED_SOFTWARE',
            'POTENTIALLY_HARMFUL_APPLICATION',
          ],
          'platformTypes': ['ANY_PLATFORM'],
          'threatEntryTypes': ['URL'],
          'threatEntries': [
            {'url': uri.toString()},
          ],
        },
      });
      final res = await _client
          .post(
            endpoint,
            headers: {'Content-Type': 'application/json'},
            body: body,
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(res.body);
      if (decoded is Map && decoded['matches'] is List) {
        final matches = decoded['matches'] as List;
        if (matches.isNotEmpty) {
          final first = matches.first;
          final type = first is Map ? '${first['threatType'] ?? 'THREAT'}' : '';
          reasons.add('Google Safe Browsing reports this link as $type.');
          return 100;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------
  // App security scanner
  // ------------------------------------------------------------------

  static const List<String> _suspiciousTokens = [
    'mod menu',
    ' mod ',
    'hack',
    'crack',
    'cheat',
    'keylog',
    'spy',
    'stalker',
    'hidden camera',
    'free vpn',
    'cleaner pro',
    'booster pro',
    'auto clicker',
    'apk downloader',
  ];

  Future<List<SentinelThreat>> scanApps() async {
    final found = <SentinelThreat>[];
    _appsScanned = 0;

    final packages = await PhoneAtlasService.instance.installedPackages();
    final appNames = <String, String>{};
    try {
      for (final app in await AppLauncherService.instance.installedApps()) {
        appNames[app.packageName] = app.name;
      }
    } catch (_) {}

    final now = DateTime.now();
    final firstScan = _baseline.isEmpty;
    final nextBaseline = <String, String>{..._baseline};

    for (final app in packages) {
      _appsScanned++;
      final packageName = '${app['package'] ?? ''}';
      final label = '${app['label'] ?? appNames[packageName] ?? packageName}';
      final version = '${app['version'] ?? ''}';
      final lower = '$label ${packageName.toLowerCase()}'.toLowerCase();
      if (packageName.isEmpty) continue;

      nextBaseline[packageName] = version;

      if (!firstScan && !_baseline.containsKey(packageName)) {
        found.add(
          SentinelThreat(
            id: 't${now.microsecondsSinceEpoch}_$packageName',
            title: 'New app installed: $label',
            detail: 'This app was not on the phone at the last SENTINEL scan.',
            severity: ThreatSeverity.info,
            category: 'app',
            at: now,
          ),
        );
      }

      final previousVersion = _baseline[packageName];
      if (previousVersion != null &&
          previousVersion.isNotEmpty &&
          version.isNotEmpty &&
          previousVersion != version) {
        found.add(
          SentinelThreat(
            id: 't${now.microsecondsSinceEpoch}_v_$packageName',
            title: 'App updated: $label',
            detail:
                'Version changed from $previousVersion to $version. '
                'Re-check its permissions after large updates.',
            severity: ThreatSeverity.info,
            category: 'app',
            at: now,
          ),
        );
      }

      if (packageName.startsWith('com.example.') ||
          packageName.contains('.test') ||
          packageName.contains('.debug')) {
        found.add(
          SentinelThreat(
            id: 't${now.microsecondsSinceEpoch}_dev_$packageName',
            title: 'Developer build app: $label',
            detail:
                'Package "$packageName" looks like a test or developer build.',
            severity: ThreatSeverity.low,
            category: 'app',
            at: now,
          ),
        );
      }

      for (final token in _suspiciousTokens) {
        if (lower.contains(token)) {
          found.add(
            SentinelThreat(
              id: 't${now.microsecondsSinceEpoch}_tok_$packageName',
              title: 'Review app: $label',
              detail:
                  'The app name or package matches a risky pattern '
                  '("${token.trim()}"). Review it before you use it.',
              severity: ThreatSeverity.medium,
              category: 'app',
              at: now,
            ),
          );
          break;
        }
      }

      for (final entry in _brandsForApps.entries) {
        final brand = entry.key;
        if (!label.toLowerCase().contains(brand)) continue;
        final legit = entry.value.any(packageName.startsWith);
        if (!legit && packageName.isNotEmpty) {
          found.add(
            SentinelThreat(
              id: 't${now.microsecondsSinceEpoch}_imp_$packageName',
              title: 'Possible fake app: $label',
              detail:
                  'The app label uses the name "$brand" but its package '
                  '"$packageName" is not the official app.',
              severity: ThreatSeverity.high,
              category: 'app',
              at: now,
            ),
          );
        }
      }

      final installedAtMs = (app['installedAt'] as num?)?.toInt() ?? 0;
      if (installedAtMs > 0) {
        final installedAt = DateTime.fromMillisecondsSinceEpoch(installedAtMs);
        if (now.difference(installedAt).inDays <= 3 &&
            !_baseline.containsKey(packageName)) {
          found.add(
            SentinelThreat(
              id: 't${now.microsecondsSinceEpoch}_recent_$packageName',
              title: 'Recently installed: $label',
              detail:
                  'Installed on ${installedAt.toLocal()}. Confirm that you '
                  'installed it yourself.',
              severity: ThreatSeverity.low,
              category: 'app',
              at: now,
            ),
          );
        }
      }
    }

    _baseline = nextBaseline;
    for (final threat in found) {
      _addThreat(
        title: threat.title,
        detail: threat.detail,
        severity: threat.severity,
        category: threat.category,
      );
    }
    await _saveState();
    notifyListeners();
    return found;
  }

  static const Map<String, List<String>> _brandsForApps = {
    'whatsapp': ['com.whatsapp'],
    'instagram': ['com.instagram.android'],
    'facebook': ['com.facebook.katana'],
    'telegram': ['org.telegram.messenger'],
    'youtube': ['com.google.android.youtube'],
    'gmail': ['com.google.android.gm'],
    'netflix': ['com.netflix.mediaclient'],
    'paypal': ['com.paypal.android.p2pmobile'],
    'paytm': ['net.one97.paytm'],
    'phonepe': ['com.phonepe.app'],
    'binance': ['com.binance.dev'],
  };

  // ------------------------------------------------------------------
  // Network guardian
  // ------------------------------------------------------------------

  Future<NetworkGuardianReport> auditNetwork() async {
    final risks = <String>[];
    var score = 100;
    Map<String, dynamic> profile = {};

    try {
      profile =
          await _channel.invokeMapMethod<String, dynamic>(
            'getNetworkProfile',
          ) ??
          {};
    } catch (_) {}

    if (profile.isEmpty) {
      risks.add('Network details are not readable on this phone.');
      score -= 10;
    }

    if (profile['vpn'] == true) {
      risks.add('A VPN is active. Traffic leaves through a remote server.');
      score -= 5;
    }
    if ('${profile['proxy'] ?? ''}'.isNotEmpty) {
      risks.add('A network proxy is set: ${profile['proxy']}.');
      score -= 20;
    }
    if (profile['privateDns'] == 'off') {
      risks.add('Private DNS is off. DNS queries can be read on the network.');
      score -= 12;
    }
    if (profile['wifi'] == true && profile['linkSpeedMbps'] is num) {
      final speed = (profile['linkSpeedMbps'] as num).toInt();
      if (speed > 0 && speed < 12) {
        risks.add('Wi-Fi link speed is only $speed Mbps. The signal is weak.');
        score -= 5;
      }
    }
    final ip = '${profile['ip'] ?? ''}';
    if (ip.startsWith('169.254.')) {
      risks.add(
        'The phone has a link-local address and no working DHCP lease.',
      );
      score -= 25;
    }
    if (profile['validated'] == false) {
      risks.add('The active network has no internet validation.');
      score -= 15;
    }

    score = score.clamp(0, 100);
    final report = NetworkGuardianReport(
      profile: profile,
      risks: risks,
      score: score,
      checkedAt: DateTime.now(),
    );

    if (score < 70) {
      _addThreat(
        title: 'Network posture needs review',
        detail: risks.join(' '),
        severity: score < 45 ? ThreatSeverity.high : ThreatSeverity.medium,
        category: 'network',
      );
      notifyListeners();
    }
    return report;
  }

  Future<String> checkMyIp() async {
    try {
      final res = await _client
          .get(Uri.parse('https://api.ipify.org?format=json'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['ip'] != null) {
          return '${decoded['ip']}';
        }
      }
    } catch (_) {}
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) return addr.address;
        }
      }
    } catch (_) {}
    return 'unavailable';
  }

  // ------------------------------------------------------------------
  // Full scan
  // ------------------------------------------------------------------

  Future<SentinelReport> runFullScan({bool alert = true}) async {
    if (_isScanning) {
      return SentinelReport(
        score: _lastScore,
        appsScanned: _appsScanned,
        threats: threats,
        network: null,
        generatedAt: DateTime.now(),
      );
    }
    _isScanning = true;
    notifyListeners();

    try {
      await PhoneAtlasService.instance.init();
      await scanApps();
      final network = await auditNetwork();

      var penalty = network.score < 100 ? (100 - network.score) ~/ 2 : 0;
      for (final t in _threats.take(60)) {
        penalty += t.severity.weight ~/ 3;
      }
      _lastScore = (100 - penalty).clamp(0, 100);
      _lastScanAt = DateTime.now();
      await _saveState();

      if (alert && _lastScore < 60) {
        SecurityAlertService.instance.dispatchSecurityAlert(
          'SENTINEL score is $_lastScore of 100. '
          'Review ${_threats.length} findings.',
        );
      }

      return SentinelReport(
        score: _lastScore,
        appsScanned: _appsScanned,
        threats: threats,
        network: network,
        generatedAt: _lastScanAt!,
      );
    } finally {
      _isScanning = false;
      notifyListeners();
    }
  }

  String buildBriefing() {
    if (_lastScanAt == null) {
      return 'SENTINEL is ready. I have not scanned this phone yet, sir.';
    }
    final level = _lastScore >= 85
        ? 'secure'
        : _lastScore >= 60
        ? 'acceptable, with findings'
        : 'at risk';
    final buffer = StringBuffer()
      ..writeln('SENTINEL security briefing.')
      ..writeln('Score: $_lastScore of 100 — $level.')
      ..writeln('Apps reviewed: $_appsScanned.')
      ..writeln(
        'Open findings: ${_threats.length} '
        '($highRiskCount high risk).',
      );
    for (final t in _threats.take(5)) {
      buffer.writeln('- ${t.severity.label}: ${t.title}');
    }
    return buffer.toString().trimRight();
  }

  /// Pulls the first web link out of free text, if there is one.
  static String? extractUrl(String text) {
    final match = RegExp(
      r'((https?:\/\/)?([a-z0-9-]+\.)+[a-z]{2,}(\/[^\s]*)?)',
      caseSensitive: false,
    ).firstMatch(text);
    final value = match?.group(1)?.trim();
    if (value == null || value.isEmpty) return null;
    if (!value.contains('.') || value.contains(' ')) return null;
    return value;
  }

  String websiteVerdictSummary(WebsiteVerdict verdict) {
    final buffer = StringBuffer()
      ..writeln('Risk: ${verdict.riskScore} of 100 (${verdict.level}).')
      ..writeln('Checked with: ${verdict.source}.');
    for (final r in verdict.reasons) {
      buffer.writeln('- $r');
    }
    return buffer.toString().trimRight();
  }
}
