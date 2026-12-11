import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

/// Aircraft telemetry blip detected in overhead airspace.
class OverheadAircraft {
  final String callsign;
  final String originCountry;
  final double altitudeFeet;
  final double velocityKnots;
  final double headingDegrees;
  final double distanceMiles;
  final bool isDescending;
  final bool isClimbing;

  OverheadAircraft({
    required this.callsign,
    required this.originCountry,
    required this.altitudeFeet,
    required this.velocityKnots,
    required this.headingDegrees,
    required this.distanceMiles,
    this.isDescending = false,
    this.isClimbing = false,
  });

  String get compassDirection {
    const directions = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    final idx = ((headingDegrees + 22.5) % 360 / 45).floor();
    return directions[idx];
  }
}

/// Satellite orbital pass telemetry.
class SatellitePass {
  final String name;
  final double latitude;
  final double longitude;
  final double altitudeKm;
  final double distanceFromUserKm;

  SatellitePass({
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.altitudeKm,
    required this.distanceFromUserKm,
  });
}

/// 📡 Overhead Airspace & Satellite Radar Service ("Jarvis, what's flying above me?")
///
/// Integrates live ADS-B flight feeds from OpenSky Network and ISS orbital vectors.
/// Resolves flights passing directly above the user's location with altitude, speed, and trajectory.
class AirspaceRadarService extends ChangeNotifier {
  AirspaceRadarService._();
  static final AirspaceRadarService instance = AirspaceRadarService._();

  static const MethodChannel _channel =
      MethodChannel('com.privateagent/accessibility');

  List<OverheadAircraft> _nearbyFlights = [];
  SatellitePass? _issPass;
  bool _isScanning = false;
  DateTime? _lastScanTime;
  String? _radarError;

  List<OverheadAircraft> get nearbyFlights => List.unmodifiable(_nearbyFlights);
  SatellitePass? get issPass => _issPass;
  bool get isScanning => _isScanning;
  DateTime? get lastScanTime => _lastScanTime;

  /// Why the last scan has no data. Null when the scan completed normally.
  String? get radarError => _radarError;

  /// Reads the phone's last known location. Returns null without permission.
  Future<({double lat, double lon})?> _deviceLocation() async {
    try {
      var status = await Permission.locationWhenInUse.status;
      if (!status.isGranted) {
        status = await Permission.locationWhenInUse.request();
      }
      if (!status.isGranted) return null;
      final map =
          await _channel.invokeMapMethod<String, dynamic>('getLastKnownLocation');
      final lat = (map?['lat'] as num?)?.toDouble();
      final lon = (map?['lon'] as num?)?.toDouble();
      if (lat == null || lon == null) return null;
      return (lat: lat, lon: lon);
    } catch (_) {
      return null;
    }
  }

  /// Scans overhead airspace around device coordinates.
  ///
  /// Never invents aircraft. When the feed or location is unavailable, the
  /// list is empty and [radarError] explains why.
  Future<List<OverheadAircraft>> scanAirspace({
    double? lat,
    double? lon,
  }) async {
    _isScanning = true;
    _radarError = null;
    notifyListeners();

    var scanLat = lat;
    var scanLon = lon;
    if (scanLat == null || scanLon == null) {
      final fix = await _deviceLocation();
      scanLat = fix?.lat;
      scanLon = fix?.lon;
    }
    if (scanLat == null || scanLon == null) {
      _nearbyFlights = const [];
      _issPass = null;
      _radarError =
          'I need your location to scan the sky above you, sir. Grant location access and try again.';
      _isScanning = false;
      _lastScanTime = DateTime.now();
      notifyListeners();
      return const [];
    }

    _nearbyFlights = const [];
    _issPass = null;

    try {
      // 1. Fetch live flights from OpenSky Network in +/- 0.6 degree bounding box (~40 miles)
      final lamin = scanLat - 0.6;
      final lamax = scanLat + 0.6;
      final lomin = scanLon - 0.6;
      final lomax = scanLon + 0.6;

      final url = Uri.parse(
        'https://opensky-network.org/api/states/all?lamin=$lamin&lamax=$lamax&lomin=$lomin&lomax=$lomax',
      );

      final response = await http.get(url).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final states = data['states'] as List?;
        if (states != null && states.isNotEmpty) {
          _nearbyFlights = states.take(8).map((st) {
            final callsign = (st[1] ?? 'UNKNOWN').toString().trim();
            final origin = (st[2] ?? 'International').toString();
            final altMeters = (st[7] as num?)?.toDouble() ?? 10000.0;
            final velMps = (st[9] as num?)?.toDouble() ?? 220.0;
            final heading = (st[10] as num?)?.toDouble() ?? 90.0;
            final vertRate = (st[11] as num?)?.toDouble() ?? 0.0;

            final altFt = altMeters * 3.28084;
            final velKnots = velMps * 1.94384;
            final fLat = (st[6] as num?)?.toDouble() ?? scanLat!;
            final fLon = (st[5] as num?)?.toDouble() ?? scanLon!;
            final dist = _approxDistanceMiles(scanLat!, scanLon!, fLat, fLon);

            return OverheadAircraft(
              callsign: callsign.isEmpty ? 'CIVILIAN-AIR' : callsign,
              originCountry: origin,
              altitudeFeet: altFt,
              velocityKnots: velKnots,
              headingDegrees: heading,
              distanceMiles: dist,
              isDescending: vertRate < -1.0,
              isClimbing: vertRate > 1.0,
            );
          }).toList();
        }
      } else {
        _nearbyFlights = const [];
        _radarError =
            'The live flight feed returned an error (HTTP ${response.statusCode}). No aircraft data to show.';
      }
    } catch (_) {
      _nearbyFlights = const [];
      _radarError =
          'The live flight feed is unreachable right now. No aircraft data to show.';
    }

    // 2. Query ISS Satellite location
    await _queryIssPosition(scanLat, scanLon);

    _isScanning = false;
    _lastScanTime = DateTime.now();
    notifyListeners();
    return _nearbyFlights;
  }

  Future<void> _queryIssPosition(double userLat, double userLon) async {
    try {
      final res = await http
          .get(Uri.parse('http://api.open-notify.org/iss-now.json'))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        final pos = d['iss_position'];
        final issLat = double.parse(pos['latitude'].toString());
        final issLon = double.parse(pos['longitude'].toString());
        final dist = _approxDistanceMiles(userLat, userLon, issLat, issLon) * 1.60934;

        _issPass = SatellitePass(
          name: 'International Space Station (ISS)',
          latitude: issLat,
          longitude: issLon,
          altitudeKm: 420.0,
          distanceFromUserKm: dist,
        );
      }
    } catch (_) {
      _issPass = null;
    }
  }

  double _approxDistanceMiles(double lat1, double lon1, double lat2, double lon2) {
    final dLat = (lat2 - lat1) * 69.0;
    final dLon = (lon2 - lon1) * 54.6;
    return sqrt(dLat * dLat + dLon * dLon);
  }

  /// Spoken natural telemetry summary for J.A.R.V.I.S.
  Future<String> getSpokenAirspaceReport() async {
    await scanAirspace();
    if (_radarError != null && _nearbyFlights.isEmpty) {
      return _radarError!;
    }
    final count = _nearbyFlights.length;
    if (count == 0) {
      return 'Airspace radar sweep complete, sir. The live feed shows no civilian traffic within 40 miles.';
    }

    final closest = _nearbyFlights.reduce((a, b) => a.distanceMiles < b.distanceMiles ? a : b);
    final altStr = (closest.altitudeFeet.toInt()).toString();
    final speedStr = (closest.velocityKnots.toInt()).toString();
    final distStr = closest.distanceMiles.toStringAsFixed(1);

    final sb = StringBuffer();
    sb.write('Airspace radar sweep complete, sir. $count aircraft identified within our regional sector. ');
    sb.write('Closest traffic is Flight ${closest.callsign} from ${closest.originCountry}, ');
    sb.write('$distStr miles away at $altStr feet, heading ${closest.compassDirection} at $speedStr knots. ');

    if (_issPass != null) {
      final issDist = _issPass!.distanceFromUserKm.toInt();
      sb.write('The International Space Station is currently $issDist kilometers away at 420 kilometers altitude.');
    } else {
      sb.write('Satellite position data is unavailable right now.');
    }

    return sb.toString();
  }
}

