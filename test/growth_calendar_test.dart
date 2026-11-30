import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/models/crop_stage.dart';

/// The 30 label classes the Random Forest can predict. Kept here so the growth
/// calendar's own invariants do not depend on another test file.
const modelClasses = [
  'apple', 'banana', 'blackgram', 'chickpea', 'coconut', 'coffee', 'cotton',
  'grapes', 'jute', 'kidneybeans', 'lentil', 'maize', 'mango', 'mothbeans',
  'mungbean', 'muskmelon', 'mustard', 'onion', 'orange', 'papaya',
  'pigeonpeas', 'pomegranate', 'rice', 'sorghum', 'sugarcane', 'sunflower',
  'tobacco', 'tomato', 'watermelon', 'wheat',
];

void main() {
  group('crop coverage', () {
    test('the profile table is exactly the 30 model crops', () {
      expect(modelClasses.length, 30);
      expect(cropProfiles.length, 30);
      expect(cropProfiles.keys.toSet(), modelClasses.toSet());
    });

    test('every model crop resolves through profileFor', () {
      for (final c in modelClasses) {
        final profile = profileFor(c);
        expect(profile, isNotNull, reason: c);
        expect(profile!.name, c, reason: c);
      }
    });

    test('display and spelling variants resolve to a model crop', () {
      const cases = {
        'Wheat (Gehun)': 'wheat',
        'Rice (Chawal)': 'rice',
        'Rice (Basmati)': 'rice',
        'Corn (Maize)': 'maize',
        'Cotton (Kapas)': 'cotton',
        'Sugarcane (Ganna)': 'sugarcane',
        'Chickpea (Chana)': 'chickpea',
        'Lentils (Masoor)': 'lentil',
        'Mung Bean (Moong)': 'mungbean',
        'Citrus (Orange / Kinnow)': 'orange',
        'Wine Grapes': 'grapes',
        'Kidney Beans': 'kidneybeans',
        'Pigeon Peas': 'pigeonpeas',
        'Black Gram': 'blackgram',
        'Jowar': 'sorghum',
        'Paddy': 'rice',
        '  MAIZE  ': 'maize',
      };
      for (final e in cases.entries) {
        expect(profileFor(e.key)?.name, e.value, reason: e.key);
      }
    });

    test('crops outside the model stay null', () {
      for (final v in ['', 'millet', 'barley', 'soybean', 'peanut', 'potato']) {
        expect(profileFor(v), isNull, reason: v);
      }
    });
  });

  group('stage data is valid for every crop', () {
    test('every crop has monitoring, fertilizer and irrigation for every band',
        () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        for (final band in StageBand.values) {
          final target = p.monitoring[band];
          expect(target, isNotNull, reason: '$c $band monitoring');
          expect(target!.soilMoistureMin <= target.soilMoistureMax, isTrue,
              reason: '$c $band soil moisture');
          expect(target.tempMin <= target.tempMax, isTrue,
              reason: '$c $band temperature');
          expect(target.humidityMin <= target.humidityMax, isTrue,
              reason: '$c $band humidity');
          expect(p.fertilizer[band]?.trim(), isNotEmpty,
              reason: '$c $band fertilizer');
          expect(p.irrigation[band]?.trim(), isNotEmpty,
              reason: '$c $band irrigation');
        }
      }
    });

    test('month-based crops cover all twelve months exactly once', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        if (!p.isMonthBased) continue;
        expect(p.monthStages, isNotEmpty, reason: c);
        final owner = <int, int>{};
        for (final stage in p.monthStages) {
          expect(stage.focus.trim(), isNotEmpty, reason: '$c ${stage.name}');
          for (final m in stage.months) {
            owner[m] = (owner[m] ?? 0) + 1;
          }
        }
        for (var m = 1; m <= 12; m++) {
          expect(owner[m], 1, reason: '$c month $m is not covered exactly once');
        }
      }
    });

    test('days-after-anchor tables are contiguous and complete', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        if (p.isMonthBased) continue;

        void checkTable(List<CropStage> stages, int duration, String label) {
          expect(stages, isNotEmpty, reason: '$c $label');
          expect(stages.first.startDay, 1, reason: '$c $label starts at day 1');
          for (var i = 1; i < stages.length; i++) {
            expect(stages[i].startDay, stages[i - 1].endDay + 1,
                reason: '$c $label: ${stages[i].name} follows '
                    '${stages[i - 1].name}');
          }
          expect(stages.last.endDay, duration,
              reason: '$c $label ends at the cycle length');
          expect(stages.map((s) => s.name).toSet().length, stages.length,
              reason: '$c $label stage names are unique');
          for (final s in stages) {
            expect(s.focus.trim(), isNotEmpty, reason: '$c ${s.name}');
            expect(s.lengthDays, greaterThan(0), reason: '$c ${s.name}');
          }
          for (var d = 1; d <= duration; d++) {
            final matches = stages.where((s) => s.contains(d)).length;
            expect(matches, 1, reason: '$c $label day $d maps to $matches stages');
          }
        }

        // A season-only crop may leave the default table empty; at least one
        // table must still be valid.
        if (p.stages.isNotEmpty) {
          checkTable(p.stages, p.typicalDuration, 'default');
        }
        for (final v in p.variants) {
          checkTable(v.stages, v.typicalDuration, v.name);
        }
        if (p.stages.isEmpty) {
          expect(p.variants, isNotEmpty,
              reason: '$c has neither default stages nor variants');
        }
      }
    });

    test('season variants have unique names and at least one valid window', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        final names = p.variants.map((v) => v.name).toList();
        expect(names.toSet().length, names.length, reason: c);
        for (final v in p.variants) {
          expect(v.typicalDuration, greaterThan(0), reason: '$c ${v.name}');
          expect(v.windows, isNotEmpty, reason: '$c ${v.name} has no window');
          for (final w in v.windows) {
            _checkWindow(c, w, v.name);
          }
        }
      }
    });

    test('every declared sowing window is well formed', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        for (final w in p.sowingWindows) {
          _checkWindow(c, w, 'crop');
        }
      }
    });

    test('a province list only contains the four known provinces', () {
      for (final c in modelClasses) {
        for (final province in profileFor(c)!.provinces) {
          expect(Province.values, contains(province), reason: c);
        }
      }
    });
  });

  group('season resolution before the farmer picks one', () {
    test('season-only crops fall back to their first season', () {
      for (final c in ['sorghum', 'sunflower', 'tomato']) {
        final p = profileFor(c)!;
        expect(p.stages, isEmpty, reason: '$c keeps stages on its variants');
        expect(p.variants, isNotEmpty, reason: c);
        expect(p.stagesForVariant(null), isNotEmpty, reason: c);
        expect(p.durationForVariant(null), greaterThan(0), reason: c);
        expect(p.stageForDay(1, variantName: null), isNotNull, reason: c);
        expect(p.windowsForVariant(null), isNotEmpty, reason: c);
        expect(p.cycleStatus(1, variantName: null), CycleStatus.active,
            reason: c);
      }
    });

    test('every days-after-anchor crop has an active day 1', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        if (p.isMonthBased) continue;
        expect(p.cycleStatus(1), CycleStatus.active, reason: c);
        expect(p.stageForDay(1), isNotNull, reason: c);
      }
    });

    test('the cycle status transitions match the stage table', () {
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        if (p.isMonthBased) {
          expect(p.cycleStatus(-5), CycleStatus.active, reason: c);
          continue;
        }
        final duration = p.durationForVariant(null);
        expect(p.cycleStatus(-5), CycleStatus.upcoming, reason: c);
        expect(p.cycleStatus(duration), CycleStatus.active, reason: c);
        expect(p.cycleStatus(duration + 1), CycleStatus.complete, reason: c);
        expect(p.isPastLastStage(duration + 1), isTrue, reason: c);
      }
    });
  });

  group('date picker range', () {
    test('clamp always lands inside the range for every crop', () {
      final today = DateTime(2026, 12, 1);
      final probes = [
        DateTime(1990, 1, 1),
        DateTime(2024, 2, 29),
        today,
        DateTime(2035, 12, 31),
      ];
      for (final c in modelClasses) {
        final p = profileFor(c)!;
        final range = sowingPickerRange(
          today: today,
          cycleDays: p.maxDurationAcrossVariants,
        );
        expect(range.first.isAfter(range.last), isFalse, reason: c);
        for (final probe in probes) {
          final clamped = range.clamp(probe);
          expect(range.contains(clamped), isTrue,
              reason: '$c clamped $probe -> $clamped');
        }
      }
    });
  });
}

void _checkWindow(String crop, SowingWindow w, String label) {
  expect(Province.values, contains(w.province), reason: '$crop $label');
  expect(w.startMonth, inInclusiveRange(1, 12), reason: '$crop $label');
  expect(w.endMonth, inInclusiveRange(1, 12), reason: '$crop $label');
  expect(w.startDay, inInclusiveRange(1, 31), reason: '$crop $label');
  expect(w.endDay, inInclusiveRange(1, 31), reason: '$crop $label');
  expect(w.startLabel.trim(), isNotEmpty, reason: '$crop $label');
  expect(w.endLabel.trim(), isNotEmpty, reason: '$crop $label');
}
