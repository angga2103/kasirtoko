import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../utils/app_theme.dart';
import '../widgets/image_picker_cropper.dart';
import 'image_media_service.dart';

class ProcessedEvidencePhoto {
  final String photoUuid;
  final String filePath;
  final String sha256Hex;
  final int sizeBytes;

  const ProcessedEvidencePhoto({
    required this.photoUuid,
    required this.filePath,
    required this.sha256Hex,
    required this.sizeBytes,
  });
}

/// Handles evidence photo capture/pick, orientation normalization, deterministic
/// JPEG compression (sized safely for LAN transmission), and SHA-256 hashing.
class EvidencePhotoService {
  static const int maxTargetBytes = 360 * 1024;
  static const int maxUploadRawBytes = 1500 * 1024;

  static Future<Directory> _evidenceDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'media', 'evidence'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Compresses [sourcePath] into JPEG (max [maxDimension]px, target <= ~360KB),
  /// writes to permanent evidence storage, and returns path + SHA-256 digest.
  static Future<ProcessedEvidencePhoto?> compressAndSaveFile({
    required String sourcePath,
    String prefix = 'ev',
    int maxDimension = 1080,
    String? customDirectoryPath,
  }) async {
    final file = File(sourcePath);
    if (!await file.exists()) return null;
    final raw = await file.readAsBytes();
    return compressAndSaveBytes(
      rawBytes: raw,
      prefix: prefix,
      maxDimension: maxDimension,
      customDirectoryPath: customDirectoryPath,
    );
  }

  static Future<ProcessedEvidencePhoto?> compressAndSaveBytes({
    required Uint8List rawBytes,
    String prefix = 'ev',
    int maxDimension = 1080,
    String? customDirectoryPath,
  }) async {
    var decoded = img.decodeImage(rawBytes);
    if (decoded == null) return null;
    decoded = img.bakeOrientation(decoded);

    if (decoded.width > maxDimension || decoded.height > maxDimension) {
      if (decoded.width >= decoded.height) {
        decoded = img.copyResize(decoded, width: maxDimension);
      } else {
        decoded = img.copyResize(decoded, height: maxDimension);
      }
    }

    Uint8List encoded = Uint8List.fromList(img.encodeJpg(decoded, quality: 82));
    for (final q in const [68, 54, 42]) {
      if (encoded.length <= maxTargetBytes) break;
      encoded = Uint8List.fromList(img.encodeJpg(decoded, quality: q));
    }
    if (encoded.length > maxTargetBytes && decoded.width > 720) {
      final smaller = decoded.width >= decoded.height
          ? img.copyResize(decoded, width: 720)
          : img.copyResize(decoded, height: 720);
      encoded = Uint8List.fromList(img.encodeJpg(smaller, quality: 55));
    }

    final dir = customDirectoryPath != null
        ? Directory(customDirectoryPath)
        : await _evidenceDir();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final uuid = const Uuid().v4();
    final safePrefix = prefix.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final targetPath = p.join(dir.path, '${safePrefix}_$uuid.jpg');
    await File(targetPath).writeAsBytes(encoded, flush: true);

    final digest = sha256.convert(encoded).toString();
    return ProcessedEvidencePhoto(
      photoUuid: uuid,
      filePath: targetPath,
      sha256Hex: digest,
      sizeBytes: encoded.length,
    );
  }

  /// Validates Base64 image uploaded by Staff terminal, checks JPEG/PNG magic bytes,
  /// verifies optional [expectedSha256], stores compressed copy on Admin device, and
  /// returns the authoritative saved file metadata.
  static Future<ProcessedEvidencePhoto> saveUploadedEvidence({
    required String base64Data,
    String? expectedSha256,
    String? preferredPhotoUuid,
    String prefix = 'staff_ev',
    String? customDirectoryPath,
  }) async {
    final cleaned = base64Data.trim();
    if (cleaned.isEmpty) {
      throw const FormatException('Data foto base64 kosong.');
    }
    late final Uint8List bytes;
    try {
      bytes = base64Decode(cleaned);
    } catch (_) {
      throw const FormatException('Format base64 foto tidak valid.');
    }
    if (bytes.isEmpty || bytes.length > maxUploadRawBytes) {
      throw const FormatException('Ukuran foto bukti tidak valid atau melebihi batas 1.5 MB.');
    }
    if (!_hasImageMagicBytes(bytes)) {
      throw const FormatException('File bukan gambar JPEG/PNG yang sah.');
    }
    final actualSha = sha256.convert(bytes).toString().toLowerCase();
    if (expectedSha256 != null &&
        expectedSha256.trim().isNotEmpty &&
        actualSha != expectedSha256.trim().toLowerCase()) {
      throw const FormatException('Hash SHA-256 foto bukti tidak cocok (korup saat transmisi).');
    }

    // Re-decode safely to strip any non-image trailing data & guarantee clean storage
    var decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException('Data gambar tidak dapat didekode.');
    }
    // Store exact verified bytes when already <= maxUploadRawBytes JPEG so SHA-256 stays identical!
    final isJpeg = bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;
    final Uint8List toWrite = isJpeg ? bytes : Uint8List.fromList(img.encodeJpg(decoded, quality: 82));
    final finalSha = sha256.convert(toWrite).toString().toLowerCase();

    final dir = customDirectoryPath != null
        ? Directory(customDirectoryPath)
        : await _evidenceDir();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final uuid = (preferredPhotoUuid != null && preferredPhotoUuid.trim().isNotEmpty)
        ? preferredPhotoUuid.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '')
        : const Uuid().v4();
    final safePrefix = prefix.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final targetPath = p.join(dir.path, '${safePrefix}_$uuid.jpg');
    await File(targetPath).writeAsBytes(toWrite, flush: true);

    return ProcessedEvidencePhoto(
      photoUuid: uuid,
      filePath: targetPath,
      sha256Hex: finalSha,
      sizeBytes: toWrite.length,
    );
  }

  static bool _hasImageMagicBytes(Uint8List b) {
    final isJpg = b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;
    final isPng = b.length >= 4 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
    return isJpg || isPng;
  }

  static Future<bool> verifyFileSha256(String filePath, String expectedSha256) async {
    if (filePath.isEmpty || expectedSha256.isEmpty) return false;
    final f = File(filePath);
    if (!await f.exists()) return false;
    final bytes = await f.readAsBytes();
    final digest = sha256.convert(bytes).toString().toLowerCase();
    return digest == expectedSha256.trim().toLowerCase();
  }

  /// Opens Camera or Gallery sheet on Admin device, compresses photo + computes SHA-256.
  static Future<ProcessedEvidencePhoto?> pickOrCapture(
    BuildContext context, {
    String prefix = 'admin_ev',
    String title = 'Lampirkan Foto Bukti',
  }) async {
    final source = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: Colors.blue.shade50,
                  child: const Icon(Icons.camera_alt_rounded, color: AppTheme.accentBlue),
                ),
                title: const Text('Ambil Foto dari Kamera'),
                subtitle: const Text('Otomatis dikompres & diberi hash SHA-256'),
                onTap: () => Navigator.pop(ctx, 'camera'),
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: AppTheme.primaryGreenSoft,
                  child: Icon(Icons.photo_library_rounded, color: AppTheme.primaryGreen),
                ),
                title: const Text('Pilih dari Galeri'),
                subtitle: const Text('Pilih file JPG / PNG dari perangkat'),
                onTap: () => Navigator.pop(ctx, 'gallery'),
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null || !context.mounted) return null;

    String? rawPath;
    if (source == 'gallery') {
      rawPath = await ImageMediaService.pickImageFromGallery();
    } else if (source == 'camera') {
      rawPath = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => const CameraPhotoCaptureScreen()),
      );
    }
    if (rawPath == null || rawPath.isEmpty) return null;
    return compressAndSaveFile(sourcePath: rawPath, prefix: prefix);
  }
}
