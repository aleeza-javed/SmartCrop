import 'package:flutter/material.dart';

import '../services/location_service.dart';

/// Shows the same saved location the weather feature uses.
///
/// The weather service reads [LocationService.getSavedLocation], so this
/// widget reads it too instead of resolving the place a second way. The
/// label refreshes on first build and whenever the app returns to the
/// foreground, so a location saved while the app was backgrounded cannot
/// leave stale text behind.
class WeatherLocationName extends StatefulWidget {
  final TextStyle? style;
  final String loadingText;
  final String unavailableText;

  const WeatherLocationName({
    super.key,
    this.style,
    this.loadingText = 'Locating…',
    this.unavailableText = 'Location unavailable',
  });

  @override
  State<WeatherLocationName> createState() => _WeatherLocationNameState();
}

class _WeatherLocationNameState extends State<WeatherLocationName>
    with WidgetsBindingObserver {
  bool _loading = true;
  String? _name;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
      });
    }

    final location = await LocationService.getSavedLocation();

    if (!mounted) return;

    setState(() {
      _name = location?.name;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = _loading
        ? widget.loadingText
        : (_name == null || _name!.trim().isEmpty
            ? widget.unavailableText
            : _name!);

    return Text(
      text,
      style: widget.style,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
