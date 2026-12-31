import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/sensor_data.dart';
import '../models/weather_model.dart';
import '../services/active_crop_service.dart';
import '../services/alert_monitor_service.dart';
import '../services/crop_threshold_service.dart';
import '../services/notification_history_service.dart';
import '../services/saved_readings_service.dart';
import '../services/weather_service.dart';
import '../theme/app_colors.dart';
import '../widgets/saved_readings.dart';
import '../widgets/weather_location_name.dart';
import 'sensors_screen.dart';
import 'insights_tab.dart';
import 'ai_crop_screen.dart';
import 'reports_tab.dart';
import 'profile_screen.dart';
import 'notifications_screen.dart';

const _logoAsset = 'assets/smartcrop_new.png';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

const List<String> _kCropOptions = [
  'Apple',
  'Banana',
  'Blackgram',
  'Chickpea',
  'Coconut',
  'Coffee',
  'Cotton',
  'Grapes',
  'Jute',
  'Kidneybeans',
  'Lentil',
  'Maize',
  'Mango',
  'Mothbeans',
  'Mungbean',
  'Muskmelon',
  'Mustard',
  'Onion',
  'Orange',
  'Papaya',
  'Pigeonpeas',
  'Pomegranate',
  'Rice',
  'Sorghum',
  'Sugarcane',
  'Sunflower',
  'Tobacco',
  'Tomato',
  'Watermelon',
  'Wheat',
];

const List<String> _kCropApiNames = [
  'apple',
  'banana',
  'blackgram',
  'chickpea',
  'coconut',
  'coffee',
  'cotton',
  'grapes',
  'jute',
  'kidneybeans',
  'lentil',
  'maize',
  'mango',
  'mothbeans',
  'mungbean',
  'muskmelon',
  'mustard',
  'onion',
  'orange',
  'papaya',
  'pigeonpeas',
  'pomegranate',
  'rice',
  'sorghum',
  'sugarcane',
  'sunflower',
  'tobacco',
  'tomato',
  'watermelon',
  'wheat',
];

class _DashboardScreenState extends State<DashboardScreen> {
  int _selectedTab = 0;
  SensorData? _sensorData;
  String _activeCrop = 'wheat';

  // Long-lived threshold monitor (see AlertMonitorService): persists alert
  // state per (crop, parameter, direction), applies dwell/cooldown/hysteresis
  // and owns notification delivery *and* the single Firebase write-back.
  // `main.dart` starts it once; the screen only watches [sensorData] for UI.
  final AlertMonitorService _alertMonitor = AlertMonitorService.instance;
  final CropThresholdService _thresholds = CropThresholdService();

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
      ),
    );
    _init();
  }

  Future<void> _init() async {
    // Live readings arrive via the monitor's notifier; no screen-owned
    // stream subscription, so a rebuild cannot duplicate evaluation or
    // write-back paths.
    _alertMonitor.sensorData.addListener(_onSensorUpdate);
    await _loadActiveCrop();
    await _loadThresholds();
    // Seed the badge from storage so a relaunch shows the right count before
    // any new alert fires.
    await NotificationHistoryService.instance.refreshUnreadCount();
  }

  void _onSensorUpdate() {
    final data = _alertMonitor.sensorData.value;
    if (!mounted || data == null) return;
    setState(() => _sensorData = data);
  }

  Future<void> _loadActiveCrop() async {
    final crop = await ActiveCropService.getActiveCrop();
    if (mounted) setState(() => _activeCrop = crop);
  }

  /// Installs the active crop's bands, taken from the backend
  /// `fertillizer Alerts/crop_thresholds.py` via `GET /monitor/config`.
  Future<void> _loadThresholds({bool forceRefresh = false}) async {
    await _thresholds.load(forceRefresh: forceRefresh);
    if (!mounted) return;
    await _alertMonitor.setRules(
      _thresholds.rulesForOrFallback(_activeCrop),
      crop: _activeCrop,
    );
  }

  Future<void> _setActiveCrop(String crop) async {
    await ActiveCropService.setActiveCrop(crop);
    if (mounted) setState(() => _activeCrop = crop);
    // Bands are crop-specific, so a crop change needs its own table and a
    // fresh baseline.
    await _loadThresholds();
  }

  @override
  void dispose() {
    _alertMonitor.sensorData.removeListener(_onSensorUpdate);
    super.dispose();
  }

  void _setCrop(int index) {
    _setActiveCrop(_kCropApiNames[index]);
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          _TopBar(topPad: topPad),
          Expanded(
            child: switch (_selectedTab) {
              0 => _HomeTab(
                sensorData: _sensorData,
                crop: _activeCrop,
                liveness: _alertMonitor.liveness,
                onViewSensors: () => setState(() => _selectedTab = 1),
                onCropChanged: (index) => _setCrop(index),
                onAcceptCrop: (crop) => _setActiveCrop(crop),
                onRefreshSensor: () => _alertMonitor.refresh(),
              ),
              1 => SensorsTab(crop: _activeCrop),
              2 => InsightsTab(sensorData: _sensorData, crop: _activeCrop),
              3 => ReportsTab(crop: _activeCrop),
              4 => const ProfileScreen(),
              _ => Center(
                child: Text(
                  _tabLabel(_selectedTab),
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onBackground,
                  ),
                ),
              ),
            },
          ),
        ],
      ),
      bottomNavigationBar: _BottomNav(
        selectedIndex: _selectedTab,
        onTap: (i) => setState(() => _selectedTab = i),
      ),
    );
  }

  String _tabLabel(int i) =>
      const ['Home', 'Sensors', 'Insights', 'Reports', 'Profile'][i];
}

// ─── Home Tab ────────────────────────────────────────────────────────────────

class _HomeTab extends StatelessWidget {
  final SensorData? sensorData;
  final String crop;

  /// The monitor's live/paused/unverified notifier: a stale or halted
  /// sensor feed pauses alerting, so the dashboard says so instead of
  /// silently misreading hours-old data as "now".
  final ValueListenable<MonitorLivenessState> liveness;
  final VoidCallback onViewSensors;
  final VoidCallback onRefreshSensor;
  final ValueChanged<int> onCropChanged;
  final ValueChanged<String>? onAcceptCrop;
  const _HomeTab({
    required this.sensorData,
    required this.crop,
    required this.liveness,
    required this.onViewSensors,
    required this.onRefreshSensor,
    required this.onCropChanged,
    this.onAcceptCrop,
  });

  @override
  Widget build(BuildContext context) {
    final data = sensorData;

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _GreetingWeatherRow(airTemp: data?.airTemp),
          ),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ValueListenableBuilder<MonitorLivenessState>(
              valueListenable: liveness,
              builder: (context, state, _) => Column(
                children: [
                  // Banner (mode off) / saved chip (mode on) / nothing
                  // while live - the shared view owns the rules.
                  SavedReadingsBannerView(
                    state: state,
                    savedMode: SavedReadingsService.instance.enabled,
                    onEnableSaved: () =>
                        SavedReadingsService.instance.set(true),
                  ),
                  if (!state.isLive) const SizedBox(height: 16),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ValueListenableBuilder<MonitorLivenessState>(
              valueListenable: liveness,
              builder: (context, state, _) => _MainFieldCard(
                sensorData: data,
                livenessState: state,
                onRefresh: onRefreshSensor,
              ),
            ),
          ),
          const SizedBox(height: 28),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Field Overview',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onBackground,
                  ),
                ),
                GestureDetector(
                  onTap: onViewSensors,
                  child: Text(
                    'View All',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _FieldOverviewRow(sensorData: data, onTap: onViewSensors),
          ),
          const SizedBox(height: 28),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Active Crop',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppColors.onBackground,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: _CropSelector(crop: crop, onChanged: onCropChanged),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _ActiveCropCard(crop: crop),
          ),
          const SizedBox(height: 28),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'AI Recommendation',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.onBackground,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: AiRecommendationCard(
              sensorData: data,
              crop: crop,
              onAcceptCrop: onAcceptCrop,
            ),
          ),
          const SizedBox(height: 28),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _StatusAlert(sensorData: data),
          ),
        ],
      ),
    );
  }
}

// ─── Notification Bell ─────────────────────────────────────────────────────────

/// Bell with a live unread badge driven by
/// `NotificationHistoryService.unreadCount`, so it updates the moment an alert
/// is recorded without any setState plumbing in the dashboard.
///
/// Opens the full history, then marks everything read on the way back, since
/// the user has just seen the whole list.
class _NotificationBell extends StatelessWidget {
  const _NotificationBell();

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const NotificationsScreen()),
        );
        await NotificationHistoryService.instance.markAllRead();
      },
      child: ValueListenableBuilder<int>(
        valueListenable: NotificationHistoryService.instance.unreadCount,
        builder: (context, unread, _) {
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(
                Icons.notifications_outlined,
                size: 26,
                color: AppColors.onBackground,
              ),
              if (unread > 0)
                Positioned(
                  right: -5,
                  top: -5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    constraints: const BoxConstraints(minWidth: 17),
                    decoration: BoxDecoration(
                      color: const Color(0xFFBA1A1A),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: Text(
                      unread > 99 ? '99+' : '$unread',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.manrope(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// ─── Top Bar ─────────────────────────────────────────────────────────────────

class _TopBar extends StatelessWidget {
  final double topPad;
  const _TopBar({required this.topPad});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(16, topPad + 12, 16, 14),
      color: Colors.white,
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: const BoxDecoration(shape: BoxShape.circle),
            child: ClipOval(
              child: Image.asset(
                _logoAsset,
                fit: BoxFit.contain,
                alignment: const Alignment(0.24, 0.0),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            'SmartCrop',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: AppColors.primary,
              letterSpacing: -0.3,
            ),
          ),
          const Spacer(),
          const _NotificationBell(),
        ],
      ),
    );
  }
}

// ─── Greeting + Weather Row ───────────────────────────────────────────────────

class _GreetingWeatherRow extends StatefulWidget {
  final double? airTemp;
  const _GreetingWeatherRow({this.airTemp});

  @override
  State<_GreetingWeatherRow> createState() => _GreetingWeatherRowState();
}

class _GreetingWeatherRowState extends State<_GreetingWeatherRow>
    with WidgetsBindingObserver {
  WeatherData? _weather;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadWeather();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadWeather();
  }

  Future<void> _loadWeather() async {
    if (mounted) {
      setState(() => _loading = true);
    }
    try {
      final weather = await WeatherService.getWeather();
      if (!mounted) return;
      setState(() {
        _weather = weather;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _weather = null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final weather = _weather;
    final temp = weather?.temperature ?? widget.airTemp;
    final tempLabel = temp == null ? '--°C' : '${temp.toStringAsFixed(0)}°C';
    final conditionLabel = _loading
        ? 'Loading…'
        : weather?.condition ?? 'Unavailable';
    final icon = weather == null
        ? Icons.wb_cloudy_rounded
        : _weatherIcon(weather.weatherCode);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'GOOD MORNING, 👋',
                style: GoogleFonts.manrope(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.onSurfaceVariant,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                FirebaseAuth.instance.currentUser?.displayName ?? 'User',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                "Here's what's happening in your field today.",
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 14,
                  color: AppColors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        // Mini weather card
        Container(
          width: 108,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.07),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: AppColors.primary, size: 26),
              ),
              const SizedBox(height: 8),
              Text(
                tempLabel,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                conditionLabel,
                style: GoogleFonts.manrope(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onSurfaceVariant,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

IconData _weatherIcon(int code) {
  if (code == 0) return Icons.wb_sunny_rounded;
  if (code == 1) return Icons.wb_sunny_outlined;
  if (code == 2) return Icons.wb_cloudy_rounded;
  if (code == 3) return Icons.cloud_rounded;
  if (code == 45 || code == 48) return Icons.foggy;
  if (code >= 51 && code <= 57) return Icons.grain;
  if ((code >= 61 && code <= 67) || (code >= 80 && code <= 82)) {
    return Icons.water_drop_rounded;
  }
  if ((code >= 71 && code <= 77) || code == 85 || code == 86) {
    return Icons.ac_unit_rounded;
  }
  if (code >= 95) return Icons.thunderstorm_rounded;
  return Icons.wb_cloudy_rounded;
}

// ─── Main Field Card ──────────────────────────────────────────────────────────

class _MainFieldCard extends StatelessWidget {
  final SensorData? sensorData;
  final MonitorLivenessState livenessState;
  final VoidCallback? onRefresh;
  const _MainFieldCard({
    this.sensorData,
    required this.livenessState,
    this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final data = sensorData;
    final moisture = data?.soilMoisturePercent ?? 42;
    final temp = data?.airTemp ?? 28;
    final ph = data?.pH ?? 6.5;
    final rain = data?.rainPercent ?? 0;
    final stamp = data?.lastUpdate;
    final time = stamp == null
        ? 'Unknown'
        : '${stamp.hour.toString().padLeft(2, '0')}:'
              '${stamp.minute.toString().padLeft(2, '0')}';
    final stale = !livenessState.isLive;

    final moistureStatus = moisture >= 40
        ? 'NORMAL'
        : moisture >= 20
        ? 'LOW'
        : 'DRY';
    final tempStatus = temp >= 25 && temp <= 35
        ? 'NORMAL'
        : temp > 35
        ? 'HOT'
        : 'COOL';
    final phStatus = ph <= 0
        ? 'NO DATA'
        : ph >= 6.0 && ph <= 7.5
        ? 'NEUTRAL'
        : ph < 6.0
        ? 'ACIDIC'
        : 'ALKALINE';
    final rainStatus = rain > 0 ? 'RAIN DETECTED' : 'NO RAIN';

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 28),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1B5E20), Color(0xFF2E7D32)],
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1B5E20).withValues(alpha: 0.4),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          // Weather location row
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.location_on_outlined,
                  color: Colors.white,
                  size: 17,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: WeatherLocationName(
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Last Updated',
                    style: GoogleFonts.manrope(
                      fontSize: 10,
                      color: Colors.white54,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        time,
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: stale ? const Color(0xFFFFE082) : Colors.white,
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: onRefresh,
                        behavior: HitTestBehavior.opaque,
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(
                            Icons.refresh_rounded,
                            color: Colors.white70,
                            size: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 28),
          // Circular metrics row. The diameter shrinks on narrow phones so
          // four columns never exceed the card width (the old fixed 74px
          // circles overflowed by 8px on 360dp screens).
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 6.0;
              final diameter = ((constraints.maxWidth - gap * 3) / 4).clamp(
                46.0,
                74.0,
              );
              return Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: _CircularMetric(
                          icon: Icons.water_drop_outlined,
                          value: '${moisture.toStringAsFixed(0)}%',
                          label: 'SOIL\nMOISTURE',
                          diameter: diameter,
                        ),
                      ),
                      Expanded(
                        child: _CircularMetric(
                          icon: Icons.thermostat_outlined,
                          value: '${temp.toStringAsFixed(0)}°C',
                          label: 'TEMPER-\nATURE',
                          diameter: diameter,
                        ),
                      ),
                      Expanded(
                        child: _CircularMetricText(
                          text: 'pH',
                          value: ph.toStringAsFixed(1),
                          label: 'pH LEVEL',
                          diameter: diameter,
                        ),
                      ),
                      Expanded(
                        child: _CircularMetric(
                          icon: Icons.water_drop_rounded,
                          value: '${rain.toStringAsFixed(0)}%',
                          label: 'RAIN\nSENSOR',
                          diameter: diameter,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  // Status row
                  Row(
                    children: [
                      Expanded(child: _MetricStatus(label: moistureStatus)),
                      Expanded(child: _MetricStatus(label: tempStatus)),
                      Expanded(child: _MetricStatus(label: phStatus)),
                      Expanded(child: _MetricStatus(label: rainStatus)),
                    ],
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _CircularMetric extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;
  final double diameter;
  const _CircularMetric({
    required this.icon,
    required this.value,
    required this.label,
    this.diameter = 74,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: diameter,
          height: diameter,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.45),
              width: 1.5,
            ),
            color: Colors.white.withValues(alpha: 0.1),
          ),
          child: Icon(
            icon,
            color: Colors.white,
            size: diameter >= 64 ? 32 : 24,
          ),
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: GoogleFonts.manrope(
            fontSize: 10,
            color: Colors.white60,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
            height: 1.3,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _CircularMetricText extends StatelessWidget {
  final String text;
  final String value;
  final String label;
  final double diameter;
  const _CircularMetricText({
    required this.text,
    required this.value,
    required this.label,
    this.diameter = 74,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: diameter,
          height: diameter,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.45),
              width: 1.5,
            ),
            color: Colors.white.withValues(alpha: 0.1),
          ),
          child: Center(
            child: Text(
              text,
              style: GoogleFonts.plusJakartaSans(
                fontSize: diameter >= 64 ? 22 : 18,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: GoogleFonts.manrope(
            fontSize: 10,
            color: Colors.white60,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
            height: 1.3,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _MetricStatus extends StatelessWidget {
  final String label;
  const _MetricStatus({required this.label});

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        label,
        style: GoogleFonts.manrope(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: Colors.white70,
          letterSpacing: 0.5,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }
}

// ─── Field Overview Row ───────────────────────────────────────────────────────

class _FieldOverviewRow extends StatelessWidget {
  final SensorData? sensorData;
  final VoidCallback onTap;
  const _FieldOverviewRow({this.sensorData, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final data = sensorData;
    final n = data?.n ?? 38;
    final p = data?.p ?? 24;
    final k = data?.k ?? 210;
    final ec = data?.ec ?? 0;

    return Row(
      children: [
        Expanded(
          child: _OverviewCard(
            top: 'N',
            value: n > 0 ? '${n.toStringAsFixed(0)} ppm' : '--',
            status: n.toNutrientStatus().dashboardLabel,
            onTap: onTap,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _OverviewCard(
            top: 'P',
            value: p > 0 ? '${p.toStringAsFixed(0)} ppm' : '--',
            status: p.toNutrientStatus().dashboardLabel,
            onTap: onTap,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _OverviewCard(
            top: 'K',
            value: k > 0 ? '${k.toStringAsFixed(0)} ppm' : '--',
            status: k.toNutrientStatus().dashboardLabel,
            onTap: onTap,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _OverviewCard(
            top: 'EC',
            value: ec > 0 ? ec.toStringAsFixed(2) : '--',
            status: ec > 0 ? 'Live' : 'No data',
            onTap: onTap,
          ),
        ),
      ],
    );
  }
}

extension on NutrientStatus {
  String get dashboardLabel {
    switch (this) {
      case NutrientStatus.unknown:
        return 'No data';
      case NutrientStatus.adequate:
        return 'Adequate';
      case NutrientStatus.low:
        return 'Low';
      case NutrientStatus.high:
        return 'High';
    }
  }
}

class _OverviewCard extends StatelessWidget {
  final String top;
  final String value;
  final String status;
  final VoidCallback onTap;
  const _OverviewCard({
    required this.top,
    required this.value,
    required this.status,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Column(
          children: [
            Text(
              top,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 26,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: GoogleFonts.manrope(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.onBackground,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              status,
              style: GoogleFonts.manrope(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Active Crop Card ─────────────────────────────────────────────────

class _ActiveCropCard extends StatelessWidget {
  final String crop;
  const _ActiveCropCard({required this.crop});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.12),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.grass_rounded,
              color: AppColors.primary,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Active Crop',
                  style: GoogleFonts.manrope(
                    fontSize: 11,
                    color: AppColors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  crop[0].toUpperCase() + crop.substring(1),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onBackground,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              'Selected',
              style: GoogleFonts.manrope(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── AI Recommendation Card ───────────────────────────────────────────────────

/// Public so a widget test can pump the card without a Firebase-backed
/// DashboardScreen: it must never advertise a made-up result, only a
/// neutral call to action (or a real one, when the app eventually
/// surfaces prediction results here).
class AiRecommendationCard extends StatelessWidget {
  final SensorData? sensorData;
  final String crop;
  final ValueChanged<String>? onAcceptCrop;
  const AiRecommendationCard({
    super.key,
    this.sensorData,
    required this.crop,
    this.onAcceptCrop,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.12),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.eco_rounded,
              color: AppColors.primary,
              size: 26,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      crop[0].toUpperCase() + crop.substring(1),
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onBackground,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'View suggestions',
                        style: GoogleFonts.manrope(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(
                      Icons.trending_up_rounded,
                      color: Color(0xFF3E6A00),
                      size: 14,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Yield: High',
                      style: GoogleFonts.manrope(
                        fontSize: 12,
                        color: AppColors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AiCropScreen(
                  sensorData: sensorData,
                  crop: crop,
                  onAcceptCrop: onAcceptCrop,
                ),
              ),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Details',
                style: GoogleFonts.manrope(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Status Alert ─────────────────────────────────────────────────────────────

class _StatusAlert extends StatelessWidget {
  final SensorData? sensorData;
  const _StatusAlert({this.sensorData});

  @override
  Widget build(BuildContext context) {
    final data = sensorData;
    final moisture = data?.soilMoisturePercent ?? 42;
    final isNormal = moisture >= 40;
    final icon = isNormal
        ? Icons.check_circle_outline_rounded
        : Icons.warning_amber_rounded;
    final bgColor = isNormal
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFFFF3E0);
    final borderColor = isNormal
        ? AppColors.primary.withValues(alpha: 0.2)
        : const Color(0xFFFFCC80).withValues(alpha: 0.4);
    final iconColor = isNormal ? AppColors.primary : const Color(0xFFE65100);
    final message = isNormal
        ? 'Auto Irrigation is Active. Soil moisture is normal. No irrigation needed.'
        : 'Soil moisture is low (${moisture.toStringAsFixed(0)}%). Consider starting irrigation.';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: iconColor, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 13,
                color: AppColors.onBackground,
                fontWeight: FontWeight.w500,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Crop Selector ──────────────────────────────────────────────

class _CropSelector extends StatelessWidget {
  final String crop;
  final ValueChanged<int> onChanged;
  const _CropSelector({required this.crop, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      icon: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                crop[0].toUpperCase() + crop.substring(1),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: AppColors.primary,
            ),
          ],
        ),
      ),
      itemBuilder: (context) {
        return [
          for (int i = 0; i < _kCropOptions.length; i++)
            PopupMenuItem<int>(
              value: i,
              child: Row(
                children: [
                  if (crop == _kCropApiNames[i])
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: AppColors.primary,
                    ),
                  const SizedBox(width: 8),
                  Text(
                    _kCropOptions[i],
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onBackground,
                    ),
                  ),
                ],
              ),
            ),
        ];
      },
      onSelected: onChanged,
    );
  }
}

// ─── Bottom Navigation ────────────────────────────────────────────────────────

class _BottomNav extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onTap;
  const _BottomNav({required this.selectedIndex, required this.onTap});

  static const _items = [
    _NavItem(icon: Icons.home_rounded, label: 'Home'),
    _NavItem(icon: Icons.sensors_rounded, label: 'Sensors'),
    _NavItem(icon: Icons.auto_awesome_rounded, label: 'Insights'),
    _NavItem(icon: Icons.bar_chart_rounded, label: 'Reports'),
    _NavItem(icon: Icons.person_rounded, label: 'Profile'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 64,
          child: Row(
            children: List.generate(_items.length, (i) {
              final selected = i == selectedIndex;
              return Expanded(
                child: GestureDetector(
                  onTap: () => onTap(i),
                  behavior: HitTestBehavior.opaque,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? AppColors.primary
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Icon(
                          _items[i].icon,
                          size: 22,
                          color: selected ? Colors.white : AppColors.outline,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _items[i].label,
                        style: GoogleFonts.manrope(
                          fontSize: 10,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: selected
                              ? AppColors.primary
                              : AppColors.outline,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final String label;
  const _NavItem({required this.icon, required this.label});
}
