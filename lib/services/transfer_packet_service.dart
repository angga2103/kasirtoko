import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/stock_transfer.dart';

/// Data paket pengiriman stok antar cabang (`KTTFR1:` / `.kttrf`) yang telah terverifikasi.
class TransferOutPacketData {
  final int schemaVersion;
  final String transferUuid;
  final String docNumber;
  final String sourceBranchName;
  final String sourceBranchPhone;
  final String targetBranchName;
  final String targetBranchPhone;
  final String targetBranchAddress;
  final String driverName;
  final String vehicleNumber;
  final String note;
  final DateTime sentAt;
  final String sentByName;
  final List<StockTransferItemModel> items;
  final String checksum;

  TransferOutPacketData({
    this.schemaVersion = TransferPacketService.packetSchemaVersion,
    required this.transferUuid,
    required this.docNumber,
    required this.sourceBranchName,
    this.sourceBranchPhone = '',
    required this.targetBranchName,
    this.targetBranchPhone = '',
    this.targetBranchAddress = '',
    this.driverName = '',
    this.vehicleNumber = '',
    this.note = '',
    required this.sentAt,
    required this.sentByName,
    required this.items,
    this.checksum = '',
  });

  factory TransferOutPacketData.fromTransfer(StockTransferModel transfer) {
    return TransferOutPacketData(
      schemaVersion: TransferPacketService.packetSchemaVersion,
      transferUuid: transfer.transferUuid,
      docNumber: transfer.docNumber,
      sourceBranchName: transfer.sourceBranchName,
      sourceBranchPhone: transfer.sourceBranchPhone,
      targetBranchName: transfer.targetBranchName,
      targetBranchPhone: transfer.targetBranchPhone,
      targetBranchAddress: transfer.targetBranchAddress,
      driverName: transfer.driverName,
      vehicleNumber: transfer.vehicleNumber,
      note: transfer.note,
      sentAt: transfer.sentAt ?? transfer.createdAt,
      sentByName: transfer.sentByName.isNotEmpty
          ? transfer.sentByName
          : transfer.createdByName,
      items: transfer.items,
      checksum: transfer.packetChecksum,
    );
  }

  Map<String, dynamic> toPayloadWithoutChecksum() {
    return {
      'packet_type': 'KTTFR',
      'schema_version': schemaVersion,
      'transfer_uuid': transferUuid,
      'doc_number': docNumber,
      'source_branch_name': sourceBranchName,
      'source_branch_phone': sourceBranchPhone,
      'target_branch_name': targetBranchName,
      'target_branch_phone': targetBranchPhone,
      'target_branch_address': targetBranchAddress,
      'driver_name': driverName,
      'vehicle_number': vehicleNumber,
      'note': note,
      'sent_at': sentAt.toIso8601String(),
      'sent_by_name': sentByName,
      'items': items
          .map((item) => {
                'product_sku': item.productSku,
                'product_barcode': item.productBarcode,
                'product_name': item.productName,
                'category': item.category,
                'unit_name': item.unitName,
                'conversion_factor': item.conversionFactor,
                'qty_sent': item.qtySent,
                'cost_price': item.costPrice,
                'selling_price': item.sellingPrice,
                'base_unit': item.baseUnit,
                'item_note': item.itemNote,
              })
          .toList(),
    };
  }

  factory TransferOutPacketData.fromMap(Map<String, dynamic> map) {
    final rawItems = map['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      throw const FormatException('Paket transfer tidak memiliki daftar barang.');
    }

    final parsedItems = <StockTransferItemModel>[];
    for (final entry in rawItems) {
      if (entry is! Map) {
        throw const FormatException('Format item dalam paket transfer tidak valid.');
      }
      final m = Map<String, dynamic>.from(entry);
      final name = (m['product_name'] ?? '').toString().trim();
      final qtySent = (m['qty_sent'] as num?)?.toDouble() ?? 0.0;
      if (name.isEmpty || qtySent <= 0) {
        throw const FormatException('Item paket transfer memiliki nama atau jumlah tidak valid.');
      }
      parsedItems.add(
        StockTransferItemModel(
          productSku: (m['product_sku'] ?? '').toString(),
          productBarcode: (m['product_barcode'] ?? '').toString(),
          productName: name,
          category: (m['category'] ?? 'Umum').toString(),
          unitName: (m['unit_name'] ?? 'Pcs').toString(),
          conversionFactor: (m['conversion_factor'] as num?)?.toDouble() ?? 1.0,
          qtySent: qtySent,
          qtyReceivedGood: qtySent,
          costPrice: (m['cost_price'] as num?)?.toDouble() ?? 0.0,
          sellingPrice: (m['selling_price'] as num?)?.toDouble() ?? 0.0,
          baseUnit: (m['base_unit'] ?? m['unit_name'] ?? 'Pcs').toString(),
          itemNote: (m['item_note'] ?? '').toString(),
        ),
      );
    }

    final uuid = (map['transfer_uuid'] ?? '').toString().trim();
    final docNo = (map['doc_number'] ?? '').toString().trim();
    if (uuid.isEmpty || docNo.isEmpty) {
      throw const FormatException('Paket transfer tidak memiliki identitas dokumen yang sah.');
    }

    return TransferOutPacketData(
      schemaVersion: (map['schema_version'] as num?)?.toInt() ?? 1,
      transferUuid: uuid,
      docNumber: docNo,
      sourceBranchName: (map['source_branch_name'] ?? '').toString(),
      sourceBranchPhone: (map['source_branch_phone'] ?? '').toString(),
      targetBranchName: (map['target_branch_name'] ?? '').toString(),
      targetBranchPhone: (map['target_branch_phone'] ?? '').toString(),
      targetBranchAddress: (map['target_branch_address'] ?? '').toString(),
      driverName: (map['driver_name'] ?? '').toString(),
      vehicleNumber: (map['vehicle_number'] ?? '').toString(),
      note: (map['note'] ?? '').toString(),
      sentAt: DateTime.tryParse((map['sent_at'] ?? '').toString()) ?? DateTime.now(),
      sentByName: (map['sent_by_name'] ?? '').toString(),
      items: parsedItems,
      checksum: (map['checksum'] ?? '').toString(),
    );
  }
}

/// Rincian item dalam paket konfirmasi penerimaan (`KTACK1:` / `.ktack`).
class TransferAckItemData {
  final String productSku;
  final String productBarcode;
  final String productName;
  final String unitName;
  final double conversionFactor;
  final double qtySent;
  final double qtyReceivedGood;
  final double qtyDamaged;
  final double qtyMissing;
  final String itemNote;

  TransferAckItemData({
    this.productSku = '',
    this.productBarcode = '',
    required this.productName,
    this.unitName = 'Pcs',
    this.conversionFactor = 1.0,
    required this.qtySent,
    required this.qtyReceivedGood,
    this.qtyDamaged = 0.0,
    this.qtyMissing = 0.0,
    this.itemNote = '',
  });

  Map<String, dynamic> toMap() => {
        'product_sku': productSku,
        'product_barcode': productBarcode,
        'product_name': productName,
        'unit_name': unitName,
        'conversion_factor': conversionFactor,
        'qty_sent': qtySent,
        'qty_received_good': qtyReceivedGood,
        'qty_damaged': qtyDamaged,
        'qty_missing': qtyMissing,
        'item_note': itemNote,
      };

  factory TransferAckItemData.fromMap(Map<String, dynamic> map) {
    return TransferAckItemData(
      productSku: (map['product_sku'] ?? '').toString(),
      productBarcode: (map['product_barcode'] ?? '').toString(),
      productName: (map['product_name'] ?? '').toString(),
      unitName: (map['unit_name'] ?? 'Pcs').toString(),
      conversionFactor: (map['conversion_factor'] as num?)?.toDouble() ?? 1.0,
      qtySent: (map['qty_sent'] as num?)?.toDouble() ?? 0.0,
      qtyReceivedGood: (map['qty_received_good'] as num?)?.toDouble() ?? 0.0,
      qtyDamaged: (map['qty_damaged'] as num?)?.toDouble() ?? 0.0,
      qtyMissing: (map['qty_missing'] as num?)?.toDouble() ?? 0.0,
      itemNote: (map['item_note'] ?? '').toString(),
    );
  }
}

/// Paket bukti penerimaan barang dari toko penerima untuk dikirim balik ke pengirim.
class TransferAckPacketData {
  final int schemaVersion;
  final String transferUuid;
  final String sourceDocNumber;
  final String receiveDocNumber;
  final String sourceBranchName;
  final String receivingBranchName;
  final String receivedByName;
  final DateTime receivedAt;
  final String status;
  final String discrepancyNote;
  final List<TransferAckItemData> items;
  final String checksum;

  TransferAckPacketData({
    this.schemaVersion = TransferPacketService.packetSchemaVersion,
    required this.transferUuid,
    required this.sourceDocNumber,
    required this.receiveDocNumber,
    required this.sourceBranchName,
    required this.receivingBranchName,
    required this.receivedByName,
    required this.receivedAt,
    required this.status,
    this.discrepancyNote = '',
    required this.items,
    this.checksum = '',
  });

  factory TransferAckPacketData.fromReceiveTransfer(
    StockTransferModel receiveTransfer, {
    required String sourceDocNumber,
  }) {
    return TransferAckPacketData(
      schemaVersion: TransferPacketService.packetSchemaVersion,
      transferUuid: receiveTransfer.transferUuid,
      sourceDocNumber: sourceDocNumber,
      receiveDocNumber: receiveTransfer.docNumber,
      sourceBranchName: receiveTransfer.sourceBranchName,
      receivingBranchName: receiveTransfer.targetBranchName,
      receivedByName: receiveTransfer.receivedByName.isNotEmpty
          ? receiveTransfer.receivedByName
          : receiveTransfer.createdByName,
      receivedAt: receiveTransfer.receivedAt ?? receiveTransfer.createdAt,
      status: receiveTransfer.status,
      discrepancyNote: receiveTransfer.discrepancyNote,
      items: receiveTransfer.items
          .map(
            (i) => TransferAckItemData(
              productSku: i.productSku,
              productBarcode: i.productBarcode,
              productName: i.productName,
              unitName: i.unitName,
              conversionFactor: i.conversionFactor,
              qtySent: i.qtySent,
              qtyReceivedGood: i.qtyReceivedGood,
              qtyDamaged: i.qtyDamaged,
              qtyMissing: i.qtyMissing,
              itemNote: i.itemNote,
            ),
          )
          .toList(),
    );
  }

  Map<String, dynamic> toPayloadWithoutChecksum() {
    return {
      'packet_type': 'KTACK',
      'schema_version': schemaVersion,
      'transfer_uuid': transferUuid,
      'source_doc_number': sourceDocNumber,
      'receive_doc_number': receiveDocNumber,
      'source_branch_name': sourceBranchName,
      'receiving_branch_name': receivingBranchName,
      'received_by_name': receivedByName,
      'received_at': receivedAt.toIso8601String(),
      'status': status,
      'discrepancy_note': discrepancyNote,
      'items': items.map((e) => e.toMap()).toList(),
    };
  }

  factory TransferAckPacketData.fromMap(Map<String, dynamic> map) {
    final rawItems = map['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      throw const FormatException('Paket konfirmasi (ACK) tidak memiliki daftar barang.');
    }

    final parsedItems = <TransferAckItemData>[];
    for (final entry in rawItems) {
      if (entry is! Map) {
        throw const FormatException('Format item dalam paket konfirmasi tidak valid.');
      }
      parsedItems.add(TransferAckItemData.fromMap(Map<String, dynamic>.from(entry)));
    }

    final uuid = (map['transfer_uuid'] ?? '').toString().trim();
    if (uuid.isEmpty) {
      throw const FormatException('Paket konfirmasi tidak memiliki UUID transfer.');
    }

    return TransferAckPacketData(
      schemaVersion: (map['schema_version'] as num?)?.toInt() ?? 1,
      transferUuid: uuid,
      sourceDocNumber: (map['source_doc_number'] ?? '').toString(),
      receiveDocNumber: (map['receive_doc_number'] ?? '').toString(),
      sourceBranchName: (map['source_branch_name'] ?? '').toString(),
      receivingBranchName: (map['receiving_branch_name'] ?? '').toString(),
      receivedByName: (map['received_by_name'] ?? '').toString(),
      receivedAt:
          DateTime.tryParse((map['received_at'] ?? '').toString()) ?? DateTime.now(),
      status: (map['status'] ?? TransferStatuses.received).toString(),
      discrepancyNote: (map['discrepancy_note'] ?? '').toString(),
      items: parsedItems,
      checksum: (map['checksum'] ?? '').toString(),
    );
  }
}

/// Service untuk menyusun, menandatangani (SHA-256), mengompresi, dan memverifikasi
/// paket transfer stok antar toko (`KTTFR1:` / `.kttrf`) dan bukti terima (`KTACK1:` / `.ktack`).
class TransferPacketService {
  static const String transferPrefix = 'KTTFR1:';
  static const String ackPrefix = 'KTACK1:';
  static const int packetSchemaVersion = 1;
  static const int qrSafeThresholdChars = 2200;

  /// Menormalisasi struktur JSON agar hash SHA-256 deterministik lintas parser & urutan key.
  static dynamic _canonicalizeValue(dynamic value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      final result = <String, dynamic>{};
      for (final k in keys) {
        if (k == 'checksum') continue;
        result[k] = _canonicalizeValue(value[k]);
      }
      return result;
    }
    if (value is List) {
      return value.map(_canonicalizeValue).toList();
    }
    if (value is num) {
      if (value is int) return value;
      final d = value.toDouble();
      if (!d.isFinite) return 0;
      final rounded = (d * 1000000).round() / 1000000.0;
      if (rounded == rounded.truncateToDouble()) {
        return rounded.toInt();
      }
      return rounded;
    }
    return value;
  }

  /// Menghitung SHA-256 hex digest dari payload tanpa field `checksum`.
  static String computePayloadChecksum(Map<String, dynamic> payload) {
    final canonical = _canonicalizeValue(payload);
    final encoded = utf8.encode(jsonEncode(canonical));
    return sha256.convert(encoded).toString();
  }

  /// Menghasilkan string paket QR terkompresi (`KTTFR1:...`) beserta checksum.
  static String encodeTransferOutPacket(StockTransferModel transfer) {
    final packetData = TransferOutPacketData.fromTransfer(transfer);
    final signedMap = _buildSignedMap(packetData.toPayloadWithoutChecksum());
    return _compressWithPrefix(transferPrefix, signedMap);
  }

  /// Menghasilkan JSON string untuk disimpan sebagai file `.kttrf` (bagikan via WA/dokumen).
  static String encodeTransferOutFileJson(StockTransferModel transfer) {
    final packetData = TransferOutPacketData.fromTransfer(transfer);
    final signedMap = _buildSignedMap(packetData.toPayloadWithoutChecksum());
    return jsonEncode(signedMap);
  }

  /// Mendekode dan memverifikasi keaslian checksum paket transfer (`KTTFR1:...` atau JSON `.kttrf`).
  static TransferOutPacketData decodeAndVerifyTransferOutPacket(String raw) {
    final map = _decodeRawPacket(
      raw,
      expectedPrefix: transferPrefix,
      expectedType: 'KTTFR',
      wrongTypeHint: 'Teks/file ini bukan paket Kirim Cabang (KTTFR).',
    );
    return TransferOutPacketData.fromMap(map);
  }

  /// Menghasilkan string paket bukti terima (`KTACK1:...`).
  static String encodeTransferAckPacket(
    StockTransferModel receiveTransfer, {
    required String sourceDocNumber,
  }) {
    final ackData = TransferAckPacketData.fromReceiveTransfer(
      receiveTransfer,
      sourceDocNumber: sourceDocNumber,
    );
    final signedMap = _buildSignedMap(ackData.toPayloadWithoutChecksum());
    return _compressWithPrefix(ackPrefix, signedMap);
  }

  /// Menghasilkan JSON string untuk disimpan sebagai file `.ktack`.
  static String encodeTransferAckFileJson(
    StockTransferModel receiveTransfer, {
    required String sourceDocNumber,
  }) {
    final ackData = TransferAckPacketData.fromReceiveTransfer(
      receiveTransfer,
      sourceDocNumber: sourceDocNumber,
    );
    final signedMap = _buildSignedMap(ackData.toPayloadWithoutChecksum());
    return jsonEncode(signedMap);
  }

  /// Mendekode dan memverifikasi keaslian paket bukti terima (`KTACK1:...` atau JSON `.ktack`).
  static TransferAckPacketData decodeAndVerifyTransferAckPacket(String raw) {
    final map = _decodeRawPacket(
      raw,
      expectedPrefix: ackPrefix,
      expectedType: 'KTACK',
      wrongTypeHint: 'Teks/file ini bukan paket Bukti Terima Cabang (KTACK).',
    );
    return TransferAckPacketData.fromMap(map);
  }

  /// Menulis konten paket ke file sementara (`.kttrf` / `.ktack`) untuk dibagikan.
  static Future<File> writeTempPacketFile({
    required String fileName,
    required String content,
    Directory? tempDir,
  }) async {
    final safeName = fileName.replaceAll(RegExp(r'[/\\:*?"<>|\s]+'), '_');
    final dir = tempDir ?? await getTemporaryDirectory();
    final target = File(p.join(dir.path, safeName));
    return target.writeAsString(content, flush: true);
  }

  /// Membaca konten string dari file `.kttrf` atau `.ktack`.
  static Future<String> readPacketFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const FormatException('File paket tidak ditemukan di penyimpanan.');
    }
    final content = await file.readAsString();
    if (content.trim().isEmpty) {
      throw const FormatException('File paket kosong.');
    }
    return content;
  }

  /// Mengekstrak nomor faktur dari barcode nota POS (`TRX|INV-...` atau langsung `INV-...`).
  static String parsePosReceiptBarcode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.toUpperCase().startsWith('TRX|')) {
      final parts = trimmed.split('|');
      return parts.length >= 2 ? parts[1].trim() : '';
    }
    if (trimmed.toUpperCase().startsWith('INV-')) {
      return trimmed;
    }
    return trimmed;
  }

  static Map<String, dynamic> _buildSignedMap(Map<String, dynamic> payload) {
    final checksum = computePayloadChecksum(payload);
    return {
      ...payload,
      'checksum': checksum,
    };
  }

  static String _compressWithPrefix(String prefix, Map<String, dynamic> signedMap) {
    final jsonBytes = utf8.encode(jsonEncode(signedMap));
    final compressed = zlib.encode(jsonBytes);
    final encoded = base64Url.encode(compressed).replaceAll('=', '');
    return '$prefix$encoded';
  }

  static Map<String, dynamic> _decodeRawPacket(
    String raw, {
    required String expectedPrefix,
    required String expectedType,
    required String wrongTypeHint,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Data paket kosong.');
    }

    String jsonString;
    if (trimmed.startsWith('{')) {
      jsonString = trimmed;
    } else if (trimmed.startsWith(expectedPrefix)) {
      final b64Payload = trimmed.substring(expectedPrefix.length).trim();
      final padded = _padBase64(b64Payload);
      try {
        final compressed = base64Url.decode(padded);
        final decompressed = zlib.decode(compressed);
        jsonString = utf8.decode(decompressed);
      } catch (e) {
        throw FormatException('Gagal membuka kompresi paket transfer: $e');
      }
    } else if (trimmed.startsWith(transferPrefix) || trimmed.startsWith(ackPrefix)) {
      throw FormatException(wrongTypeHint);
    } else {
      throw FormatException(
        'Format kode tidak dikenali. Harap scan QR / pilih file yang diawali $expectedPrefix.',
      );
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(jsonString);
    } catch (_) {
      throw const FormatException('Struktur JSON paket transfer rusak atau tidak valid.');
    }

    if (decoded is! Map) {
      throw const FormatException('Struktur root paket harus berupa objek JSON.');
    }

    final map = Map<String, dynamic>.from(decoded);
    final packetType = (map['packet_type'] ?? '').toString().trim();
    if (packetType.isNotEmpty && packetType != expectedType) {
      throw FormatException(wrongTypeHint);
    }

    final providedChecksum = (map['checksum'] ?? '').toString().trim();
    if (providedChecksum.isEmpty) {
      throw const FormatException('Paket tidak memiliki tanda tangan keamanan (checksum).');
    }

    final expectedChecksum = computePayloadChecksum(map);
    if (providedChecksum != expectedChecksum) {
      throw const FormatException(
        'Verifikasi SHA-256 gagal: isi paket telah berubah atau rusak.',
      );
    }

    return map;
  }

  static String _padBase64(String input) {
    final mod = input.length % 4;
    if (mod == 0) return input;
    return input + ('=' * (4 - mod));
  }
}
