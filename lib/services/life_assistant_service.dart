import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'ride_booking_service.dart';
import 'screen_automation_service.dart';

/// An everyday job JARVIS can start from one spoken sentence.
enum LifeDomain { food, travel, shopping, bills, email }

/// What one spoken request is about.
///
/// The fields are the slots JARVIS must know before it can act:
/// [items] for food and shopping, [place] and [mode] for travel, [address] for
/// email. A null slot means JARVIS must ask for it.
class LifeRequest {
  final LifeDomain domain;

  /// The sentence the user said.
  final String raw;

  /// App name the user named, or null.
  final String? service;

  /// Drop place, city or area.
  final String? place;

  /// Food or product text.
  final String? items;

  /// train, bus, flight, hotel, movie or event.
  final String? mode;

  /// Email address.
  final String? address;

  /// "tomorrow", "tonight", or null.
  final String? when;

  const LifeRequest({
    required this.domain,
    required this.raw,
    this.service,
    this.place,
    this.items,
    this.mode,
    this.address,
    this.when,
  });

  LifeRequest copyWith({
    String? service,
    String? place,
    String? items,
    String? mode,
    String? address,
    String? when,
  }) => LifeRequest(
    domain: domain,
    raw: raw,
    service: service ?? this.service,
    place: place ?? this.place,
    items: items ?? this.items,
    mode: mode ?? this.mode,
    address: address ?? this.address,
    when: when ?? this.when,
  );

  /// The slot JARVIS still needs, or null when the request is complete.
  String? get missing {
    switch (domain) {
      case LifeDomain.email:
        if (address == null || address!.trim().isEmpty) return 'address';
        return null;
      case LifeDomain.travel:
        if (place == null || place!.trim().isEmpty) return 'place';
        return null;
      case LifeDomain.food:
      case LifeDomain.shopping:
        if (items == null || items!.trim().isEmpty) return 'items';
        return null;
      case LifeDomain.bills:
        return null;
    }
  }

  /// Spoken question for the missing slot.
  String get question {
    switch (missing) {
      case 'items':
        return domain == LifeDomain.food
            ? 'What should I order, sir?'
            : 'What should I buy, sir?';
      case 'place':
        if (mode == 'hotel') return 'Which city should I look in, sir?';
        if (mode == 'movie' || mode == 'event') {
          return 'Which city or theatre, sir?';
        }
        return mode == null
            ? 'Where should I go, sir?'
            : 'Where should I take the $mode from, sir?';
      case 'address':
        return 'What is the email address, sir?';
      default:
        return 'Tell me one more detail, sir.';
    }
  }

  /// Short line JARVIS says while it works.
  String get ack {
    switch (domain) {
      case LifeDomain.food:
        return 'Looking for $items, sir.';
      case LifeDomain.shopping:
        return 'Searching for $items, sir.';
      case LifeDomain.travel:
        return mode == null
            ? 'Checking travel options to $place, sir.'
            : 'Checking $mode options${place == null ? '' : ' to $place'}, sir.';
      case LifeDomain.bills:
        return 'Opening the bill payment app, sir. It needs your own tap to pay.';
      case LifeDomain.email:
        return 'Opening a new email, sir.';
    }
  }

  // ------------------------------------------------------------------
  // Reading the sentence
  // ------------------------------------------------------------------

  static final RegExp _foodWord = RegExp(
    r'\b(?:food|eat|hungry|pizza|pizzas|burger|biryani|coffee|meal|snack|'
    r'lunch|dinner|breakfast|swiggy|zomato|eatsure|dominos|kfc|mcdonald|'
    r'chicken|noodles|thali|dosa|samosa|ice cream)\b',
    caseSensitive: false,
  );

  static final RegExp _travelWord = RegExp(
    r'\b(?:trains?|buses?|flights?|planes?|hotels?|movies?|cinema|tickets?|shows?|'
    r'events?|'
    r'concert|irctc|redbus|makemytrip|bookmyshow|oyo|ixigo|indigo|travel)\b',
    caseSensitive: false,
  );

  static final RegExp _shopWord = RegExp(
    r'\b(?:buy|purchase|shopping|amazon|flipkart|myntra|meesho|product|'
    r'phone case|headphone|charger|shoes|shirt|price)\b',
    caseSensitive: false,
  );

  static final RegExp _billWord = RegExp(
    r'\b(?:bill|recharge|electricity|gas bill|water bill|dth|prepaid|'
    r'postpaid|mobile recharge)\b',
    caseSensitive: false,
  );

  static const List<String> foodApps = ['Swiggy', 'Zomato', 'Eatsure'];
  static const List<String> shoppingApps = ['Amazon', 'Flipkart', 'Myntra'];
  static const List<String> billApps = ['Google Pay', 'PhonePe', 'Paytm'];

  static const Map<String, List<String>> travelApps = {
    'train': ['IRCTC Rail Connect', 'Confirmtkt', 'MakeMyTrip'],
    'bus': ['RedBus', 'Abhibus', 'MakeMyTrip'],
    'flight': ['MakeMyTrip', 'ixigo', 'IndiGo'],
    'hotel': ['MakeMyTrip', 'OYO', 'Booking.com'],
    'movie': ['BookMyShow', 'PVR Cinemas', 'Paytm'],
    'event': ['BookMyShow', 'Paytm Insider'],
  };

  /// Reads a request from [text]. Returns null when the sentence is not an
  /// everyday service job, so other JARVIS paths keep it.
  static LifeRequest? parse(String text, {String? usualFood}) {
    final clean = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return null;
    final lower = clean.toLowerCase().replaceAll(RegExp(r'[.!?]+$'), '').trim();
    if (lower.length < 3) return null;

    // "open Swiggy" is an app launch, and a cab is the ride path.
    if (RegExp(r'^(?:open|launch|start)\s').hasMatch(lower)) return null;
    if (RideBookingService.looksLikeRideRequest(clean)) return null;
    // A question is talk, not a job.
    if (RegExp(
      r'^(?:what|why|who|how|when|where)\b',
    ).hasMatch(lower) &&
        !RegExp(r'\b(?:book|order|buy|find|search|check)\b').hasMatch(lower)) {
      return null;
    }

    final when = _timeWord(lower);
    final app = _appInText(lower);

    // 1. Email: "send an email to boss@mail.com".
    if (RegExp(r'\b(?:e-?mail|mail)\b').hasMatch(lower) &&
        RegExp(r'^(?:send|write|compose|draft|make)\b').hasMatch(lower)) {
      final address = RegExp(
        r'[\w.+-]+@[\w-]+\.[\w.]+',
      ).firstMatch(clean)?.group(0);
      return LifeRequest(
        domain: LifeDomain.email,
        raw: clean,
        address: address,
      );
    }

    // 2. Travel and tickets.
    if (_travelWord.hasMatch(lower)) {
      final mode = _travelMode(lower);
      final place = _placeIn(clean);
      return LifeRequest(
        domain: LifeDomain.travel,
        raw: clean,
        service: app,
        place: place,
        mode: mode,
        when: when,
      );
    }

    // 3. Food.
    if (_foodWord.hasMatch(lower)) {
      var items = _cleanTail(
        _afterVerb(clean, 'order|get|bring|deliver|have|want|need'),
      );
      if (items != null) {
        final low = items.toLowerCase();
        if (RegExp(r'^(?:my\s+)?usual(?:\s+(?:food|order))?$').hasMatch(low)) {
          items = (usualFood == null || usualFood.isEmpty) ? null : usualFood;
        } else if (RegExp(
          r'^(?:some\s+|any\s+)?(?:food|something|anything|snacks?)$',
        ).hasMatch(low)) {
          items = null;
        }
      }
      return LifeRequest(
        domain: LifeDomain.food,
        raw: clean,
        service: app,
        items: items,
      );
    }

    // 4. Shopping.
    if (_shopWord.hasMatch(lower)) {
      final items = _cleanTail(
        _afterVerb(clean, 'buy|purchase|order|get|find|compare|search for'),
      );
      return LifeRequest(
        domain: LifeDomain.shopping,
        raw: clean,
        service: app,
        items: items,
      );
    }

    // 5. Bills and recharge.
    if (_billWord.hasMatch(lower)) {
      return LifeRequest(domain: LifeDomain.bills, raw: clean, service: app);
    }

    return null;
  }

  static String? _timeWord(String lower) {
    final m = RegExp(
      r'\b(tomorrow|today|tonight|this (?:morning|evening)|next week)\b',
    ).firstMatch(lower);
    return m?.group(1);
  }

  static String? _travelMode(String lower) {
    if (RegExp(r'\b(?:train|irctc)\b').hasMatch(lower)) return 'train';
    if (RegExp(r'\b(?:bus|redbus)\b').hasMatch(lower)) return 'bus';
    if (RegExp(r'\b(?:flight|plane|air|indigo|ixigo)\b').hasMatch(lower)) {
      return 'flight';
    }
    if (RegExp(r'\b(?:hotels?|oyo|stay|room)\b').hasMatch(lower)) return 'hotel';
    if (RegExp(r'\b(?:movies?|cinema|shows?|bookmyshow)\b').hasMatch(lower)) {
      return 'movie';
    }
    if (RegExp(r'\b(?:events?|concert)\b').hasMatch(lower)) return 'event';
    return null;
  }

  static String? _appInText(String lower) {
    for (final app in [
      ...foodApps,
      ...shoppingApps,
      ...billApps,
      'IRCTC',
      'RedBus',
      'MakeMyTrip',
      'BookMyShow',
      'OYO',
      'ixigo',
      'Paytm',
    ]) {
      if (lower.contains(app.toLowerCase())) return app;
    }
    return null;
  }

  /// Text after the first request verb, or null.
  static String? _afterVerb(String text, String verbs) {
    final m = RegExp(
      '^(?:please\\s+)?(?:can you\\s+|could you\\s+|i want to\\s+|'
      'i need to\\s+|i want\\s+|i need\\s+)?(?:$verbs)\\s+(.+)',
      caseSensitive: false,
    ).firstMatch(text.trim());
    return m?.group(1)?.trim();
  }

  /// Removes polite words, app names and time words from a slot value.
  static String? _cleanTail(String? value) {
    if (value == null) return null;
    var v = value
        .replaceAll(
          RegExp(
            r'\s+(?:please|now|for me|right now|quickly)\b.*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\s+(?:on|from|in|via)\s+(?:swiggy|zomato|eatsure|amazon|flipkart|'
            r'myntra|meesho|paytm|google pay|phonepe)\b.*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\b(?:tomorrow|today|tonight|this morning|this evening|next week)\b',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[.!?]+$'), '')
        .trim();
    v = v.replaceAll(RegExp(r'^(?:a|an|the)\s+', caseSensitive: false), '').trim();
    return v.isEmpty ? null : v;
  }

  /// Place after "to", "in", "at" or "near", or null.
  static String? _placeIn(String text) {
    final matches = RegExp(
      r'\b(?:to|in|at|for|near|towards)\s+(.+)$',
      caseSensitive: false,
    ).allMatches(text);
    if (matches.isEmpty) return null;
    return _cleanTail(matches.last.group(1));
  }
}

/// What one everyday job did.
class LifeOutcome {
  final bool done;
  final String message;
  const LifeOutcome(this.done, this.message);
}

/// One module for everyday voice jobs: food, travel, shopping, bills and
/// email.
///
/// How it works:
///  1. Read the sentence into a [LifeRequest].
///  2. Ask one short question for each missing slot.
///  3. Open the right app and put the search text in its search box, or open
///     a web search when no app is installed.
///  4. Say what actually happened.
///
/// JARVIS never places an order, books a seat or pays. The last tap always
/// stays with the user, and every reply says so.
class LifeAssistantService {
  LifeAssistantService._();
  static final LifeAssistantService instance = LifeAssistantService._();

  final ScreenAutomationService _automation = ScreenAutomationService.instance;
  final AppLauncherService _apps = AppLauncherService.instance;

  LifeRequest? _pending;
  DateTime? _pendingAt;

  static const Duration _pendingLife = Duration(minutes: 3);

  /// True when JARVIS asked a question and waits for the answer.
  bool get hasPending =>
      _pending != null &&
      _pendingAt != null &&
      DateTime.now().difference(_pendingAt!) < _pendingLife;

  /// True when [text] could be an everyday job. Cheap check for the hot path.
  static bool looksLikeRequest(String text) =>
      LifeRequest.parse(text) != null;

  /// Reads a request with saved preferences applied.
  Future<LifeRequest?> parseRequest(String text) async {
    final usual = await preference('usual_food');
    return LifeRequest.parse(text, usualFood: usual);
  }

  /// Remembers the open question so the next sentence fills the slot.
  void setPending(LifeRequest request) {
    _pending = request;
    _pendingAt = DateTime.now();
  }

  void clearPending() {
    _pending = null;
    _pendingAt = null;
  }

  /// Fills the open slot from [answer]. Returns null when [answer] is not a
  /// slot value, so the other JARVIS paths can read it instead.
  LifeRequest? applyAnswer(LifeRequest request, String answer) {
    final a = answer.trim().replaceAll(RegExp(r'[.!?]+$'), '').trim();
    if (a.isEmpty || a.split(RegExp(r'\s+')).length > 8) return null;
    // A sentence that starts another job replaces the open question.
    if (_newJobWord.hasMatch(a.toLowerCase())) return null;

    switch (request.missing) {
      case 'items':
        return request.copyWith(items: a);
      case 'place':
        return request.copyWith(place: a);
      case 'address':
        return request.copyWith(address: a);
    }
    return null;
  }

  static final RegExp _newJobWord = RegExp(
    r'\b(?:open|launch|play|pause|turn|remind|navigate|call|send|text|search|'
    r'google|set|alarm|volume|torch|book|order|buy|find|install|cancel|stop|'
    r'what|why|how|who|tell|weather|news|message)\b',
    caseSensitive: false,
  );

  /// Handles the answer to the last question. Returns the spoken reply, or
  /// null when there is no open question or the sentence is not an answer.
  Future<String?> takeFollowUp(String text) async {
    if (!hasPending) return null;
    final request = _pending!;
    final clean = text.trim();
    if (clean.isEmpty) return null;

    if (RegExp(
      r'^(?:no|nah|cancel|never mind|forget it|leave it)\b',
      caseSensitive: false,
    ).hasMatch(clean)) {
      clearPending();
      return 'Cancelled, sir.';
    }

    final next = applyAnswer(request, clean);
    if (next == null) {
      clearPending();
      return null;
    }
    if (next.missing != null) {
      setPending(next);
      return next.question;
    }
    clearPending();
    final outcome = await run(next);
    return outcome.message;
  }

  // ------------------------------------------------------------------
  // Preferences (section K)
  // ------------------------------------------------------------------

  static const Map<String, String> _prefNames = {
    'home': 'home',
    'work': 'work',
    'usual food': 'usual_food',
    'cab app': 'ride_app',
    'cab service': 'ride_app',
    'food app': 'food_app',
    'food service': 'food_app',
    'shopping app': 'shopping_app',
  };

  Future<String?> preference(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getString('life_pref_$key');
      if (value == null || value.trim().isEmpty) return null;
      return value.trim();
    } catch (_) {
      return null;
    }
  }

  Future<void> setPreference(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('life_pref_$key', value.trim());
    } catch (_) {}
  }

  /// Reads "set my home to office", "my usual food is masala dosa".
  /// Returns the spoken reply, or null when the sentence is not a preference.
  Future<String?> handlePreference(String text) async {
    final m = RegExp(
      r'^(?:set|change|remember|save)\s+my\s+(home|work|usual food|cab app|'
      r'cab service|food app|food service|shopping app)\s+(?:is|to|as)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(text.trim());
    if (m == null) return null;
    final name = m.group(1)!.toLowerCase();
    final value = m.group(2)!
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[.!?]+$'), '')
        .trim();
    final key = _prefNames[name];
    if (key == null || value.isEmpty) return null;
    await setPreference(key, value);
    return 'Noted, sir. Your $name is now $value.';
  }

  // ------------------------------------------------------------------
  // Running the job
  // ------------------------------------------------------------------

  Future<LifeOutcome> run(LifeRequest request) async {
    switch (request.domain) {
      case LifeDomain.email:
        return _openEmail(request);
      case LifeDomain.bills:
        return _openBills(request);
      case LifeDomain.food:
        return _searchInApp(
          request,
          prefKey: 'food_app',
          defaults: LifeRequest.foodApps,
          query: request.items!,
        );
      case LifeDomain.shopping:
        return _searchInApp(
          request,
          prefKey: 'shopping_app',
          defaults: LifeRequest.shoppingApps,
          query: request.items!,
        );
      case LifeDomain.travel:
        return _searchTravel(request);
    }
  }

  Future<LifeOutcome> _searchInApp(
    LifeRequest request, {
    required String prefKey,
    required List<String> defaults,
    required String query,
  }) async {
    final saved = await preference(prefKey);
    final opened = await _openBest([
      ?request.service,
      ?saved,
      ...defaults,
    ]);

    if (opened == null) {
      return _webSearch(query, request);
    }

    final typed = await _typeSearch(query);
    return LifeOutcome(
      typed,
      typed
          ? '$opened is open with "$query" in the search box, sir. The '
                'results are on screen. Pick one and pay there; I do not place '
                'orders or pay for you.'
          : '$opened is open, sir. I could not find its search box, so please '
                'type "$query" yourself.',
    );
  }

  Future<LifeOutcome> _searchTravel(LifeRequest request) async {
    final mode = request.mode ?? 'travel';
    final parts = <String>[
      mode == 'travel' ? 'travel' : mode,
      if (request.place != null) 'to ${request.place}',
      if (request.when != null) request.when!,
    ];
    final query = parts.join(' ');
    final apps = LifeRequest.travelApps[mode] ?? const <String>[];

    final opened = await _openBest([
      if (request.service != null) request.service!,
      ...apps,
    ]);
    if (opened == null) return _webSearch(query, request);

    final typed = await _typeSearch(query);
    return LifeOutcome(
      typed,
      typed
          ? '$opened is open with "$query" in the search box, sir. Check the '
                'options there. I will not pick a seat or pay for you.'
          : '$opened is open, sir. Type "$query" there and check the options.',
    );
  }

  Future<LifeOutcome> _openBills(LifeRequest request) async {
    final opened = await _openBest([
      if (request.service != null) request.service!,
      ...LifeRequest.billApps,
    ]);
    if (opened == null) {
      return const LifeOutcome(
        false,
        'No bill payment app is installed, sir. Install Google Pay or PhonePe '
        'and ask me again.',
      );
    }
    return LifeOutcome(
      true,
      '$opened is open, sir. Pick the bill or recharge and pay there. I do not '
      'move money for you.',
    );
  }

  Future<LifeOutcome> _openEmail(LifeRequest request) async {
    final address = request.address!.trim();
    final uri = Uri(
      scheme: 'mailto',
      path: address,
      queryParameters: {'subject': ''},
    );
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) {
        return LifeOutcome(
          true,
          'I opened a new email to $address, sir. Type the message and tap '
          'Send.',
        );
      }
    } catch (_) {}
    return LifeOutcome(
      false,
      'I could not open the email app, sir. Check that an email app is '
      'installed and signed in.',
    );
  }

  Future<LifeOutcome> _webSearch(String query, LifeRequest request) async {
    final uri = Uri.parse(
      'https://www.google.com/search?q=${Uri.encodeQueryComponent(query)}',
    );
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) {
        return LifeOutcome(
          true,
          'No app for this is installed, sir. I opened a web search for '
          '"$query" in the browser. Pick a result and finish there.',
        );
      }
    } catch (_) {}
    return LifeOutcome(
      false,
      'I could not open a browser or an app for "$query", sir.',
    );
  }

  /// Opens the first installed app from [names].
  Future<String?> _openBest(List<String> names) async {
    final seen = <String>{};
    for (final name in names) {
      final key = name.trim().toLowerCase();
      if (key.isEmpty || !seen.add(key)) continue;
      final app = await _apps.findApp(name);
      if (app == null) continue;
      final opened = await _apps.launch(app.name);
      if (opened != null) return opened;
    }
    return null;
  }

  // ------------------------------------------------------------------
  // Typing into the app
  // ------------------------------------------------------------------

  static final RegExp _searchHint = RegExp(
    r'search|find|look for|what are you|dish|restaurant|item|product|'
    r'where to|destination|city|from|to\b',
    caseSensitive: false,
  );

  /// Puts [text] in the search box of the app on screen.
  Future<bool> _typeSearch(String text) async {
    if (!await _automation.isServiceEnabled()) return false;
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    for (var attempt = 0; attempt < 3; attempt++) {
      final nodes = await _automation.dumpScreen();
      final field = findSearchField(nodes);
      if (field != null) {
        await _automation.clickNode(field);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        try {
          await Clipboard.setData(ClipboardData(text: text));
        } catch (_) {}
        if (await _automation.pasteClipboard()) return true;
        if (await _automation.typeText(text)) return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }
    return false;
  }

  /// The best search box on the screen, or null.
  @visibleForTesting
  static ScreenNode? findSearchField(List<ScreenNode> nodes) {
    ScreenNode? labelled;
    ScreenNode? blank;
    for (final n in nodes) {
      if (!n.isEnabled || !n.isEditable) continue;
      if (n.hasLabel && _searchHint.hasMatch(n.label)) {
        labelled ??= n;
      } else {
        blank ??= n;
      }
    }
    return labelled ?? blank;
  }
}
