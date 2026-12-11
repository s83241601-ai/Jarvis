import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/navigation_service.dart';

void main() {
  group('Navigation route parsing', () {
    test('reads "set location from Delhi to Jaipur"', () {
      final pair = NavigationService.parseRoute(
        'Jarvis set location from Delhi to Jaipur',
      );
      expect(pair, isNotNull);
      expect(pair!.origin, 'Delhi');
      expect(pair.destination, 'Jaipur');
    });

    test('reads directions and trims trailing words', () {
      final pair = NavigationService.parseRoute(
        'directions from Mumbai to Pune on google maps please',
      );
      expect(pair!.origin, 'Mumbai');
      expect(pair.destination, 'Pune');
    });

    test('reads "how far is A from B" in the right order', () {
      final pair = NavigationService.parseRoute('how far is Delhi from Jaipur');
      expect(pair!.origin, 'Jaipur');
      expect(pair.destination, 'Delhi');
    });

    test('reads "distance between A and B"', () {
      final pair = NavigationService.parseRoute(
        'what is the distance between Paris and Berlin',
      );
      expect(pair!.origin, 'Paris');
      expect(pair.destination, 'Berlin');
    });

    test('drops travel mode words from place names', () {
      final pair = NavigationService.parseRoute(
        'route from Delhi to Agra by car',
      );
      expect(pair!.origin, 'Delhi');
      expect(pair.destination, 'Agra');
    });

    test('keeps "My location" as a start point', () {
      final pair = NavigationService.parseRoute(
        'navigate from my location to India Gate',
      );
      expect(pair!.origin, 'My location');
      expect(pair.destination, 'India Gate');
    });

    test('rejects sentences without two places', () {
      expect(NavigationService.parseRoute('set an alarm for 5'), isNull);
      expect(NavigationService.parseRoute('what is a map'), isNull);
      expect(NavigationService.parseRoute('build a maps website'), isNull);
      expect(NavigationService.parseRoute('from Delhi to Delhi'), isNull);
    });
  });

  group('Navigation request detection', () {
    test('accepts map requests', () {
      expect(
        NavigationService.isNavigationRequest(
          'jarvis set location from Delhi to Jaipur',
        ),
        isTrue,
      );
      expect(
        NavigationService.isNavigationRequest('how far is Delhi from Jaipur'),
        isTrue,
      );
    });

    test('leaves traffic and building alone', () {
      expect(
        NavigationService.isNavigationRequest('how is traffic to work today'),
        isFalse,
      );
      expect(
        NavigationService.isNavigationRequest('build a maps website'),
        isFalse,
      );
      expect(NavigationService.isNavigationRequest('play some music'), isFalse);
    });

    test('detects the travel mode', () {
      expect(
        NavigationService.detectTravelMode('walk from Delhi to Agra'),
        'walking',
      );
      expect(
        NavigationService.detectTravelMode('cycle from Delhi to Agra'),
        'cycling',
      );
      expect(
        NavigationService.detectTravelMode('drive from Delhi to Agra'),
        'driving',
      );
    });
  });

  group('Navigation brief and link', () {
    test('formats distance and time for speech', () {
      expect(NavigationService.formatDistance(281.4), '281 kilometres');
      expect(NavigationService.formatDistance(8.25), '8.3 kilometres');
      expect(NavigationService.formatDistance(0.4), '400 metres');
      expect(NavigationService.formatDuration(45), '45 minutes');
      expect(NavigationService.formatDuration(60), '1 hour');
      expect(NavigationService.formatDuration(290), '4 hours 50 minutes');
    });

    test('spoken brief names both places and the drive time', () {
      const plan = RoutePlan(
        origin: 'Delhi',
        destination: 'Jaipur',
        distanceKm: 281,
        durationMinutes: 290,
        isLive: true,
      );
      final brief = plan.spokenBrief;
      expect(brief, contains('Delhi to Jaipur'));
      expect(brief, contains('281 kilometres'));
      expect(brief, contains('4 hours 50 minutes'));
      expect(brief, contains('normal traffic'));
      expect(brief, contains('Google Maps'));
    });

    test('estimate brief says it is an estimate', () {
      const plan = RoutePlan(
        origin: 'Delhi',
        destination: 'Jaipur',
        distanceKm: 300,
        durationMinutes: 400,
        isEstimate: true,
      );
      expect(plan.spokenBrief, contains('estimate'));
    });

    test('Google Maps link encodes both places', () {
      final uri = NavigationService.googleMapsUri(
        origin: 'New Delhi',
        destination: 'Jaipur, Rajasthan',
        travelMode: 'walking',
      );
      expect(uri.host, 'www.google.com');
      expect(uri.path, '/maps/dir/');
      expect(uri.queryParameters['origin'], 'New Delhi');
      expect(uri.queryParameters['destination'], 'Jaipur, Rajasthan');
      expect(uri.queryParameters['travelmode'], 'walking');
      expect(uri.toString(), isNot(contains(' ')));
    });

    test('haversine distance is realistic', () {
      // Delhi 28.6139, 77.2090 - Jaipur 26.9124, 75.7873
      final km = NavigationService.haversineKm(
        28.6139,
        77.2090,
        26.9124,
        75.7873,
      );
      expect(km, greaterThan(200));
      expect(km, lessThan(260));
    });
  });

  group('Navigation intent routing', () {
    test('route requests use the navigation intent', () {
      expect(
        JarvisIntent.fallback('set location from Delhi to Jaipur').type,
        JarvisIntentType.navigation,
      );
      expect(
        JarvisIntent.fallback('how far is Delhi from Jaipur').type,
        JarvisIntentType.navigation,
      );
    });

    test('commute and chat do not become navigation', () {
      expect(
        JarvisIntent.fallback('how is traffic to work today').type,
        isNot(JarvisIntentType.navigation),
      );
      expect(
        JarvisIntent.fallback('set an alarm for 5').type,
        isNot(JarvisIntentType.navigation),
      );
    });
  });
}
