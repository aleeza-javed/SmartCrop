import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/models/sensor_data.dart';

void main() {
  test('parses epoch-seconds LastUpdate as the published instant', () {
    final data = SensorData.fromJson({'LastUpdate': 1797080436});

    expect(data.lastUpdate, isNotNull);
    expect(data.lastUpdate!.toUtc().millisecondsSinceEpoch, 1797080436000);
  });

  test('parses epoch-millis LastUpdate', () {
    final data = SensorData.fromJson({'LastUpdate': 1797080436000});

    expect(data.lastUpdate!.toUtc().millisecondsSinceEpoch, 1797080436000);
  });

  test('parses ISO-8601 LastUpdate', () {
    final data = SensorData.fromJson({'LastUpdate': '2026-12-12T13:00:36Z'});

    expect(data.lastUpdate!.toUtc(), DateTime.utc(2026, 12, 12, 13, 0, 36));
  });

  test('leaves LastUpdate null when absent or malformed', () {
    expect(SensorData.fromJson(const {}).lastUpdate, isNull);
    expect(
      SensorData.fromJson(const {'LastUpdate': 'not-a-date'}).lastUpdate,
      isNull,
    );
  });

  test('round-trips LastUpdate through toJson', () {
    final source = SensorData.fromJson({'LastUpdate': 1797080436});

    final encoded = source.toJson();
    final decoded = SensorData.fromJson(encoded);

    expect(
      decoded.lastUpdate!.toUtc().millisecondsSinceEpoch,
      source.lastUpdate!.toUtc().millisecondsSinceEpoch,
    );
  });

  test('parses live LightPercent and round-trips it through toJson', () {
    final data = SensorData.fromJson(const {'LightPercent': 68.21});

    expect(data.lightPercent, 68.21);
    expect(SensorData.fromJson(data.toJson()).lightPercent, 68.21);
  });

  test('LightPercent defaults to 0 when the device has not published it', () {
    expect(SensorData.fromJson(const {}).lightPercent, 0);
  });

  test('zero NPK/pH is missing probe data, never High', () {
    expect(0.0.toNutrientStatus(), NutrientStatus.unknown);
    expect(29.5.toNutrientStatus(), NutrientStatus.adequate);
    expect(17.0.toNutrientStatus(), NutrientStatus.low);
  });
}
