import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

/// One planned trip between two places.
class RoutePlan {
  final String origin;
  final String destination;
  final double distanceKm;
  final int durationMinutes;
  final String travelMode; // driving, walking, cycling
  final bool isLive; // route came from the routing service
  final bool isEstimate; // straight-line estimate, not a real route
  final String? warning;

  const RoutePlan({
    required this.origin,
    required this.destination,
    required this.distanceKm,
    required this.durationMinutes,
    this.travelMode = 'driving',
    this.isLive = false,
    this.isEstimate = false,
    this.warning,
  });

  String get modeWord => switch (travelMode) {
    'walking' => 'walk',
    'cycling' => 'cycle ride',
    _ => 'drive',
  };

  /// The spoken brief before Google Maps opens.
  String get spokenBrief {
    final distance = NavigationService.formatDistance(distanceKm);
    final duration = NavigationService.formatDuration(durationMinutes);
    final base =
        'Sir, $origin to $destination is $distance. '
        'The $modeWord takes about $duration in normal traffic.';
    if (isEstimate) {
      return '$base This is a straight-line estimate because the route '
          'service did not answer.';
    }
    if (isLive) {
      return '$base Opening Google Maps directions now.';
    }
    return '$base Opening Google Maps directions now.';
  }

  Uri get mapsUri => NavigationService.googleMapsUri(
    origin: origin,
    destination: destination,
    travelMode: travelMode,
  );
}

/// Where a navigation request ended up.
class NavigationOutcome {
  final String reply;
  final RoutePlan? plan;
  const NavigationOutcome(this.reply, {this.plan});
}

/// 🗺️ MAP & ROUTE ASSISTANT.
///
/// Flow:
///  1. "Jarvis, set location from Delhi to Jaipur."
///  2. JARVIS finds both places, asks OpenStreetMap for the road route, and
///     briefs the distance and the normal drive time.
///  3. JARVIS opens Google Maps directions with both places filled in.
///
/// It also answers "How far is Delhi from Jaipur?" and "Directions from
/// Mumbai to Pune by car". Any two places work, not only the examples.
///
/// Honest limits:
///  - The route service (OSRM / OpenStreetMap) gives a normal free-flow time.
///    It has no live traffic. The brief says "normal traffic", not live.
///  - Place lookup is a text search. Two places with the same name can resolve
///    to the wrong town. The brief repeats the names JARVIS used, so you can
///    check before you drive.
///  - If the lookups fail, the brief says it is an estimate or that the place
///    was not found. It never invents a distance.
class NavigationService {
  NavigationService._();
  static final NavigationService instance = NavigationService._();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  final http.Client _client = http.Client();

  static const List<String> _navWords = [
    'direction',
    'navigate',
    'navigation',
    'route',
    'map',
    'maps',
    'distance',
    'how far',
    'how long',
    'drive',
    'driving',
    'take me',
    'set location',
    'travel',
    'trip',
    'go to',
  ];

  static const List<String> _hereWords = [
    'my location',
    'current location',
    'here',
    'my place',
    'where i am',
  ];

  /// Reads two place names from a spoken request. Returns null when the
  /// sentence does not contain a clear "A to B" or "between A and B" pair.
  static ({String origin, String destination})? parseRoute(String text) {
    var cleaned = text.trim();
    cleaned = cleaned.replaceFirst(
      RegExp(r'^(hey\s+)?jarvis[,\s]+', caseSensitive: false),
      '',
    );
    // Strip polite and app words from the end, one at a time.
    final trailing = RegExp(
      r'[\s,.]*(please|on google maps|in google maps|on maps|in maps|for me)[\s,.]*$',
      caseSensitive: false,
    );
    var guard = 0;
    while (trailing.hasMatch(cleaned) && guard < 5) {
      cleaned = cleaned.replaceFirst(trailing, '');
      guard++;
    }

    String? origin;
    String? destination;

    final fromTo = RegExp(
      r'from\s+(.+?)\s+to\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (fromTo != null) {
      origin = fromTo.group(1);
      destination = fromTo.group(2);
    }

    if (origin == null) {
      final between = RegExp(
        r'between\s+(.+?)\s+and\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(cleaned);
      if (between != null) {
        origin = between.group(1);
        destination = between.group(2);
      }
    }

    if (origin == null) {
      final far = RegExp(
        r'how\s+far\s+is\s+(.+?)\s+from\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(cleaned);
      if (far != null) {
        destination = far.group(1);
        origin = far.group(2);
      }
    }

    if (origin == null || destination == null) return null;

    origin = _cleanPlace(origin);
    destination = _cleanPlace(destination);
    if (origin.isEmpty || destination.isEmpty) return null;
    if (origin.toLowerCase() == destination.toLowerCase()) return null;
    if (origin.length > 70 || destination.length > 70) return null;
    return (origin: origin, destination: destination);
  }

  static String _cleanPlace(String value) {
    var place = value.trim();
    place = place.replaceFirst(
      RegExp(r'^(the|a|an)\s+', caseSensitive: false),
      '',
    );
    place = place.replaceFirst(
      RegExp(
        r'\s+(by|in|on)\s+(car|bike|cycle|walk|walking|bus|train|foot)\.?$',
        caseSensitive: false,
      ),
      '',
    );
    place = place.replaceAll(RegExp(r'[?.!,]+$'), '').trim();
    if (_hereWords.contains(place.toLowerCase())) return 'My location';
    return place;
  }

  /// True when the sentence is a map or route request with two places.
  static bool isNavigationRequest(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('build') ||
        lower.contains('develop') ||
        lower.contains('create a website')) {
      return false;
    }
    final hasNavWord = _navWords.any(lower.contains);
    if (!hasNavWord) return false;
    return parseRoute(text) != null;
  }

  static String detectTravelMode(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('walk') || lower.contains('on foot')) return 'walking';
    if (lower.contains('cycle') ||
        lower.contains('bike') ||
        lower.contains('bicycle')) {
      return 'cycling';
    }
    return 'driving';
  }

  static String formatDistance(double km) {
    if (km < 1) return '${(km * 1000).round()} metres';
    if (km < 10) return '${km.toStringAsFixed(1)} kilometres';
    return '${km.round()} kilometres';
  }

  static String formatDuration(int minutes) {
    if (minutes < 1) return 'less than a minute';
    if (minutes < 60) return '$minutes minutes';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    final hourWord = hours == 1 ? 'hour' : 'hours';
    if (rest == 0) return '$hours $hourWord';
    return '$hours $hourWord $rest minutes';
  }

  static Uri googleMapsUri({
    required String origin,
    required String destination,
    String travelMode = 'driving',
  }) {
    return Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&origin=${Uri.encodeComponent(origin)}'
      '&destination=${Uri.encodeComponent(destination)}'
      '&travelmode=$travelMode',
    );
  }

  static double haversineKm(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const earthKm = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return earthKm * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  // ------------------------------------------------------------------
  // Network
  // ------------------------------------------------------------------

  Future<({double lat, double lon})?> _geocode(String place) async {
    if (place == 'My location') return _deviceLocation();
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/search?q=${Uri.encodeComponent(place)}'
        '&format=json&limit=1',
      );
      final res = await _client
          .get(uri, headers: {'User-Agent': 'PrivateAgent-Jarvis/1.0'})
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List?;
        if (list != null && list.isNotEmpty) {
          final lat = double.tryParse('${list[0]['lat']}');
          final lon = double.tryParse('${list[0]['lon']}');
          if (lat != null && lon != null) return (lat: lat, lon: lon);
        }
      }
    } catch (e) {
      debugPrint('[NavigationService] Geocode failed for $place: $e');
    }
    return null;
  }

  Future<({double lat, double lon})?> _deviceLocation() async {
    try {
      var status = await Permission.locationWhenInUse.status;
      if (!status.isGranted) {
        status = await Permission.locationWhenInUse.request();
      }
      if (!status.isGranted) return null;
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'getLastKnownLocation',
      );
      final lat = (map?['lat'] as num?)?.toDouble();
      final lon = (map?['lon'] as num?)?.toDouble();
      if (lat == null || lon == null) return null;
      return (lat: lat, lon: lon);
    } catch (_) {
      return null;
    }
  }

  /// Plans the route. Never invents a distance: it throws when both places
  /// cannot be found.
  Future<RoutePlan> planRoute({
    required String origin,
    required String destination,
    String travelMode = 'driving',
  }) async {
    final start = await _geocode(origin);
    final end = await _geocode(destination);

    if (start == null || end == null) {
      final missing = [
        if (start == null) origin,
        if (end == null) destination,
      ].join(' and ');
      throw NavigationException('I could not find $missing, sir.');
    }

    final profile = switch (travelMode) {
      'walking' => 'foot',
      'cycling' => 'bike',
      _ => 'driving',
    };

    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/$profile/'
        '${start.lon},${start.lat};${end.lon},${end.lat}?overview=false',
      );
      final res = await _client.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final routes = data['routes'] as List?;
        if (routes != null && routes.isNotEmpty) {
          final distanceM = (routes[0]['distance'] as num?)?.toDouble() ?? 0;
          final durationS = (routes[0]['duration'] as num?)?.toDouble() ?? 0;
          if (distanceM > 0 && durationS > 0) {
            return RoutePlan(
              origin: origin,
              destination: destination,
              distanceKm: double.parse((distanceM / 1000).toStringAsFixed(1)),
              durationMinutes: math.max(1, (durationS / 60).round()),
              travelMode: travelMode,
              isLive: true,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('[NavigationService] Route failed: $e');
    }

    // Straight-line estimate with a road factor. Marked as an estimate.
    final straight = haversineKm(start.lat, start.lon, end.lat, end.lon);
    final roadKm = straight * 1.3;
    final speed = switch (travelMode) {
      'walking' => 4.5,
      'cycling' => 15.0,
      _ => 45.0,
    };
    return RoutePlan(
      origin: origin,
      destination: destination,
      distanceKm: double.parse(roadKm.toStringAsFixed(1)),
      durationMinutes: math.max(1, ((roadKm / speed) * 60).round()),
      travelMode: travelMode,
      isEstimate: true,
      warning: 'The route service did not answer.',
    );
  }

  /// Plans the route from a spoken sentence and returns the spoken brief.
  Future<NavigationOutcome> handleVoiceCommand(String text) async {
    final pair = parseRoute(text);
    if (pair == null) {
      return const NavigationOutcome(
        'Tell me two places, sir. For example: set location from Delhi to Jaipur.',
      );
    }
    final mode = detectTravelMode(text);
    try {
      final plan = await planRoute(
        origin: pair.origin,
        destination: pair.destination,
        travelMode: mode,
      );
      return NavigationOutcome(plan.spokenBrief, plan: plan);
    } on NavigationException catch (e) {
      return NavigationOutcome(e.message);
    } catch (e) {
      return NavigationOutcome(
        'I could not plan that route, sir. Check the internet and try again.',
      );
    }
  }

  Future<bool> openInGoogleMaps(RoutePlan plan) async {
    try {
      final ok = await launchUrl(
        plan.mapsUri,
        mode: LaunchMode.externalApplication,
      );
      if (ok) return true;
    } catch (e) {
      debugPrint('[NavigationService] Maps launch failed: $e');
    }
    try {
      return await launchUrl(plan.mapsUri);
    } catch (_) {
      return false;
    }
  }
}

class NavigationException implements Exception {
  final String message;
  const NavigationException(this.message);
  @override
  String toString() => message;
}
