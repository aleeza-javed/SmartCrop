
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/sensor_data.dart';
import '../services/alert_monitor_service.dart';
import '../services/irrigation_service.dart';
import '../theme/app_colors.dart';
import 'irrigation_schedule_screen.dart';

const _logoAsset = 'assets/smartcrop_new.png';

class IrrigationScreen extends StatefulWidget {
  const IrrigationScreen({super.key});

  @override
  State<IrrigationScreen> createState() => _IrrigationScreenState();
}

class _IrrigationScreenState extends State<IrrigationScreen> {
  final IrrigationService _irrigationService = IrrigationService();

  bool _sendingCommand = false;

  Future<void> _sendPumpCommand(bool turnOn) async {
    if (_sendingCommand) return;

    setState(() => _sendingCommand = true);

    try {
      await _irrigationService.setPump(turnOn);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            turnOn
                ? 'Pump command sent. Waiting for ESP32 confirmation.'
                : 'Pump OFF command sent. Waiting for ESP32 confirmation.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not send pump command: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _sendingCommand = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final monitor = AlertMonitorService.instance;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          _Header(topPad: MediaQuery.of(context).padding.top),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  StreamBuilder<bool?>(
                    stream: _irrigationService.pumpStatusStream(),
                    builder: (context, snapshot) {
                      return _PumpStatusCard(
                        pumpOn: snapshot.data,
                        connected: snapshot.hasData,
                      );
                    },
                  ),
                  const SizedBox(height: 24),

                  _sectionTitle('Irrigation Recommendation'),
                  const SizedBox(height: 12),

                  ValueListenableBuilder(
                    valueListenable: monitor.liveness,
                    builder: (context, liveness, _) {
                      return ValueListenableBuilder<SensorData?>(
                        valueListenable: monitor.sensorData,
                        builder: (context, sensorData, _) {
                          return _RecommendationCard(
                            data: sensorData,
                            isLive: liveness.isLive,
                            rules: monitor.rules,
                          );
                        },
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  _sectionTitle('Live Soil Moisture'),
                  const SizedBox(height: 12),

                  ValueListenableBuilder(
                    valueListenable: monitor.liveness,
                    builder: (context, liveness, _) {
                      return ValueListenableBuilder<SensorData?>(
                        valueListenable: monitor.sensorData,
                        builder: (context, sensorData, _) {
                          return _LiveSoilMoistureCard(
                            data: sensorData,
                            isLive: liveness.isLive,
                            rules: monitor.rules,
                          );
                        },
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  _sectionTitle('Irrigation Schedule'),
                  const SizedBox(height: 12),

                  _ScheduleNavigationCard(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              const IrrigationScheduleScreen(),
                        ),
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  _sectionTitle('Manual Pump Control'),
                  const SizedBox(height: 12),

                  StreamBuilder<bool?>(
                    stream: _irrigationService.pumpStatusStream(),
                    builder: (context, snapshot) {
                      return _ManualPumpCard(
                        pumpOn: snapshot.data,
                        sending: _sendingCommand,
                        onPumpOn: () => _sendPumpCommand(true),
                        onPumpOff: () => _sendPumpCommand(false),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Text(
      title,
      style: GoogleFonts.plusJakartaSans(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: AppColors.onBackground,
      ),
    );
  }
}

// --------------------------------------------------
// HEADER
// --------------------------------------------------

class _Header extends StatelessWidget {
  final double topPad;

  const _Header({required this.topPad});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(8, topPad + 4, 16, 12),
      color: Colors.white,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded, size: 24),
            onPressed: () => Navigator.pop(context),
            color: AppColors.onBackground,
          ),
          Image.asset(
            _logoAsset,
            width: 28,
            height: 28,
            fit: BoxFit.contain,
            alignment: const Alignment(0.24, 0),
          ),
          const SizedBox(width: 10),
          Text(
            'SmartCrop',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: AppColors.onBackground,
            ),
          ),
          const Spacer(),
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.surfaceContainerLow,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.water_drop_outlined,
              color: AppColors.onBackground,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// PUMP STATUS
// --------------------------------------------------

class _PumpStatusCard extends StatelessWidget {
  final bool? pumpOn;
  final bool connected;

  const _PumpStatusCard({
    required this.pumpOn,
    required this.connected,
  });

  @override
  Widget build(BuildContext context) {
    final isOn = pumpOn == true;

    final title = !connected
        ? 'Pump status unavailable'
        : isOn
            ? 'Pump is ON'
            : 'Pump is OFF';

    final subtitle = !connected
        ? 'Waiting for ESP32 status'
        : isOn
            ? 'Water pump is currently running'
            : 'Water pump is currently stopped';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0D47A1), Color(0xFF1565C0)],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              Icons.water_drop_rounded,
              color: Colors.white,
              size: 28,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
          Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(
              color: !connected
                  ? Colors.orangeAccent
                  : isOn
                      ? Colors.greenAccent
                      : Colors.white70,
              shape: BoxShape.circle,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// IRRIGATION RECOMMENDATION
// --------------------------------------------------

class _RecommendationCard extends StatelessWidget {
  final SensorData? data;
  final bool isLive;
  final List<dynamic> rules;

  const _RecommendationCard({
    required this.data,
    required this.isLive,
    required this.rules,
  });

  @override
  Widget build(BuildContext context) {
    double? minimumMoisture;

    for (final rule in rules) {
      if (rule.key == 'soil_moisture') {
        minimumMoisture = (rule.min as num).toDouble();
        break;
      }
    }

    final moisture = data?.soilMoisturePercent;

    final validReading = isLive &&
        data != null &&
        !data!.isEmpty &&
        moisture != null &&
        moisture.isFinite &&
        moisture >= 0 &&
        moisture <= 100;

    String title;
    String message;
    IconData icon;
    Color accent;
    Color background;

    if (!validReading) {
      title = 'Live data unavailable';
      message =
          'A current sensor reading is required before making an irrigation recommendation.';
      icon = Icons.cloud_off_rounded;
      accent = Colors.orange.shade800;
      background = const Color(0xFFFFF3E0);
    } else if (minimumMoisture == null) {
      title = 'Recommendation unavailable';
      message =
          'The active crop soil-moisture threshold has not been loaded.';
      icon = Icons.info_outline_rounded;
      accent = Colors.orange.shade800;
      background = const Color(0xFFFFF3E0);
    } else if (moisture < minimumMoisture) {
      title = 'Irrigation recommended';
      message =
          'Soil moisture is ${moisture.toStringAsFixed(1)}%, below the active crop minimum of ${minimumMoisture.toStringAsFixed(1)}%.';
      icon = Icons.water_drop_rounded;
      accent = const Color(0xFFC62828);
      background = const Color(0xFFFFEBEE);
    } else {
      title = 'Irrigation not currently required';
      message =
          'Soil moisture is ${moisture.toStringAsFixed(1)}%, at or above the active crop minimum of ${minimumMoisture.toStringAsFixed(1)}%.';
      icon = Icons.check_circle_outline_rounded;
      accent = const Color(0xFF2E7D32);
      background = const Color(0xFFE8F5E9);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accent, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  message,
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    height: 1.5,
                    color: AppColors.onBackground,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// LIVE SOIL MOISTURE
// --------------------------------------------------

class _LiveSoilMoistureCard extends StatelessWidget {
  final SensorData? data;
  final bool isLive;
  final List<dynamic> rules;

  const _LiveSoilMoistureCard({
    required this.data,
    required this.isLive,
    required this.rules,
  });

  @override
  Widget build(BuildContext context) {
    double? minimum;
    double? maximum;

    for (final rule in rules) {
      if (rule.key == 'soil_moisture') {
        minimum = (rule.min as num).toDouble();
        maximum = (rule.max as num).toDouble();
        break;
      }
    }

    final moisture = data?.soilMoisturePercent;

    final valid = isLive &&
        data != null &&
        !data!.isEmpty &&
        moisture != null &&
        moisture.isFinite &&
        moisture >= 0 &&
        moisture <= 100;

    if (!valid) {
      return _unavailableMoistureCard();
    }

    final value = moisture.clamp(0.0, 100.0);
    final inRange = minimum != null &&
        maximum != null &&
        value >= minimum &&
        value <= maximum;

    final condition = minimum == null || maximum == null
        ? 'Crop threshold unavailable'
        : inRange
            ? 'Within crop range'
            : value < minimum
                ? 'Below crop range'
                : 'Above crop range';

    final conditionColor = minimum == null
        ? Colors.orange
        : inRange
            ? const Color(0xFF2E7D32)
            : const Color(0xFFC62828);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            height: 120,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 100,
                  height: 100,
                  child: CustomPaint(
                    painter: GaugePainter(
                      percentage: value / 100,
                    ),
                  ),
                ),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${value.toStringAsFixed(1)}%',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onBackground,
                      ),
                    ),
                    Text(
                      'Moisture',
                      style: GoogleFonts.manrope(
                        fontSize: 11,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  minimum != null && maximum != null
                      ? 'Crop range: ${minimum.toStringAsFixed(0)}% - ${maximum.toStringAsFixed(0)}%'
                      : 'Crop range unavailable',
                  style: GoogleFonts.manrope(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: value / 100,
                    minHeight: 7,
                    backgroundColor: AppColors.surfaceContainerLow,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      Color(0xFF1565C0),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Color(0xFF1565C0),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Live sensor reading',
                      style: GoogleFonts.manrope(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.onBackground,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  condition,
                  style: GoogleFonts.manrope(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: conditionColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _unavailableMoistureCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(
            Icons.sensors_off_rounded,
            size: 36,
            color: AppColors.onSurfaceVariant,
          ),
          const SizedBox(height: 10),
          Text(
            'Soil moisture unavailable',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.onBackground,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Waiting for a verified live sensor reading.',
            textAlign: TextAlign.center,
            style: GoogleFonts.manrope(
              fontSize: 12,
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// GAUGE PAINTER
// --------------------------------------------------

class GaugePainter extends CustomPainter {
  final double percentage;

  GaugePainter({required this.percentage});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    final backgroundPaint = Paint()
      ..color = AppColors.surfaceContainerLow
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8;

    canvas.drawCircle(center, radius, backgroundPaint);

    final foregroundPaint = Paint()
      ..color = const Color(0xFF1565C0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -3.14159 / 2,
      2 * 3.14159 * percentage.clamp(0.0, 1.0),
      false,
      foregroundPaint,
    );
  }

  @override
  bool shouldRepaint(GaugePainter oldDelegate) {
    return oldDelegate.percentage != percentage;
  }
}

// --------------------------------------------------
// SCHEDULE NAVIGATION
// --------------------------------------------------

class _ScheduleNavigationCard extends StatelessWidget {
  final VoidCallback onTap;

  const _ScheduleNavigationCard({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.calendar_month_rounded,
                color: Color(0xFF1565C0),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Manage irrigation schedules',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.onBackground,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Set pump start and stop dates and times',
                    style: GoogleFonts.manrope(
                      fontSize: 11,
                      color: AppColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.arrow_forward_ios_rounded,
              size: 16,
              color: Color(0xFF1565C0),
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------
// MANUAL PUMP CONTROL
// --------------------------------------------------

class _ManualPumpCard extends StatelessWidget {
  final bool? pumpOn;
  final bool sending;
  final VoidCallback onPumpOn;
  final VoidCallback onPumpOff;

  const _ManualPumpCard({
    required this.pumpOn,
    required this.sending,
    required this.onPumpOn,
    required this.onPumpOff,
  });

  @override
  Widget build(BuildContext context) {
    final statusText = pumpOn == null
        ? 'Waiting for pump status'
        : pumpOn!
            ? 'Pump is currently ON'
            : 'Pump is currently OFF';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            statusText,
            style: GoogleFonts.manrope(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed:
                      sending || pumpOn == true ? null : onPumpOn,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Pump ON'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2E7D32),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.grey.shade300,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed:
                      sending || pumpOn == false ? null : onPumpOff,
                  icon: const Icon(Icons.stop_rounded),
                  label: const Text('Pump OFF'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFC62828),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: Colors.grey.shade300,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (sending) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(
              color: Color(0xFF1565C0),
            ),
            const SizedBox(height: 5),
            Text(
              'Sending command...',
              style: GoogleFonts.manrope(
                fontSize: 11,
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
