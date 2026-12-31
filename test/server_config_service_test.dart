import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/services/crop_api_service.dart';
import 'package:smart_crop/services/server_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ServerConfigService.instance.reset();
  });

  tearDown(() async {
    await ServerConfigService.instance.reset();
  });

  group('normalize', () {
    test('adds http when the scheme is omitted', () {
      expect(
        ServerConfigService.normalize('192.168.18.84:5000'),
        'http://192.168.18.84:5000',
      );
    });

    test('trims whitespace and trailing slashes', () {
      expect(
        ServerConfigService.normalize('  http://192.168.18.84:5000/  '),
        'http://192.168.18.84:5000',
      );
    });

    test('keeps https and hostnames', () {
      expect(
        ServerConfigService.normalize('https://smartcrop.example.com'),
        'https://smartcrop.example.com',
      );
    });

    test('rejects empty, spaced and non-http values', () {
      expect(ServerConfigService.normalize(''), isNull);
      expect(ServerConfigService.normalize('not a url'), isNull);
      expect(ServerConfigService.normalize('ftp://192.168.18.84'), isNull);
    });
  });

  group('runtime base URL', () {
    test('set updates the API service immediately', () async {
      final ok = await ServerConfigService.instance.set('192.168.2.1:5000');

      expect(ok, isTrue);
      expect(
        ServerConfigService.instance.baseUrl.value,
        'http://192.168.2.1:5000',
      );
      expect(CropApiService.baseUrl, 'http://192.168.2.1:5000');
    });

    test('invalid set is rejected without changing the current URL', () async {
      await ServerConfigService.instance.set('https://smartcrop.example.com');

      final ok = await ServerConfigService.instance.set('not a url');

      expect(ok, isFalse);
      expect(
        ServerConfigService.instance.baseUrl.value,
        'https://smartcrop.example.com',
      );
    });

    test('load restores the persisted URL', () async {
      await ServerConfigService.instance.set('https://smartcrop.example.com');
      ServerConfigService.instance.baseUrl.value =
          ServerConfigService.defaultBaseUrl;

      await ServerConfigService.instance.load();

      expect(
        ServerConfigService.instance.baseUrl.value,
        'https://smartcrop.example.com',
      );
    });

    test('reset returns to the LAN default', () async {
      await ServerConfigService.instance.set('http://10.0.0.5:5000');

      await ServerConfigService.instance.reset();

      expect(
        ServerConfigService.instance.baseUrl.value,
        ServerConfigService.defaultBaseUrl,
      );
      expect(CropApiService.baseUrl, ServerConfigService.defaultBaseUrl);
    });
  });
}
