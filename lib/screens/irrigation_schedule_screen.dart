
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/irrigation_service.dart';
import '../theme/app_colors.dart';

class IrrigationScheduleScreen extends StatefulWidget {
  const IrrigationScheduleScreen({super.key});

  @override
  State<IrrigationScheduleScreen> createState() =>
      _IrrigationScheduleScreenState();
}

class _IrrigationScheduleScreenState
    extends State<IrrigationScheduleScreen> {
  final IrrigationService _service = IrrigationService();

  bool _working = false;

  Future<void> _createSchedule() async {
    final result = await showDialog<_ScheduleTimes>(
      context: context,
      builder: (_) => const _ScheduleEditorDialog(),
    );

    if (result == null || !mounted) return;

    await _saveSchedule(result);
  }

  Future<void> _editSchedule(IrrigationSchedule schedule) async {
    final result = await showDialog<_ScheduleTimes>(
      context: context,
      builder: (_) => _ScheduleEditorDialog(
        initialStart: schedule.startAt,
        initialEnd: schedule.endAt,
      ),
    );

    if (result == null || !mounted) return;

    await _saveSchedule(result, scheduleId: schedule.id);
  }

  Future<void> _saveSchedule(
    _ScheduleTimes times, {
    String? scheduleId,
  }) async {
    if (_working) return;

    setState(() => _working = true);

    try {
      // Check for overlapping scheduled or running pump operations.
      final existing = await _service.schedulesStream().first;

      for (final item in existing) {
        if (item.id == scheduleId) continue;

        if (item.status == 'cancelled' ||
            item.status == 'completed') {
          continue;
        }

        final overlaps = times.start.isBefore(item.endAt) &&
            times.end.isAfter(item.startAt);

        if (overlaps) {
          throw Exception(
            'This time overlaps with another scheduled or running irrigation.',
          );
        }
      }

      if (scheduleId == null) {
        await _service.createSchedule(
          startAt: times.start,
          endAt: times.end,
        );
      } else {
        await _service.updateSchedule(
          scheduleId: scheduleId,
          startAt: times.start,
          endAt: times.end,
        );
      }

      if (!mounted) return;

      _showMessage(
        scheduleId == null
            ? 'Irrigation schedule saved.'
            : 'Irrigation schedule updated.',
      );
    } catch (e) {
      if (!mounted) return;
      _showMessage(_errorMessage(e));
    } finally {
      if (mounted) {
        setState(() => _working = false);
      }
    }
  }

  Future<void> _cancelSchedule(IrrigationSchedule schedule) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel schedule?'),
        content: const Text(
          'Are you sure you want to cancel this irrigation schedule?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Cancel Schedule',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      await _service.cancelSchedule(schedule.id);

      if (!mounted) return;
      _showMessage('Schedule cancelled.');
    } catch (e) {
      if (!mounted) return;
      _showMessage(_errorMessage(e));
    }
  }

  Future<void> _deleteSchedule(IrrigationSchedule schedule) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete schedule?'),
        content: const Text(
          'This will permanently remove this schedule from Firebase.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      await _service.deleteSchedule(schedule.id);

      if (!mounted) return;
      _showMessage('Schedule deleted.');
    } catch (e) {
      if (!mounted) return;
      _showMessage(_errorMessage(e));
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _errorMessage(Object error) {
    return error.toString().replaceFirst('Exception: ', '');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: const Color(0xFF1565C0),
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          'Irrigation Schedule',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: StreamBuilder<List<IrrigationSchedule>>(
        stream: _service.schedulesStream(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _MessageView(
              icon: Icons.error_outline_rounded,
              title: 'Unable to load schedules',
              message: 'Please check your Firebase connection and try again.',
            );
          }

          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(
              child: CircularProgressIndicator(
                color: Color(0xFF1565C0),
              ),
            );
          }

          final schedules = snapshot.data ?? [];

         

          final upcoming = schedules
              .where((s) => s.status == 'scheduled')
              .toList();

          final running = schedules
              .where((s) => s.status == 'running')
              .toList();

          final completed = schedules
              .where((s) => s.status == 'completed')
              .toList();

          final cancelled = schedules
              .where((s) => s.status == 'cancelled')
              .toList();

          upcoming.sort((a, b) => a.startAt.compareTo(b.startAt));
          running.sort((a, b) => a.startAt.compareTo(b.startAt));
          completed.sort((a, b) => b.startAt.compareTo(a.startAt));
          cancelled.sort((a, b) => b.startAt.compareTo(a.startAt));

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 110),
            children: [
              _InfoCard(
                title: 'One pump · Multiple schedules',
                message:
                    'Choose when your pump should turn ON and when it should turn OFF.',
                icon: Icons.water_drop_rounded,
              ),

              const SizedBox(height: 22),

              _SectionHeader(
                title: 'Upcoming',
                count: upcoming.length,
              ),

              if (upcoming.isEmpty)
                const _EmptySchedules(
                  message: 'No upcoming irrigation schedules.',
                )
              else
                ...upcoming.map(
                  (schedule) => _ScheduleCard(
                    schedule: schedule,
                    onEdit: () => _editSchedule(schedule),
                    onCancel: () => _cancelSchedule(schedule),
                    onDelete: () => _deleteSchedule(schedule),
                  ),
                ),

              const SizedBox(height: 20),

              _SectionHeader(
                title: 'Currently Running',
                count: running.length,
              ),

              if (running.isEmpty)
                const _EmptySchedules(
                  message: 'No scheduled irrigation is running.',
                )
              else
                ...running.map(
                  (schedule) => _ScheduleCard(
                    schedule: schedule,
                    onCancel: () => _cancelSchedule(schedule),
                    onDelete: () => _deleteSchedule(schedule),
                  ),
                ),

              const SizedBox(height: 20),

              _SectionHeader(
                title: 'Completed',
                count: completed.length,
              ),

              if (completed.isEmpty)
                const _EmptySchedules(
                  message: 'No completed schedules yet.',
                )
              else
                ...completed.map(
                  (schedule) => _ScheduleCard(
                    schedule: schedule,
                    onDelete: () => _deleteSchedule(schedule),
                  ),
                ),

              const SizedBox(height: 20),

              _SectionHeader(
                title: 'Cancelled',
                count: cancelled.length,
              ),

              if (cancelled.isEmpty)
                const _EmptySchedules(
                  message: 'No cancelled schedules.',
                )
              else
                ...cancelled.map(
                  (schedule) => _ScheduleCard(
                    schedule: schedule,
                    onDelete: () => _deleteSchedule(schedule),
                  ),
                ),

              if (_working) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(
                  color: Color(0xFF1565C0),
                ),
              ],
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _working ? null : _createSchedule,
        backgroundColor: const Color(0xFF1565C0),
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: Text(
          'Create Schedule',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

// --------------------------------------------------
// SCHEDULE EDITOR
// --------------------------------------------------

class _ScheduleTimes {
  final DateTime start;
  final DateTime end;

  const _ScheduleTimes({
    required this.start,
    required this.end,
  });
}

class _ScheduleEditorDialog extends StatefulWidget {
  final DateTime? initialStart;
  final DateTime? initialEnd;

  const _ScheduleEditorDialog({
    this.initialStart,
    this.initialEnd,
  });

  @override
  State<_ScheduleEditorDialog> createState() =>
      _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState
    extends State<_ScheduleEditorDialog> {
  late DateTime _startDate;
  late DateTime _endDate;

  late TimeOfDay _startTime;
  late TimeOfDay _endTime;

  @override
  void initState() {
    super.initState();

    final now = DateTime.now();

    _startDate = widget.initialStart == null
        ? DateTime(now.year, now.month, now.day)
        : DateUtils.dateOnly(widget.initialStart!);

    _endDate = widget.initialEnd == null
        ? DateTime(now.year, now.month, now.day)
        : DateUtils.dateOnly(widget.initialEnd!);

    _startTime = widget.initialStart == null
        ? TimeOfDay.fromDateTime(now.add(const Duration(minutes: 10)))
        : TimeOfDay.fromDateTime(widget.initialStart!);

    _endTime = widget.initialEnd == null
        ? TimeOfDay.fromDateTime(now.add(const Duration(minutes: 30)))
        : TimeOfDay.fromDateTime(widget.initialEnd!);
  }

  DateTime get _startDateTime => DateTime(
        _startDate.year,
        _startDate.month,
        _startDate.day,
        _startTime.hour,
        _startTime.minute,
      );

  DateTime get _endDateTime => DateTime(
        _endDate.year,
        _endDate.month,
        _endDate.day,
        _endTime.hour,
        _endTime.minute,
      );

  Future<void> _chooseStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate.isBefore(DateUtils.dateOnly(DateTime.now()))
          ? DateUtils.dateOnly(DateTime.now())
          : _startDate,
      firstDate: DateUtils.dateOnly(DateTime.now()),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null) {
      setState(() {
        _startDate = picked;

        if (_endDate.isBefore(_startDate)) {
          _endDate = _startDate;
        }
      });
    }
  }

  Future<void> _chooseEndDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate.isBefore(_startDate) ? _startDate : _endDate,
      firstDate: _startDate,
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null) {
      setState(() => _endDate = picked);
    }
  }

  Future<void> _chooseStartTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _startTime,
    );

    if (picked != null) {
      setState(() => _startTime = picked);
    }
  }

  Future<void> _chooseEndTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _endTime,
    );

    if (picked != null) {
      setState(() => _endTime = picked);
    }
  }

  void _submit() {
    final start = _startDateTime;
    final end = _endDateTime;

    if (!start.isAfter(DateTime.now())) {
      _showError('Choose a start time in the future.');
      return;
    }

    if (!end.isAfter(start)) {
      _showError('The end time must be later than the start time.');
      return;
    }

    Navigator.pop(
      context,
      _ScheduleTimes(start: start, end: end),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.initialStart != null;

    return AlertDialog(
      title: Text(
        editing ? 'Edit Schedule' : 'Create Schedule',
        style: GoogleFonts.plusJakartaSans(
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _DateTimePickerRow(
              label: 'Pump ON',
              date: _startDate,
              time: _startTime,
              onDateTap: _chooseStartDate,
              onTimeTap: _chooseStartTime,
            ),
            const SizedBox(height: 18),
            _DateTimePickerRow(
              label: 'Pump OFF',
              date: _endDate,
              time: _endTime,
              onDateTap: _chooseEndDate,
              onTimeTap: _chooseEndTime,
            ),
            const SizedBox(height: 14),
            Text(
              'The ESP32 must be online and have the updated scheduling firmware to execute this schedule when the app is closed.',
              style: GoogleFonts.manrope(
                fontSize: 11,
                height: 1.5,
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1565C0),
            foregroundColor: Colors.white,
          ),
          child: Text(editing ? 'Save Changes' : 'Save Schedule'),
        ),
      ],
    );
  }
}

// --------------------------------------------------
// DATE AND TIME PICKER ROW
// --------------------------------------------------

class _DateTimePickerRow extends StatelessWidget {
  final String label;
  final DateTime date;
  final TimeOfDay time;
  final VoidCallback onDateTap;
  final VoidCallback onTimeTap;

  const _DateTimePickerRow({
    required this.label,
    required this.date,
    required this.time,
    required this.onDateTap,
    required this.onTimeTap,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: AppColors.onBackground,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onDateTap,
                icon: const Icon(Icons.calendar_today_rounded, size: 16),
                label: Text(_formatDate(date)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onTimeTap,
                icon: const Icon(Icons.access_time_rounded, size: 16),
                label: Text(time.format(context)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// --------------------------------------------------
// INFORMATION CARD
// --------------------------------------------------

class _InfoCard extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;

  const _InfoCard({
    required this.title,
    required this.message,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFE3F2FD),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF1565C0).withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF1565C0), size: 28),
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
                    color: const Color(0xFF0D47A1),
                  ),
                ),
                const SizedBox(height: 4),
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
// SECTION HEADER
// --------------------------------------------------

class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;

  const _SectionHeader({
    required this.title,
    required this.count,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(
            title,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.onBackground,
            ),
          ),
          const Spacer(),
          Text(
            '$count',
            style: GoogleFonts.manrope(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// SCHEDULE CARD
// --------------------------------------------------

class _ScheduleCard extends StatelessWidget {
  final IrrigationSchedule schedule;
  final VoidCallback? onEdit;
  final VoidCallback? onCancel;
  final VoidCallback onDelete;

  const _ScheduleCard({
    required this.schedule,
    this.onEdit,
    this.onCancel,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final status = schedule.status.toLowerCase();

    final statusColor = switch (status) {
      'running' => const Color(0xFF1565C0),
      'completed' => const Color(0xFF2E7D32),
      'cancelled' => Colors.red.shade700,
      _ => Colors.orange.shade800,
    };

    final statusLabel = switch (status) {
      'running' => 'RUNNING',
      'completed' => 'COMPLETED',
      'cancelled' => 'CANCELLED',
      'scheduled' => 'SCHEDULED',
      _ => status.toUpperCase(),
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: AppColors.outlineVariant,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 7,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.water_drop_rounded,
                color: Color(0xFF1565C0),
                size: 21,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _formatDate(schedule.startAt),
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onBackground,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  statusLabel,
                  style: GoogleFonts.manrope(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _TimeDetail(
                  label: 'Pump ON',
                  time: _formatTime(schedule.startAt),
                ),
              ),
              Expanded(
                child: _TimeDetail(
                  label: 'Pump OFF',
                  time: _formatTime(schedule.endAt),
                ),
              ),
            ],
          ),
          if (onEdit != null || onCancel != null || true) ...[
            const Divider(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (onEdit != null)
                  TextButton.icon(
                    onPressed: onEdit,
                    icon: const Icon(Icons.edit_rounded, size: 15),
                    label: const Text('Edit'),
                  ),
                if (onCancel != null)
                  TextButton.icon(
                    onPressed: onCancel,
                    icon: const Icon(Icons.cancel_outlined, size: 15),
                    label: const Text('Cancel'),
                  ),
                TextButton.icon(
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 15),
                  label: const Text('Delete'),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// --------------------------------------------------
// TIME DETAIL
// --------------------------------------------------

class _TimeDetail extends StatelessWidget {
  final String label;
  final String time;

  const _TimeDetail({
    required this.label,
    required this.time,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: GoogleFonts.manrope(
            fontSize: 11,
            color: AppColors.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          time,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: AppColors.onBackground,
          ),
        ),
      ],
    );
  }
}

// --------------------------------------------------
// EMPTY STATE
// --------------------------------------------------

class _EmptySchedules extends StatelessWidget {
  final String message;

  const _EmptySchedules({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        vertical: 22,
        horizontal: 16,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: GoogleFonts.manrope(
          fontSize: 12,
          color: AppColors.onSurfaceVariant,
        ),
      ),
    );
  }
}

// --------------------------------------------------
// MESSAGE STATE
// --------------------------------------------------

class _MessageView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  const _MessageView({
    required this.icon,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: AppColors.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              title,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.manrope(
                fontSize: 12,
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------
// DATE AND TIME FORMATTING
// --------------------------------------------------

String _formatDate(DateTime date) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  return '${date.day} ${months[date.month - 1]} ${date.year}';
}

String _formatTime(DateTime date) {
  final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
  final minute = date.minute.toString().padLeft(2, '0');
  final period = date.hour >= 12 ? 'PM' : 'AM';

  return '$hour:$minute $period';
}
