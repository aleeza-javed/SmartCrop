
import 'dart:async';

import 'package:firebase_database/firebase_database.dart';

/// A scheduled pump operation stored in Firebase.
class IrrigationSchedule {
  final String id;
  final DateTime startAt;
  final DateTime endAt;
  final DateTime? createdAt;
  final String status;

  const IrrigationSchedule({
    required this.id,
    required this.startAt,
    required this.endAt,
    required this.status,
    this.createdAt,
  });

  factory IrrigationSchedule.fromMap(
    String id,
    Map<dynamic, dynamic> data,
  ) {
    DateTime readTimestamp(dynamic value) {
      if (value is num) {
        return DateTime.fromMillisecondsSinceEpoch(
          value.toInt() * 1000,
          isUtc: true,
        ).toLocal();
      }

      if (value is String) {
        return DateTime.tryParse(value)?.toLocal() ??
            DateTime.fromMillisecondsSinceEpoch(0);
      }

      return DateTime.fromMillisecondsSinceEpoch(0);
    }

    final created = data['createdAt'];

    return IrrigationSchedule(
      id: id,
      startAt: readTimestamp(data['startAt']),
      endAt: readTimestamp(data['endAt']),
      createdAt: created == null ? null : readTimestamp(created),
      status: (data['status'] ?? 'scheduled').toString(),
    );
  }
}

class IrrigationService {
  IrrigationService({FirebaseDatabase? database})
      : _database = database ?? FirebaseDatabase.instance;

  final FirebaseDatabase _database;

  DatabaseReference get _commandRef =>
      _database.ref('irrigation/command');

  DatabaseReference get _statusRef =>
      _database.ref('irrigation/status');

  DatabaseReference get _schedulesRef =>
      _database.ref('irrigation/schedules');

  // --------------------------------------------------
  // PUMP CONTROL
  // --------------------------------------------------

  /// Sends an immediate ON/OFF command to the ESP32.
  ///
  /// The ESP32 listens to:
  /// irrigation/command/id
  /// irrigation/command/pumpOn
  Future<void> setPump(bool turnOn) async {
    final commandId = _commandRef.child('id').push().key;

    if (commandId == null) {
      throw Exception('Could not create pump command ID.');
    }

    await _commandRef.update({
      'id': commandId,
      'pumpOn': turnOn,
    });
  }

  /// Current pump state reported by the ESP32.
  Stream<bool?> pumpStatusStream() {
    return _statusRef.child('pumpOn').onValue.map((event) {
      final value = event.snapshot.value;

      if (value is bool) return value;
      if (value is num) return value != 0;

      return null;
    });
  }

  Future<bool?> getPumpStatus() async {
    final snapshot = await _statusRef.child('pumpOn').get();
    final value = snapshot.value;

    if (value is bool) return value;
    if (value is num) return value != 0;

    return null;
  }

  // --------------------------------------------------
  // SCHEDULE STREAM
  // --------------------------------------------------

  Stream<List<IrrigationSchedule>> schedulesStream() {
    return _schedulesRef.onValue.map((event) {
      final value = event.snapshot.value;

      if (value is! Map) {
        return <IrrigationSchedule>[];
      }

      final schedules = <IrrigationSchedule>[];

      value.forEach((key, item) {
        if (item is Map) {
          try {
            schedules.add(
              IrrigationSchedule.fromMap(
                key.toString(),
                item,
              ),
            );
          } catch (_) {
            // Ignore malformed schedule records.
          }
        }
      });

      schedules.sort(
        (a, b) => a.startAt.compareTo(b.startAt),
      );

      return schedules;
    });
  }

  // --------------------------------------------------
  // CREATE SCHEDULE
  // --------------------------------------------------

  Future<String> createSchedule({
    required DateTime startAt,
    required DateTime endAt,
  }) async {
    _validateTimes(startAt, endAt);

    final scheduleRef = _schedulesRef.push();
    final scheduleId = scheduleRef.key;

    if (scheduleId == null) {
      throw Exception('Could not create schedule ID.');
    }

    await scheduleRef.set({
      'startAt': startAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      'endAt': endAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      'createdAt': DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
      'status': 'scheduled',
    });

    return scheduleId;
  }

  // --------------------------------------------------
  // EDIT SCHEDULE
  // --------------------------------------------------

  Future<void> updateSchedule({
    required String scheduleId,
    required DateTime startAt,
    required DateTime endAt,
  }) async {
    _validateTimes(startAt, endAt);

    await _schedulesRef.child(scheduleId).update({
      'startAt': startAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      'endAt': endAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      'status': 'scheduled',
    });
  }

  // --------------------------------------------------
  // CANCEL SCHEDULE
  // --------------------------------------------------

  Future<void> cancelSchedule(String scheduleId) async {
    await _schedulesRef.child(scheduleId).update({
      'status': 'cancelled',
    });
  }

  // --------------------------------------------------
  // DELETE SCHEDULE
  // --------------------------------------------------

  Future<void> deleteSchedule(String scheduleId) async {
    await _schedulesRef.child(scheduleId).remove();
  }

  // --------------------------------------------------
  // VALIDATION
  // --------------------------------------------------

  void _validateTimes(DateTime startAt, DateTime endAt) {
    if (!endAt.isAfter(startAt)) {
      throw ArgumentError(
        'The end time must be later than the start time.',
      );
    }
  }
}
