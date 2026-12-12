import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/ride_booking_service.dart';

ScreenNode node(
  String label, {
  bool editable = false,
  bool clickable = false,
}) => ScreenNode(
  index: 0,
  text: label,
  contentDescription: '',
  className: 'android.widget.EditText',
  viewId: '',
  isClickable: clickable,
  isEditable: editable,
  isScrollable: false,
  isCheckable: false,
  isEnabled: true,
  left: 0,
  top: 0,
  right: 10,
  bottom: 10,
  centerX: 5,
  centerY: 5,
);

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

  group('Drop location box', () {
    test('a labelled drop box beats an unlabelled one', () {
      final field = RideBookingService.findDropField([
        node('', editable: true),
        node('Where to?', editable: true),
      ]);
      expect(field?.label, 'Where to?');
    });

    test('the pick-up box never gets the drop place', () {
      final field = RideBookingService.findDropField([
        node('Pickup location', editable: true),
        node('Where to?', editable: true),
      ]);
      expect(field?.label, 'Where to?');
    });

    test('a search button is used when it is the only box', () {
      final field = RideBookingService.findDropField([
        node('Search for a destination', clickable: true),
      ]);
      expect(field?.label, 'Search for a destination');
    });

    test('a pick-up box alone is not a drop box', () {
      expect(
        RideBookingService.findDropField([
          node('Current location', editable: true),
        ]),
        isNull,
      );
    });
  });
}
