import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/alert_monitor_service.dart';
import '../theme/app_colors.dart';

/// Human-friendly age phrase used by every saved-readings surface:
/// minutes under 60, hours under a day, then whole days; 'age unknown'
/// when no LastUpdate stamp exists.
String savedAgeText(int? minutes) {
  if (minutes == null) return 'age unknown';
  if (minutes < 1) return '<1 min';
  if (minutes < 60) return '$minutes min';
  if (minutes < 1440) return '${minutes ~/ 60} h';
  final days = minutes ~/ 1440;
  return days == 1 ? '1 day' : '$days days';
}

/// The one dashboard-facing view of the monitor's liveness:
///  - live            -> nothing at all
///  - saved mode on   -> "Saved readings · age" chip (decision: the
///                       label appears whenever the monitor is not live)
///  - offline/off     -> "Sensor offline: last data N old. Alerts paused."
///                       with a "Use saved readings" button
///  - unverified/off  -> "No live sensor data yet. Alerts paused." with
///                       the same button
///
/// Flipping [savedMode] (from the button or the Profile screen) switches
/// the view on the next rebuild - the monitor applies the mode to
/// evaluation on its side.
class SavedReadingsBannerView extends StatelessWidget {
  final MonitorLivenessState state;
  final ValueListenable<bool> savedMode;
  final VoidCallback onEnableSaved;

  const SavedReadingsBannerView({
    super.key,
    required this.state,
    required this.savedMode,
    required this.onEnableSaved,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: savedMode,
      builder: (context, saved, _) {
        if (state.isLive) return const SizedBox.shrink();
        if (saved || state.isSaved) return SavedReadingsChip(state: state);
        final offline = state.mode == MonitorLiveness.offline;
        final age = savedAgeText(state.minutesAgo);
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          decoration: BoxDecoration(
            color: AppColors.errorContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(
                offline ? Icons.wifi_off : Icons.sensors_off,
                size: 18,
                color: AppColors.error,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  offline
                      ? 'Sensor offline: last data $age old. Alerts paused.'
                      : 'No live sensor data yet. Alerts paused.',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onErrorContainer,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: onEnableSaved,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  'Use saved readings',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Tiny label for secondary screens (crop analysis, sensor cards,
/// fertilizer advisor): shows "Saved readings · age" while the monitor
/// runs on stored data, hidden while the feed is live or while alerts
/// are paused (the pause banner is dashboard-only).
///
/// [stateOverride] exists for tests; production watches the monitor
/// singleton's liveness notifier.
class SavedReadingsLabel extends StatelessWidget {
  final MonitorLivenessState? stateOverride;
  final ValueListenable<bool>? savedMode;

  const SavedReadingsLabel({super.key, this.stateOverride, this.savedMode});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MonitorLivenessState>(
      valueListenable: AlertMonitorService.instance.liveness,
      builder: (context, liveState, _) {
        final current = stateOverride ?? liveState;
        final saved = savedMode?.value ?? false;
        if (current.isLive) return const SizedBox.shrink();
        if (!saved && !current.isSaved) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
          child: SavedReadingsChip(state: current),
        );
      },
    );
  }
}

/// Small chip ("Saved readings · 2 h old") shown while the monitor runs
/// on stored data. Used on the dashboard and by [SavedReadingsLabel].
class SavedReadingsChip extends StatelessWidget {
  final MonitorLivenessState state;

  const SavedReadingsChip({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final age = savedAgeText(state.minutesAgo);
    final text = age == 'age unknown'
        ? 'Saved readings · age unknown'
        : 'Saved readings · $age old';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.save_outlined,
            size: 14,
            color: AppColors.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(
            text,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
