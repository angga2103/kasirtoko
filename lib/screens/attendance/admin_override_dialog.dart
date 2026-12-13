import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../utils/app_theme.dart';

/// Prompts an authorized Owner/Admin/Supervisor to enter their PIN and reason
/// inline without logging out the currently signed-in employee.
Future<({UserModel authorizer, String reason})?> showAdminOverrideDialog(
  BuildContext context, {
  required String title,
  required String subtitle,
  required bool Function(UserModel user) permissionCheck,
  String deniedMessage =
      'PIN benar, tetapi akun tersebut tidak memiliki wewenang otorisasi yang dibutuhkan.',
  String reasonLabel = 'Alasan Otorisasi / Catatan Audit *',
  String reasonHint = 'Contoh: Kamera bermasalah / lupa absen / pulang darurat',
  String defaultReason = '',
  String confirmLabel = 'Otorisasi Sekarang',
}) {
  return showDialog<({UserModel authorizer, String reason})>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _AdminOverrideDialogContent(
      title: title,
      subtitle: subtitle,
      permissionCheck: permissionCheck,
      deniedMessage: deniedMessage,
      reasonLabel: reasonLabel,
      reasonHint: reasonHint,
      defaultReason: defaultReason,
      confirmLabel: confirmLabel,
    ),
  );
}

class _AdminOverrideDialogContent extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool Function(UserModel user) permissionCheck;
  final String deniedMessage;
  final String reasonLabel;
  final String reasonHint;
  final String defaultReason;
  final String confirmLabel;

  const _AdminOverrideDialogContent({
    required this.title,
    required this.subtitle,
    required this.permissionCheck,
    required this.deniedMessage,
    required this.reasonLabel,
    required this.reasonHint,
    required this.defaultReason,
    required this.confirmLabel,
  });

  @override
  State<_AdminOverrideDialogContent> createState() =>
      _AdminOverrideDialogContentState();
}

class _AdminOverrideDialogContentState
    extends State<_AdminOverrideDialogContent> {
  final TextEditingController _pinCtrl = TextEditingController();
  late final TextEditingController _reasonCtrl;
  bool _verifying = false;
  bool _obscurePin = true;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _reasonCtrl = TextEditingController(text: widget.defaultReason);
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pinCtrl.text.trim();
    final reason = _reasonCtrl.text.trim();
    if (pin.isEmpty) {
      setState(() => _errorMsg = 'PIN Owner/Admin/Supervisor wajib diisi.');
      return;
    }
    if (reason.isEmpty) {
      setState(() => _errorMsg = 'Alasan otorisasi wajib diisi untuk audit log.');
      return;
    }

    setState(() {
      _verifying = true;
      _errorMsg = null;
    });

    final auth = Provider.of<AuthProvider>(context, listen: false);
    final res = await auth.verifyAuthorizedOverrideByPin(
      pin,
      permissionCheck: widget.permissionCheck,
      deniedMessage: widget.deniedMessage,
    );
    if (!mounted) return;

    if (res.authorizer == null) {
      setState(() {
        _verifying = false;
        _errorMsg = res.error ?? 'Otorisasi PIN ditolak.';
      });
      return;
    }

    Navigator.of(context).pop((authorizer: res.authorizer!, reason: reason));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Row(
        children: [
          const Icon(Icons.admin_panel_settings_rounded, color: AppTheme.accentOrange),
          const SizedBox(width: 8),
          Expanded(child: Text(widget.title)),
        ],
      ),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.subtitle,
              style: const TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('admin_override_pin_field'),
              controller: _pinCtrl,
              keyboardType: TextInputType.number,
              obscureText: _obscurePin,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'PIN Owner / Admin / Supervisor *',
                prefixIcon: const Icon(Icons.pin_rounded),
                suffixIcon: IconButton(
                  icon: Icon(_obscurePin ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _obscurePin = !_obscurePin),
                ),
              ),
              onSubmitted: (_) => _verifying ? null : _submit(),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('admin_override_reason_field'),
              controller: _reasonCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: widget.reasonLabel,
                hintText: widget.reasonHint,
              ),
            ),
            if (_errorMsg != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.accentRedSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _errorMsg!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.accentRed,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _verifying ? null : () => Navigator.of(context).pop(null),
          child: const Text('Batal'),
        ),
        ElevatedButton(
          key: const ValueKey('admin_override_submit_btn'),
          style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentOrange),
          onPressed: _verifying ? null : _submit,
          child: Text(_verifying ? 'Memverifikasi...' : widget.confirmLabel),
        ),
      ],
    );
  }
}
