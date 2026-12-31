import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/services/crop_api_service.dart';

void main() {
  test('WaterReport parses a real JSON-decoded water report', () {
    final json =
        jsonDecode('''
        {
          "crop": "wheat",
          "parameter": "soil_moisture",
          "status": "WARNING",
          "current_value": 33.0,
          "recommended_range": [27, 46],
          "unit": "%",
          "statistics": {
            "average": 35.33, "minimum": 33.0, "maximum": 38.0,
            "total_readings": 3
          },
          "status_breakdown": {"normal": 0, "warning": 3, "critical": 0},
          "trend": "decreasing",
          "warnings": [],
          "note": "Soil moisture percentage only."
        }
        ''')
            as Map<String, dynamic>;

    final report = WaterReport.fromJson(json);

    expect(report.crop, 'wheat');
    expect(report.status, 'WARNING');
    expect(report.currentValue, 33.0);
    expect(report.recommendedRange, [27.0, 46.0]);
    expect(report.statusBreakdown['warning'], 3);
    expect(report.statistics['average'], 35.33);
  });
}
