import 'package:firebase_database/firebase_database.dart';
import '../models/sensor_data.dart';
import '../models/sensor_reading.dart';

class SensorService {
  /// Root of the historical reading archive.
  static const String historyRoot = 'sensor_history';

  /// Optional root key the firmware currently does NOT write. When it
  /// exists (epoch millis, or an ISO-8601 string), it says when the
  /// device last published; without it the root values cannot be dated
  /// and are never treated as fresh.
  static const String lastUpdateKey = 'LastUpdate';

  final DatabaseReference _ref;
  final DatabaseReference _historyRef;
  String? _lastRecordedSignature;

  SensorService({String? path})
      : _ref = FirebaseDatabase.instance.ref(path ?? '/'),
        _historyRef = FirebaseDatabase.instance.ref(historyRoot);

  Stream<SensorData> sensorDataStream() {
    return _ref.onValue.map((event) {
      final data = event.snapshot.value as Map<dynamic, dynamic>?;
      if (data == null) {
        return _empty();
      }
      return SensorData.fromJson(data);
    });
  }

  /// Age of the reading the device last published, from the optional
  /// root [lastUpdateKey]. Returns null when the key is absent or
  /// unparseable - the caller must treat that as "no timestamp", not as
  /// "fresh" or "stale".
  Future<Duration?> lastUpdateAge({DateTime? now}) async {
    final snapshot = await _ref.child(lastUpdateKey).get();
    return lastUpdateAgeFrom(snapshot.value,
        now: now ?? DateTime.now());
  }

  /// Pure parse step of [lastUpdateAge]: accepts epoch-millis / epoch-seconds
  /// numbers, or an ISO-8601 string. A future timestamp is clamped to age
  /// zero (clock skew, not time travel).
  static Duration? lastUpdateAgeFrom(
    Object? value, {
    required DateTime now,
  }) {
    DateTime? stamped;
    if (value is num) {
      stamped = value >= 10000000000
          ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
          : DateTime.fromMillisecondsSinceEpoch(
              (value * 1000).round(),
            );
    } else if (value is String) {
      stamped = DateTime.tryParse(value.trim());
    }
    if (stamped == null) return null;

    final age = now.difference(stamped);
    return age.isNegative ? Duration.zero : age;
  }

  Future<SensorData> getLatestData() async {
    final snapshot = await _ref.get();
    final data = snapshot.value as Map<dynamic, dynamic>?;
    if (data == null) {
      return _empty();
    }
    return SensorData.fromJson(data);
  }

  /// Archives [data] under `sensor_history/{crop}/{date}/{readingId}`.
  ///
  /// The app never re-publishes readings to the live latest path: the ESP32
  /// already writes those root fields every 5s, so a write-back here would
  /// only echo the device. `AlertMonitorService.evaluatePending` is the sole
  /// caller, and repeated identical readings are ignored.
  ///
  /// Returns the new reading id, or null when the reading was a duplicate of
  /// the one just archived.
  Future<String?> recordReading(
    SensorData data, {
    required String crop,
    DateTime? recordedAt,
  }) async {
    final signature = signatureOf(data);
    if (signature == _lastRecordedSignature) return null;
    _lastRecordedSignature = signature;

    final when = (recordedAt ?? DateTime.now()).toLocal();

    final dayRef = _historyRef
        .child(_normalizeCrop(crop))
        .child(_dateKey(when));
    final id = dayRef.push().key;
    if (id == null) return null;

    await dayRef.child(id).set({
      ...data.toJson(),
      'crop': _normalizeCrop(crop),
      'timestamp': when.toUtc().toIso8601String(),
    });
    return id;
  }

  /// All archived readings for [crop], oldest first. Returns an empty list when
  /// the crop has no history yet.
  Future<List<SensorReading>> fetchHistory(String crop) async {
    final snapshot = await _historyRef.child(_normalizeCrop(crop)).get();
    final value = snapshot.value;
    if (value is! Map) return const [];

    final readings = <SensorReading>[];
    value.forEach((dateKey, dateValue) {
      if (dateValue is! Map) return;
      final fallback = DateTime.tryParse('$dateKey');
      dateValue.forEach((readingId, readingValue) {
        if (readingValue is! Map) return;
        readings.add(
          SensorReading.fromSnapshot(
            '$readingId',
            readingValue,
            fallbackTime: fallback,
          ),
        );
      });
    });

    readings.sort((a, b) => a.recordedAt.compareTo(b.recordedAt));
    return readings;
  }

  static SensorData _empty() => const SensorData(
        airHumidity: 0,
        airTemp: 0,
        ec: 0,
        k: 0,
        n: 0,
        p: 0,
        rainPercent: 0,
        soilHumidity: 0,
        soilMoisturePercent: 0,
        soilTemp: 0,
        pH: 0,
      );

  /// Canonical snapshot of a reading: two samples that name the same values
  /// in every watched field are considered identical.
  static String signatureOf(SensorData data) => [
        data.n,
        data.p,
        data.k,
        data.airTemp,
        data.airHumidity,
        data.pH,
        data.soilMoisturePercent,
        data.soilTemp,
        data.soilHumidity,
        data.rainPercent,
        data.ec,
        data.lightPercent,
      ].join('|');

  static String _normalizeCrop(String crop) {
    final cleaned = crop.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
    return cleaned.isEmpty ? 'unknown' : cleaned;
  }

  static String _dateKey(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }
}
