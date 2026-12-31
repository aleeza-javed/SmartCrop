import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;

import '../services/server_config_service.dart';
import '../theme/app_colors.dart';

class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key});

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  late final TextEditingController _controller;
  String? _error;
  bool _saving = false;
  bool _testing = false;
  String? _testMessage;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: ServerConfigService.instance.baseUrl.value,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
      _testMessage = null;
    });

    final ok = await ServerConfigService.instance.set(_controller.text);
    if (!mounted) return;

    setState(() {
      _saving = false;
      if (!ok) {
        _error = 'Enter a valid address, e.g. 10.240.252.91:5000';
      } else {
        _controller.text = ServerConfigService.instance.baseUrl.value;
      }
    });

    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Server set to ${ServerConfigService.instance.baseUrl.value}',
          ),
          backgroundColor: AppColors.primary,
        ),
      );
    }
  }

  Future<void> _testConnection() async {
    FocusScope.of(context).unfocus();
    final normalized = ServerConfigService.normalize(_controller.text);
    if (normalized == null) {
      setState(() {
        _error = 'Enter a valid address, e.g. 10.240.252.91:5000';
        _testMessage = null;
      });
      return;
    }

    setState(() {
      _testing = true;
      _error = null;
      _testMessage = null;
    });

    try {
      final response = await http
          .get(Uri.parse('$normalized/health'))
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;

      if (response.statusCode == 200) {
        String detail = 'Backend reachable';
        try {
          final body = json.decode(response.body);
          if (body is Map<String, dynamic>) {
            final model = body['model'];
            final status = body['status'];
            detail = [
              model,
              status,
            ].whereType<Object>().map((e) => '$e').join(' · ');
          }
        } catch (_) {}
        setState(() {
          _testing = false;
          _testOk = true;
          _testMessage = detail.isEmpty ? 'Backend reachable' : detail;
        });
      } else {
        setState(() {
          _testing = false;
          _testOk = false;
          _testMessage = 'Backend replied with HTTP ${response.statusCode}';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testOk = false;
        _testMessage = 'Could not reach the server: $e';
      });
    }
  }

  Future<void> _resetDefault() async {
    await ServerConfigService.instance.reset();
    if (!mounted) return;
    setState(() {
      _controller.text = ServerConfigService.defaultBaseUrl;
      _error = null;
      _testMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Backend Server',
          style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w700),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Server Address',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Use the LAN IP of the computer running the SmartCrop backend, '
              'including port 5000. Change this when the computer moves to a '
              'different Wi-Fi; no APK rebuild is needed.',
              style: GoogleFonts.manrope(
                fontSize: 13,
                color: AppColors.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _controller,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              decoration: InputDecoration(
                labelText: 'Base URL',
                hintText: '10.240.252.91:5000',
                errorText: _error,
                prefixIcon: const Icon(Icons.dns_rounded),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Examples: 10.240.252.91:5000  ·  http://192.168.2.1:5000  ·  '
              'https://your-server.example.com',
              style: GoogleFonts.manrope(
                fontSize: 11,
                color: AppColors.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_rounded),
                label: Text(_saving ? 'Saving...' : 'Save Address'),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _testing ? null : _testConnection,
                icon: _testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded),
                label: Text(_testing ? 'Testing...' : 'Test Connection'),
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: TextButton(
                onPressed: _saving ? null : _resetDefault,
                child: const Text('Reset to default'),
              ),
            ),
            if (_testMessage != null) ...[
              const SizedBox(height: 8),
              _ResultCard(ok: _testOk, message: _testMessage!),
            ],
            const SizedBox(height: 24),
            ValueListenableBuilder<String>(
              valueListenable: ServerConfigService.instance.baseUrl,
              builder: (context, value, _) {
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Active now',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        value,
                        style: GoogleFonts.manrope(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.onBackground,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final bool ok;
  final String message;

  const _ResultCard({required this.ok, required this.message});

  @override
  Widget build(BuildContext context) {
    final color = ok ? AppColors.primary : AppColors.error;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_rounded,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: GoogleFonts.manrope(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
