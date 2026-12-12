import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ride_booking_service.dart';

void main() {
  group('Ride request detection', () {
    test('reads a cab booking with a place', () {
      const text = 'book a cab to Phoenix Mall';
      expect(RideBookingService.looksLikeRideRequest(text), isTrue);
      expect(RideBookingService.extractDestination(text), 'Phoenix Mall');
    });

    test('reads the app and the place', () {
      const text = 'order a rapido to office';
      expect(RideBookingService.looksLikeRideRequest(text), isTrue);
      expect(RideBookingService.extractApp(text), 'Rapido');
      expect(RideBookingService.extractDestination(text), 'office');
    });

    test('drops polite words from the place', () {
      const text = 'call me an uber to the airport please';
      expect(RideBookingService.extractDestination(text), 'the airport');
    });

    test('a booking with no place has no destination', () {
      expect(RideBookingService.looksLikeRideRequest('book a cab'), isTrue);
      expect(RideBookingService.extractDestination('book a cab'), isNull);
    });

    test('plain app opening is not a booking', () {
      expect(RideBookingService.looksLikeRideRequest('open uber'), isFalse);
      expect(RideBookingService.isAppOnlyRequest('open uber'), isTrue);
    });

    test('a question about cabs is not a booking', () {
      expect(RideBookingService.looksLikeRideRequest('what is a cab'), isFalse);
    });
  });
}
