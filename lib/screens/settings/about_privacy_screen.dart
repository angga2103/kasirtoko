import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../utils/app_info.dart';
import '../../utils/app_theme.dart';

class AboutPrivacyScreen extends StatelessWidget {
  const AboutPrivacyScreen({super.key});

  Future<void> _openWhatsApp(BuildContext context) async {
    final uri = Uri.parse(AppInfo.developerWhatsappUrl);
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Tidak dapat membuka WhatsApp otomatis. Nomor disalin: ${AppInfo.developerWhatsappDisplay}',
            ),
          ),
        );
        await Clipboard.setData(const ClipboardData(text: AppInfo.developerWhatsappDisplay));
      }
    } catch (_) {
      await Clipboard.setData(const ClipboardData(text: AppInfo.developerWhatsappDisplay));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Nomor WhatsApp developer disalin: ${AppInfo.developerWhatsappDisplay}'),
          ),
        );
      }
    }
  }

  Future<void> _copyText(BuildContext context, String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: AppTheme.success),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tentang Aplikasi & Privasi'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildAppHeaderCard(),
                const SizedBox(height: 14),
                _buildDeveloperCard(context),
                const SizedBox(height: 14),
                _buildPrivacyPolicyCard(context),
                const SizedBox(height: 14),
                _buildTermsAndPlayStoreCard(),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAppHeaderCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: AppTheme.primaryGreenSoft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.borderLight),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              'assets/branding/kasirtoko_admin_logo.png',
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.point_of_sale_rounded, size: 32, color: AppTheme.primaryGreen),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  AppInfo.appName,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.textDark),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _badgeChip(AppInfo.versionDisplay, AppTheme.primaryGreen),
                    _badgeChip('Offline-First SQLite', Colors.teal),
                    _badgeChip('Tanpa Iklan', AppTheme.accentBlue),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'ID Paket: ${AppInfo.packageId} • Rilis ${AppInfo.releaseDateLabel}',
                  style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeveloperCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.verified_user_rounded, color: AppTheme.primaryGreen, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Informasi Pengembang Resmi',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _infoRow('Developer Studio', AppInfo.developerName, bold: true),
          _infoRow('Bidang', AppInfo.developerRole),
          _infoRow('WhatsApp Dukungan', '${AppInfo.developerWhatsappDisplay} (${AppInfo.developerWhatsappInternational})', bold: true),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: () => _openWhatsApp(context),
                icon: const Icon(Icons.chat_rounded, size: 18),
                label: const Text('Hubungi WhatsApp ${AppInfo.developerWhatsappDisplay}'),
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryGreen),
              ),
              OutlinedButton.icon(
                onPressed: () => _copyText(
                  context,
                  AppInfo.developerWhatsappDisplay,
                  'Nomor WhatsApp ${AppInfo.developerWhatsappDisplay} disalin.',
                ),
                icon: const Icon(Icons.copy_rounded, size: 17),
                label: const Text('Salin Nomor WA'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacyPolicyCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.privacy_tip_rounded, color: AppTheme.accentBlue, size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Kebijakan Privasi & Keamanan Data',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Transparansi pemrosesan data lokal & izin Android untuk kepatuhan Google Play Store.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 12),
          for (final sec in AppInfo.privacySections) ...[
            Text(
              sec.title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: AppTheme.textDark),
            ),
            const SizedBox(height: 4),
            Text(
              sec.body,
              style: const TextStyle(fontSize: 12.2, color: AppTheme.textSecondary, height: 1.45),
            ),
            const SizedBox(height: 10),
          ],
          OutlinedButton.icon(
            onPressed: () => _copyText(
              context,
              AppInfo.buildCopyablePrivacyDocument(),
              'Teks Kebijakan Privasi disalin ke clipboard.',
            ),
            icon: const Icon(Icons.copy_all_rounded, size: 18),
            label: const Text('Salin Teks Kebijakan Privasi (Play Console)'),
          ),
        ],
      ),
    );
  }

  Widget _buildTermsAndPlayStoreCard() {
    return Container(
      decoration: AppTheme.cardDecoration(),
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: ThemeData(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: true,
            maintainState: true,
            tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            leading: const Icon(Icons.gavel_rounded, color: AppTheme.accentIndigo),
            title: const Text(
              'Ketentuan Penggunaan & Info Publikasi Store',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            children: [
              for (final sec in AppInfo.termsSections) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    sec.title,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.8),
                  ),
                ),
                const SizedBox(height: 3),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    sec.body,
                    style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary, height: 1.4),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.borderLight),
                ),
                child: const Text(
                  'Ringkasan Kepatuhan Toko Aplikasi:\n'
                  '• Kategori: Bisnis / Point of Sale\n'
                  '• Pengumpul Data Cloud: Tidak Ada (Penyimpanan Lokal di Perangkat)\n'
                  '• Konten Iklan: Tidak Ada\n'
                  '• Kontak Pengembang: ${AppInfo.developerName} (WA ${AppInfo.developerWhatsappDisplay})',
                  style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badgeChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }

  Widget _infoRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 125,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                color: AppTheme.textDark,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
