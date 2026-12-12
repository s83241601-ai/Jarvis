import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'screen_automation_service.dart';

/// What happened during one ride booking attempt.
class RideBookingOutcome {
  /// True when the drop location was typed into the app.
  final bool destinationSet;
  final String appName;
  final String message;

  const RideBookingOutcome({
    required this.destinationSet,
    required this.appName,
    required this.message,
  });
}

/// Books a cab: opens Uber, Ola or Rapido and types the drop location.
///
/// Flow:
///  1. Read the cab app and the drop place from the sentence.
///  2. Open the app.
///  3. Tap the "Where to?" box and type the place.
///  4. Tap the first matching suggestion.
///
/// The booking itself stays with the user: JARVIS does not pick a ride class
/// and never taps a payment button. The reply says exactly what was done.
class RideBookingService {
  RideBookingService._();
  static final RideBookingService instance = RideBookingService._();

  final ScreenAutomationService _automation = ScreenAutomationService.instance;

  /// Cab apps JARVIS can drive, best first.
  static const List<String> rideApps = [
    'Uber',
    'Ola',
    'Rapido',
    'inDrive',
    'Namma Yatri',
  ];

  static final RegExp _rideWord = RegExp(
    r'\b(?:cab|taxi|auto|rickshaw|ricksha|ride|uber|ola|rapido|indrive|namma\s?yatri)\b',
    caseSensitive: false,
  );

  static final RegExp _rideVerb = RegExp(
    r'\b(?:book|booking|call|get|hail|order|grab|need|want|arrange|take|find)\b',
    caseSensitive: false,
  );

  /// True for "book a cab to the airport", "call me an uber", "cab to office".
  static bool looksLikeRideRequest(String text) {
    final t = text.toLowerCase();
    if (!_rideWord.hasMatch(t)) return false;
    if (_rideVerb.hasMatch(t)) return true;
    return RegExp(r'\b(?:cab|taxi|auto|ride)\b\s+to\b').hasMatch(t);
  }

  /// The pick-up style sentence that is not a booking, e.g. "open uber settings".
  static bool isAppOnlyRequest(String text) {
    final t = text.toLowerCase().trim();
    return t.startsWith('open ') ||
        t.startsWith('launch ') ||
        t.startsWith('start ');
  }

  /// Reads the app name from the sentence, or null.
  static String? extractApp(String text) {
    final t = text.toLowerCase();
    for (final app in rideApps) {
      if (t.contains(app.toLowerCase())) return app;
    }
    if (t.contains('namma yatri')) return 'Namma Yatri';
    return null;
  }

  /// Reads the drop place from the sentence, or null when none is given.
  static String? extractDestination(String text) {
    final clean = text
        .trim()
        .replaceAll(RegExp(r'[.!?]+$'), '')
        .replaceAll(RegExp(r'^(?:hey\s+jarvis|jarvis)[,\s]+', caseSensitive: false), '');
    final matches = RegExp(
      r'\b(?:to|at|for|towards|near)\s+(.+)$',
      caseSensitive: false,
    ).allMatches(clean);
    if (matches.isEmpty) return null;

    var place = matches.last.group(1)!.trim();
    // Drop trailing polite words and ride words that are not a place.
    place = place
        .replaceAll(
          RegExp(
            r'[\s,]*(?:please|now|sir|bro|quickly|right now|immediately)[.!?]*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    // "book a cab to office and come" keeps only the place part.
    final andSplit = RegExp(
      r'\s+(?:and|then)\s+',
      caseSensitive: false,
    ).firstMatch(place);
    if (andSplit != null) place = place.substring(0, andSplit.start).trim();
    place = place.replaceAll(RegExp(r'^["\x27]+|["\x27]+$'), '').trim();
    if (place.isEmpty) return null;

    final lower = place.toLowerCase();
    // A place that is only a ride word is not a place.
    if (lower.length < 2 || _rideWord.hasMatch(lower) && lower.split(' ').length < 2) {
      return null;
    }
    if (lower == 'me' || lower == 'one' || lower == 'a cab' || lower == 'a ride') {
      return null;
    }
    return place;
  }

  /// Opens the cab app and types [destination] as the drop location.
  Future<RideBookingOutcome> book({
    required String request,
    String? appName,
    String? destination,
  }) async {
    final app = await _pickApp(appName ?? extractApp(request));
    if (app == null) {
      return const RideBookingOutcome(
        destinationSet: false,
        appName: '',
        message:
            'No cab app found on the phone, sir. Install Uber, Ola or Rapido '
            'first.',
      );
    }

    final opened = await AppLauncherService.instance.launch(app);
    if (opened == null) {
      return RideBookingOutcome(
        destinationSet: false,
        appName: app,
        message: 'I could not open $app, sir.',
      );
    }

    final place = (destination ?? extractDestination(request))?.trim();
    if (place == null || place.isEmpty) {
      return RideBookingOutcome(
        destinationSet: false,
        appName: app,
        message:
            '$app is open, sir. Tell me the drop location and I will type it '
            'for you.',
      );
    }

    if (!await _automation.isServiceEnabled()) {
      return RideBookingOutcome(
        destinationSet: false,
        appName: app,
        message:
            'I opened $app, sir. The accessibility service is off, so please '
            'type "$place" as the drop location.',
      );
    }

    // Let the app draw its first screen.
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    final typed = await _typeDestination(place);
    if (!typed) {
      return RideBookingOutcome(
        destinationSet: false,
        appName: app,
        message:
            'I opened $app, sir, but I could not find the drop location box. '
            'Tap it and type "$place".',
      );
    }

    final picked = await _tapSuggestion(place);
    return RideBookingOutcome(
      destinationSet: true,
      appName: app,
      message: picked
          ? 'Drop location set to $place in $app, sir. Pick your ride and tap '
                'Book.'
          : 'Drop location "$place" is typed in $app, sir. Tap the right '
                'suggestion, pick your ride and book.',
    );
  }

  /// Best installed cab app, or null when none is installed.
  Future<String?> _pickApp(String? preferred) async {
    if (preferred != null && preferred.trim().isNotEmpty) {
      final found = await AppLauncherService.instance.findApp(preferred);
      if (found != null) return found.name;
    }
    for (final name in rideApps) {
      final found = await AppLauncherService.instance.findApp(name);
      if (found != null) return found.name;
    }
    return null;
  }

  /// Labels that mark the drop-location box.
  static final RegExp _dropHint = RegExp(
    r'where\s*(?:to|are you going|would you like to go)|where can we take you|'
    r'drop|destination|going to|enter.*(?:location|place|address)|'
    r'search.*(?:place|location|address)',
    caseSensitive: false,
  );

  /// Labels that mark the pick-up box, which must never get the drop place.
  static final RegExp _pickupHint = RegExp(
    r'pick.?up|current location|start location|where from',
    caseSensitive: false,
  );

  /// Finds the drop-location box, taps it, and types [place].
  Future<bool> _typeDestination(String place) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final nodes = await _automation.dumpScreen();
      final field = findDropField(nodes);
      if (field != null) {
        await _automation.clickNode(field);
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (field.isEditable && await _typeInto(place)) return true;
        // A tap on a "Where to?" button opens the search screen. The next
        // pass looks for the text box on that screen.
        await Future<void>.delayed(const Duration(milliseconds: 700));
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    }
    return false;
  }

  /// Types [place] into the focused box. Paste first, then key events.
  Future<bool> _typeInto(String place) async {
    try {
      await Clipboard.setData(ClipboardData(text: place));
    } catch (_) {}
    if (await _automation.pasteClipboard()) return true;
    if (await _automation.typeText(place)) return true;
    // The box may need a moment after it gains focus.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return _automation.typeText(place);
  }

  /// The best drop-location input on the screen, or null.
  ///
  /// A labelled drop box beats an unlabelled one, and the pick-up box is
  /// skipped so the drop place is never typed there.
  @visibleForTesting
  static ScreenNode? findDropField(List<ScreenNode> nodes) {
    ScreenNode? best;
    var bestScore = 0;
    for (final n in nodes) {
      if (!n.isEnabled || !n.isInteractive) continue;
      final label = n.label;
      final isDrop = label.isNotEmpty && _dropHint.hasMatch(label);
      var score = 0;
      if (isDrop) score += 10;
      if (!isDrop && label.isNotEmpty && _pickupHint.hasMatch(label)) score -= 10;
      if (n.isEditable) score += 4;
      if (n.isClickable) score += 1;
      // An unlabelled box is only a last resort.
      if (label.isEmpty) score -= 3;
      if (score > bestScore) {
        bestScore = score;
        best = n;
      }
    }
    return best;
  }

  /// Taps the first suggestion that contains the place.
  Future<bool> _tapSuggestion(String place) async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final words = place
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.length > 2)
        .toList();
    for (var attempt = 0; attempt < 3; attempt++) {
      final nodes = await _automation.dumpScreen();
      for (final n in nodes) {
        if (!n.isEnabled || !n.hasLabel) continue;
        if (!n.isClickable && !n.isEditable) continue;
        final label = n.label.toLowerCase();
        if (label.length < 3) continue;
        if (words.isEmpty) continue;
        if (words.every(label.contains) || label.contains(place.toLowerCase())) {
          if (await _automation.clickNode(n)) {
            await Future<void>.delayed(const Duration(milliseconds: 800));
            return true;
          }
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    return false;
  }

  /// Debug helper: true when the place text is on screen.
  @visibleForTesting
  static bool screenShows(List<ScreenNode> nodes, String place) {
    final lower = place.toLowerCase();
    return nodes.any((ScreenNode n) => n.label.toLowerCase().contains(lower));
  }
}
