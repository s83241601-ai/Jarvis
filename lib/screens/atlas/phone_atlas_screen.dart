import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/phone_atlas_service.dart';
import '../../services/sentinel_service.dart';

/// JARVIS PHONE ATLAS + SENTINEL dashboard.
///
/// Four tabs:
///  - Atlas: device profile and report buttons.
///  - Settings: searchable Android settings catalog with direct open.
///  - Screen: live screen inspection and saved screen maps.
///  - Sentinel: security score, app scan, link check and findings.
class PhoneAtlasScreen extends StatefulWidget {
  final int initialTab;
  const PhoneAtlasScreen({super.key, this.initialTab = 0});

  @override
  State<PhoneAtlasScreen> createState() => _PhoneAtlasScreenState();
}

class _PhoneAtlasScreenState extends State<PhoneAtlasScreen>
    with SingleTickerProviderStateMixin {
  final _atlas = PhoneAtlasService.instance;
  final _sentinel = SentinelService.instance;

  late final TabController _tabs;
  final _settingQuery = TextEditingController();
  final _urlController = TextEditingController();

  bool _busy = false;
  String _output = '';
  String _outputTitle = '';
  List<AtlasSetting> _settings = PhoneAtlasService.settings;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTab < 0
          ? 0
          : widget.initialTab > 3
          ? 3
          : widget.initialTab,
    );
    _bootstrap();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _settingQuery.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _atlas.init();
    await _sentinel.init();
    if (!mounted) return;
    setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _setOutput(String title, String body) {
    if (!mounted) return;
    setState(() {
      _outputTitle = title;
      _output = body;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _snack('Action failed: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scanDevice() => _run(() async {
    final summary = await _atlas.scanDevice();
    _snack(summary);
    _setOutput('DEVICE CAPABILITY REPORT', _atlas.formatDeviceReport());
  });

  Future<void> _inspectScreen() => _run(() async {
    final report = await _atlas.inspectScreen();
    _setOutput('SCREEN ATLAS', report);
  });

  Future<void> _runSentinel() => _run(() async {
    final report = await _sentinel.runFullScan();
    final buffer = StringBuffer()
      ..writeln('SENTINEL report')
      ..writeln('Score: ${report.score} of 100')
      ..writeln('Apps reviewed: ${report.appsScanned}')
      ..writeln('Findings: ${report.threats.length}');
    if (report.network != null) {
      buffer.writeln('Network score: ${report.network!.score} of 100');
      for (final risk in report.network!.risks) {
        buffer.writeln('- $risk');
      }
    }
    _setOutput('SENTINEL SCAN', buffer.toString().trimRight());
    _snack('Scan complete. Score ${report.score} of 100.');
  });

  Future<void> _checkLink() => _run(() async {
    final text = _urlController.text.trim();
    if (text.isEmpty) {
      _snack('Enter a link first.');
      return;
    }
    final verdict = await _sentinel.checkWebsite(text);
    _setOutput(
      'LINK CHECK — ${verdict.level.toUpperCase()}',
      '${verdict.url}\n'
          'Risk: ${verdict.riskScore} of 100\n'
          '${_sentinel.websiteVerdictSummary(verdict)}',
    );
    _snack('Risk ${verdict.riskScore} of 100 (${verdict.level}).');
  });

  Future<void> _auditNetwork() => _run(() async {
    final report = await _sentinel.auditNetwork();
    final proxy = '${report.profile['proxy'] ?? ''}';
    final buffer = StringBuffer()
      ..writeln('Network score: ${report.score} of 100')
      ..writeln('Wi-Fi: ${report.profile['wifi'] == true ? 'yes' : 'no'}')
      ..writeln('VPN: ${report.profile['vpn'] == true ? 'yes' : 'no'}')
      ..writeln('Proxy: ${proxy.isEmpty ? 'none' : proxy}')
      ..writeln('Private DNS: ${report.profile['privateDns'] ?? '?'}')
      ..writeln('IP: ${report.profile['ip'] ?? '?'}')
      ..writeln('DNS: ${report.profile['dns'] ?? '?'}');
    if (report.risks.isEmpty) {
      buffer.writeln('No network risks found.');
    } else {
      buffer.writeln('Risks:');
      for (final risk in report.risks) {
        buffer.writeln('- $risk');
      }
    }
    _setOutput('NETWORK GUARDIAN', buffer.toString().trimRight());
  });

  Future<void> _exportAtlas() async {
    final json = _atlas.exportAtlas();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Phone Atlas export'),
        content: SizedBox(
          width: double.maxFinite,
          height: 380,
          child: SingleChildScrollView(
            child: SelectableText(
              json,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: json));
              Navigator.of(context).pop();
              _snack('Atlas copied to clipboard.');
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _filterSettings(String value) {
    setState(() => _settings = _atlas.searchSettings(value));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'PHONE ATLAS',
          style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.2),
        ),
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabs: const [
            Tab(icon: Icon(Icons.devices_other_rounded), text: 'Atlas'),
            Tab(icon: Icon(Icons.tune_rounded), text: 'Settings'),
            Tab(icon: Icon(Icons.screenshot_monitor_rounded), text: 'Screen'),
            Tab(icon: Icon(Icons.shield_rounded), text: 'Sentinel'),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _atlasTab(theme),
                _settingsTab(theme),
                _screenTab(theme),
                _sentinelTab(theme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Atlas tab
  // ------------------------------------------------------------------

  Widget _atlasTab(ThemeData theme) {
    final profile = _atlas.lastDeviceProfile;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.phone_android_rounded, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            profile.isEmpty
                                ? 'Phone not mapped yet'
                                : '${profile['manufacturer'] ?? ''} '
                                          '${profile['model'] ?? ''}'
                                      .trim(),
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            profile.isEmpty
                                ? 'Run a device scan to build the Atlas.'
                                : 'Android ${profile['androidVersion'] ?? '?'} · '
                                      '${profile['freeStorageGb'] ?? '?'} GB free · '
                                      '${profile['batteryPercent'] ?? '?'}%',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'The Atlas maps your settings, apps and screens so JARVIS can '
                  'find the right page and the right app without guessing.',
                  style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : _scanDevice,
              icon: const Icon(Icons.radar_rounded, size: 18),
              label: const Text('Scan device'),
            ),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      final report = await _atlas.formatAppInventoryReport();
                      _setOutput('APP INVENTORY', report);
                    }),
              icon: const Icon(Icons.apps_rounded, size: 18),
              label: const Text('App inventory'),
            ),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      final report = await _atlas.formatPrivacyReport();
                      _setOutput('PRIVACY REPORT', report);
                    }),
              icon: const Icon(Icons.privacy_tip_outlined, size: 18),
              label: const Text('Privacy report'),
            ),
            OutlinedButton.icon(
              onPressed: _exportAtlas,
              icon: const Icon(Icons.ios_share_rounded, size: 18),
              label: const Text('Export atlas'),
            ),
          ],
        ),
        if (_output.isNotEmpty) ...[
          const SizedBox(height: 16),
          _outputCard(theme),
        ],
        const SizedBox(height: 16),
        Text(
          'RECENT OPERATIONS',
          style: theme.textTheme.labelSmall?.copyWith(
            letterSpacing: 1.2,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        if (_atlas.operations.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('No operations yet.', style: theme.textTheme.bodySmall),
          ),
        for (final op in _atlas.operations.take(8))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.history_rounded, size: 18),
            title: Text(op.action.replaceAll('_', ' ')),
            subtitle: Text(
              op.detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Settings tab
  // ------------------------------------------------------------------

  Widget _settingsTab(ThemeData theme) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: TextField(
            controller: _settingQuery,
            onChanged: _filterSettings,
            decoration: InputDecoration(
              hintText: 'Find a setting: Wi-Fi, battery, hotspot…',
              prefixIcon: const Icon(Icons.search_rounded),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              isDense: true,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_settings.length} settings in the Atlas',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Text('Tap to open', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: _settings.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final setting = _settings[index];
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(vertical: 2),
                leading: const Icon(Icons.tune_rounded, size: 20),
                title: Text(
                  setting.title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${setting.category} — ${setting.description}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => _run(() async {
                  final result = await _atlas.openSetting(setting);
                  _snack(result);
                }),
              );
            },
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Screen tab
  // ------------------------------------------------------------------

  Widget _screenTab(ThemeData theme) {
    final screens = _atlas.screens;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'LIVE SCREEN INSPECTOR',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'JARVIS reads the visible screen through the accessibility '
                  'service, names each control and lists what you can do next.',
                  style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _inspectScreen,
                      icon: const Icon(Icons.visibility_rounded, size: 18),
                      label: const Text('Inspect screen'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              final entry = await _atlas.captureScreen();
                              _snack(
                                entry == null
                                    ? 'Screen not readable. Enable accessibility.'
                                    : 'Saved screen map: ${entry.title}',
                              );
                              setState(() {});
                            }),
                      icon: const Icon(Icons.save_alt_rounded, size: 18),
                      label: const Text('Save map'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_output.isNotEmpty) ...[
          const SizedBox(height: 12),
          _outputCard(theme),
        ],
        const SizedBox(height: 16),
        Text(
          'SAVED SCREEN MAPS (${screens.length})',
          style: theme.textTheme.labelSmall?.copyWith(
            letterSpacing: 1.2,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        if (screens.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'No screen maps yet. Open an app and tap Save map.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        for (final entry in screens.take(20))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.map_outlined),
            title: Text(entry.title),
            subtitle: Text(
              '${entry.appName} · ${entry.elements.length} controls · '
              '${entry.capturedAt.toLocal().toString().split('.').first}',
            ),
            onTap: () => _showScreenMap(entry),
          ),
      ],
    );
  }

  void _showScreenMap(ScreenAtlasEntry entry) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.title),
        content: SizedBox(
          width: double.maxFinite,
          height: 400,
          child: ListView.builder(
            itemCount: entry.elements.length,
            itemBuilder: (context, index) {
              final element = entry.elements[index];
              return ListTile(
                dense: true,
                leading: Icon(
                  element.action == 'type'
                      ? Icons.keyboard_rounded
                      : element.action == 'scroll'
                      ? Icons.swap_vert_rounded
                      : Icons.touch_app_rounded,
                  size: 18,
                ),
                title: Text(element.label),
                subtitle: Text('${element.type} · ${element.action}'),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Sentinel tab
  // ------------------------------------------------------------------

  Widget _sentinelTab(ThemeData theme) {
    final score = _sentinel.score;
    final color = score >= 85
        ? Colors.greenAccent
        : score >= 60
        ? Colors.amber
        : Colors.redAccent;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.shield_rounded, size: 30),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'JARVIS SENTINEL',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.3,
                            ),
                          ),
                          Text(
                            'Apps · Links · Network',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '$score',
                      style: TextStyle(
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                        color: color,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: score / 100,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(8),
                  color: color,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _sentinel.lastScanAt == null
                        ? 'No scan yet.'
                        : 'Last scan: ${_sentinel.lastScanAt!.toLocal()} · '
                              '${_sentinel.appsScanned} apps reviewed · '
                              '${_sentinel.threats.length} findings',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _runSentinel,
                      icon: const Icon(Icons.security_rounded, size: 18),
                      label: const Text('Run full scan'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _auditNetwork,
                      icon: const Icon(Icons.wifi_find_rounded, size: 18),
                      label: const Text('Network audit'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'CHECK A LINK',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _checkLink(),
                  decoration: InputDecoration(
                    hintText: 'Paste a link or website name',
                    prefixIcon: const Icon(Icons.link_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _checkLink,
                    icon: const Icon(Icons.travel_explore_rounded, size: 18),
                    label: const Text('Check for phishing and scams'),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_output.isNotEmpty) ...[
          const SizedBox(height: 12),
          _outputCard(theme),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                'FINDINGS (${_sentinel.threats.length})',
                style: theme.textTheme.labelSmall?.copyWith(
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (_sentinel.threats.isNotEmpty)
              TextButton(
                onPressed: () async {
                  await _sentinel.clearThreats();
                  if (mounted) setState(() {});
                },
                child: const Text('Clear'),
              ),
          ],
        ),
        if (_sentinel.threats.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'No findings stored. Run a scan to check this phone.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        for (final threat in _sentinel.threats.take(25))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              threat.severity == ThreatSeverity.critical ||
                      threat.severity == ThreatSeverity.high
                  ? Icons.dangerous_rounded
                  : threat.severity == ThreatSeverity.medium
                  ? Icons.warning_amber_rounded
                  : Icons.info_outline_rounded,
              color:
                  threat.severity == ThreatSeverity.critical ||
                      threat.severity == ThreatSeverity.high
                  ? Colors.redAccent
                  : threat.severity == ThreatSeverity.medium
                  ? Colors.amber
                  : theme.colorScheme.onSurfaceVariant,
            ),
            title: Text(
              '${threat.severity.label} · ${threat.title}',
              style: const TextStyle(fontSize: 13.5),
            ),
            subtitle: Text(
              threat.detail,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  Widget _outputCard(ThemeData theme) {
    return Card(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _outputTitle,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      fontSize: 12,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copy',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _output));
                    _snack('Copied.');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Close',
                  onPressed: () => setState(() {
                    _output = '';
                    _outputTitle = '';
                  }),
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
            SelectableText(
              _output,
              style: const TextStyle(fontSize: 12.5, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }
}
