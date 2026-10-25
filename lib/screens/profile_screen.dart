import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../theme/app_colors.dart';
import '../models/alert_rule.dart';
import '../services/alert_monitor_service.dart';
import '../services/auth_service.dart';
import '../services/notification_service.dart';
import '../services/saved_readings_service.dart';
import 'edit_profile_screen.dart';
import 'my_fields_screen.dart';
import 'connected_sensors_screen.dart';
import 'field_location_screen.dart';
import 'help_center_screen.dart';
import 'login_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final AuthService _authService = AuthService();

  @override
  void initState() {
    super.initState();
    // Keep the subtitle in step with the setting (the dashboard banner
    // button can flip it too).
    SavedReadingsService.instance.enabled.addListener(_onSavedModeChanged);
  }

  @override
  void dispose() {
    SavedReadingsService.instance.enabled.removeListener(_onSavedModeChanged);
    super.dispose();
  }

  void _onSavedModeChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _toggleSavedReadings() => SavedReadingsService.instance.set(
    !SavedReadingsService.instance.enabled.value,
  );

  String _savedReadingsSubtitle() =>
      SavedReadingsService.instance.enabled.value ? 'On' : 'Off';

  Future<void> _logout() async {
    await _authService.logout();
    if (mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),

          // ── User Info Section ──
          Center(
            child: Column(
              children: [
                // Name and Email
                Text(
                  FirebaseAuth.instance.currentUser?.displayName ?? 'User',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onBackground,
                  ),
                ),

                const SizedBox(height: 4),

                Text(
                  FirebaseAuth.instance.currentUser?.email ?? '',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 14,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),

                const SizedBox(height: 16),

                // Edit Profile Button
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: AppColors.primary, width: 2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const EditProfileScreen(),
                        ),
                      ),
                      borderRadius: BorderRadius.circular(20),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 10,
                        ),
                        child: Text(
                          'Edit Profile',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 40),

          // ── Account Settings Section ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ACCOUNT SETTINGS',
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurfaceVariant,
                    letterSpacing: 0.5,
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.map_rounded,
                  iconColor: const Color(0xFFB9F474),
                  title: 'My Fields',
                  subtitle: '3 Active',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const MyFieldsScreen()),
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.location_on_rounded,
                  iconColor: AppColors.primary,
                  title: 'Field Location',
                  subtitle: 'Set Location',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const FieldLocationScreen(),
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.sensors_rounded,
                  iconColor: const Color(0xFF00796B),
                  title: 'Connected Sensors',
                  subtitle: 'Connected',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ConnectedSensorsScreen(),
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.save_outlined,
                  iconColor: AppColors.secondary,
                  title: 'Use saved readings when the sensor is offline',
                  subtitle: _savedReadingsSubtitle(),
                  onTap: _toggleSavedReadings,
                ),
              ],
            ),
          ),

          const SizedBox(height: 40),

          // ── Support Section ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SUPPORT & MORE',
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurfaceVariant,
                    letterSpacing: 0.5,
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.help_rounded,
                  iconColor: const Color(0xFFE7E9E4),
                  iconTextColor: AppColors.onSurfaceVariant,
                  title: 'Help Center',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const HelpCenterScreen()),
                  ),
                ),

                const SizedBox(height: 12),

                _SettingCard(
                  icon: Icons.shield_rounded,
                  iconColor: const Color(0xFFE7E9E4),
                  iconTextColor: AppColors.onSurfaceVariant,
                  title: 'Privacy Policy',
                  onTap: () {},
                ),
              ],
            ),
          ),

          const SizedBox(height: 40),

          // ── Debug Section (release builds never see it) ──
          if (kDebugMode)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _DebugActionsCard(),
            ),

          // ── Logout Button ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                Material(
                  color: const Color(0xFFFFDAD6),
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    onTap: () {
                      showDialog(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: Text(
                            'Logout',
                            style: GoogleFonts.plusJakartaSans(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          content: Text(
                            'Are you sure you want to logout?',
                            style: GoogleFonts.plusJakartaSans(),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: Text(
                                'Cancel',
                                style: GoogleFonts.plusJakartaSans(
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(context);
                                _logout();
                              },
                              child: Text(
                                'Logout',
                                style: GoogleFonts.plusJakartaSans(
                                  color: const Color(0xFFBA1A1A),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 16,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.logout_rounded,
                            color: Color(0xFFBA1A1A),
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          Text(
                            'Logout Account',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFFBA1A1A),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 24),

                Text(
                  'App Version 2.4.0 (Stable)',
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    color: AppColors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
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

// ─── Debug Actions (kDebugMode only) ──────────────────────────────────────

class _DebugActionsCard extends StatelessWidget {
  const _DebugActionsCard();

  /// Posts one real notification through NotificationService, with no
  /// monitor, cooldown or limiter in between, and reports the OS-side
  /// enabled state plus any failure.
  Future<void> _sendTestNotification(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final enabledNow = await NotificationService.instance
          .areNotificationsEnabled();
      final rule = AlertRule(
        key: 'N',
        label: 'Nitrogen',
        unit: 'ppm',
        min: 107,
        max: 131,
        buffer: 0,
        read: (data) => data.n,
      );
      await NotificationService.instance.sendTestAlert(
        AlertEvent(
          rule: rule,
          value: 40,
          status: AlertStatus.critical,
          previous: null,
          at: DateTime.now(),
        ),
        crop: 'debug',
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Test notification posted (real path, bypassing limiter). '
            'areNotificationsEnabled: $enabledNow',
          ),
          backgroundColor: AppColors.primary,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Test notification failed: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  /// Clears the alert state machine's persisted decisions (cooldowns,
  /// bands, dwell) and lets the next reading count as the first one.
  /// Login, caches and the installed rule table are untouched.
  Future<void> _resetAlertState(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AlertMonitorService.instance.resetAlertState();
      await AlertMonitorService.instance.flush();
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Alert state cleared: cooldowns, bands, dwell. '
            'Next reading is evaluated as the first.',
          ),
          backgroundColor: AppColors.primary,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Reset failed: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'DEBUG',
          style: GoogleFonts.manrope(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.onSurfaceVariant,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 12),
        _SettingCard(
          icon: Icons.notifications_active_rounded,
          iconColor: const Color(0xFF42A5F5),
          title: 'Send test notification',
          subtitle: 'Bypass limiter',
          onTap: () => _sendTestNotification(context),
        ),
        const SizedBox(height: 12),
        _SettingCard(
          icon: Icons.restart_alt_rounded,
          iconColor: const Color(0xFFFFB74D),
          title: 'Reset alert state',
          subtitle: 'Cooldowns + bands',
          onTap: () => _resetAlertState(context),
        ),
      ],
    );
  }
}

// ─── Setting Card Widget ──────────────────────────────────────────────────

class _SettingCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color? iconTextColor;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  const _SettingCard({
    required this.icon,
    required this.iconColor,
    this.iconTextColor,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFBFCABA), width: 1),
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
              // Icon Container
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: iconColor,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  color: iconTextColor ?? Colors.white,
                  size: 20,
                ),
              ),

              const SizedBox(width: 16),

              // Title and Subtitle
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.onBackground,
                      ),
                    ),
                  ],
                ),
              ),

              // Subtitle or Chevron
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: GoogleFonts.manrope(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurfaceVariant,
                  ),
                )
              else
                const SizedBox(width: 8),

              const SizedBox(width: 8),

              Icon(
                Icons.chevron_right_rounded,
                color: AppColors.onSurfaceVariant,
                size: 24,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
