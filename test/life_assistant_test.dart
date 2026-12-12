import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/life_assistant_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

ScreenNode field(String label, {bool editable = true}) => ScreenNode(
  index: 0,
  text: label,
  contentDescription: '',
  className: 'android.widget.EditText',
  viewId: '',
  isClickable: true,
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
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Everyday request reader', () {
    test('reads a food order with the items', () {
      final r = LifeRequest.parse('order two pizzas and one cold coffee');
      expect(r, isNotNull);
      expect(r!.domain, LifeDomain.food);
      expect(r.items, 'two pizzas and one cold coffee');
      expect(r.missing, isNull);
    });

    test('uses the saved usual food', () {
      final r = LifeRequest.parse('order my usual food', usualFood: 'dosa');
      expect(r!.domain, LifeDomain.food);
      expect(r.items, 'dosa');
    });

    test('a vague food order asks what to order', () {
      final r = LifeRequest.parse('order some food');
      expect(r!.domain, LifeDomain.food);
      expect(r.missing, 'items');
      expect(r.question, contains('order'));
    });

    test('reads a train search with the city', () {
      final r = LifeRequest.parse('find a train to Jaipur');
      expect(r!.domain, LifeDomain.travel);
      expect(r.mode, 'train');
      expect(r.place, 'Jaipur');
      expect(r.missing, isNull);
    });

    test('reads a hotel search with the city', () {
      final r = LifeRequest.parse('search hotels in Goa');
      expect(r!.domain, LifeDomain.travel);
      expect(r.mode, 'hotel');
      expect(r.place, 'Goa');
    });

    test('a movie with no city asks for the city', () {
      final r = LifeRequest.parse('book a movie ticket for tonight');
      expect(r!.domain, LifeDomain.travel);
      expect(r.mode, 'movie');
      expect(r.missing, 'place');
    });

    test('reads a shopping item and the app', () {
      final r = LifeRequest.parse('buy a phone case on Amazon');
      expect(r!.domain, LifeDomain.shopping);
      expect(r.items, 'phone case');
      expect(r.service, 'Amazon');
    });

    test('reads a recharge request', () {
      final r = LifeRequest.parse('recharge my phone');
      expect(r!.domain, LifeDomain.bills);
    });

    test('reads an email address', () {
      final r = LifeRequest.parse('send an email to boss@mail.com');
      expect(r!.domain, LifeDomain.email);
      expect(r.address, 'boss@mail.com');
    });

    test('an email with no address asks for it', () {
      final r = LifeRequest.parse('send an email to my teacher');
      expect(r!.domain, LifeDomain.email);
      expect(r.missing, 'address');
    });

    test('plain app opening and cab booking stay with other paths', () {
      expect(LifeRequest.parse('open Swiggy'), isNull);
      expect(LifeRequest.parse('book a cab to the airport'), isNull);
      expect(LifeRequest.parse('what is a hotel'), isNull);
      expect(LifeRequest.parse('how are you'), isNull);
    });
  });

  group('One question at a time', () {
    final service = LifeAssistantService.instance;

    test('an answer fills the missing place', () {
      final r = LifeRequest.parse('book a movie ticket');
      final next = service.applyAnswer(r!, 'PVR Phoenix Mall');
      expect(next!.place, 'PVR Phoenix Mall');
      expect(next.missing, isNull);
    });

    test('a new job sentence is not taken as an answer', () {
      final r = LifeRequest.parse('order some food');
      expect(service.applyAnswer(r!, 'open WhatsApp'), isNull);
      expect(service.applyAnswer(r, 'what is the weather'), isNull);
      expect(service.applyAnswer(r, 'two pizzas'), isNotNull);
    });

    test('no clears the open question', () async {
      service.setPending(LifeRequest.parse('order some food')!);
      final reply = await service.takeFollowUp('no');
      expect(reply, contains('Cancelled'));
      expect(service.hasPending, isFalse);
    });
  });

  group('Preferences', () {
    test('saves and reads the usual food and app choices', () async {
      SharedPreferences.setMockInitialValues({});
      final service = LifeAssistantService.instance;

      final reply = await service.handlePreference(
        'set my usual food to masala dosa',
      );
      expect(reply, contains('masala dosa'));
      expect(await service.preference('usual_food'), 'masala dosa');

      await service.handlePreference('set my food app to Zomato');
      expect(await service.preference('food_app'), 'Zomato');

      expect(await service.handlePreference('open Swiggy'), isNull);
    });
  });

  group('Search box choice', () {
    test('a labelled search box wins', () {
      final found = LifeAssistantService.findSearchField([
        field(''),
        field('Search for restaurants'),
      ]);
      expect(found?.label, 'Search for restaurants');
    });

    test('a blank box is used when it is the only one', () {
      final found = LifeAssistantService.findSearchField([field('')]);
      expect(found, isNotNull);
    });
  });
}
