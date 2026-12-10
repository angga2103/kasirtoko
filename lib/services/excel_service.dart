import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/product.dart';
import '../models/transaction.dart';
import '../utils/date_format.dart';

enum ProductExcelField {
  sku,
  name,
  barcode,
  category,
  baseUnit,
  costPrice,
  sellingPrice,
  stock,
  minStockAlert,
  type,
  brand,
  model,
  description,
}

class ParsedProductExcelRow {
  final int rowNumber;
  final String code;
  final String name;
  final String barcode;
  final String category;
  final String baseUnit;
  final double costPrice;
  final double sellingPrice;
  final double stock;
  final double minStockAlert;
  final bool isService;
  final String brand;
  final String model;
  final String description;

  const ParsedProductExcelRow({
    required this.rowNumber,
    required this.code,
    required this.name,
    required this.barcode,
    required this.category,
    required this.baseUnit,
    required this.costPrice,
    required this.sellingPrice,
    required this.stock,
    required this.minStockAlert,
    required this.isService,
    this.brand = '',
    this.model = '',
    this.description = '',
  });

  bool get hasExplicitSku => code.trim().isNotEmpty;

  ProductModel toNewProductModel({required String assignedSku}) {
    final normalizedStock = isService ? 0.0 : stock;
    return ProductModel(
      code: assignedSku.trim(),
      name: name,
      category: category,
      barcode: barcode,
      baseUnit: baseUnit,
      costPrice: costPrice,
      sellingPrice: sellingPrice,
      stock: normalizedStock,
      minStockAlert: isService ? 0.0 : minStockAlert,
      isService: isService,
      trackStock: !isService,
      brand: brand,
      model: model,
      description: description,
    );
  }
}

class ProductExcelParseIssue {
  final int rowNumber;
  final String reason;

  const ProductExcelParseIssue({
    required this.rowNumber,
    required this.reason,
  });

  String get formatted => rowNumber > 0 ? 'Baris $rowNumber: $reason' : reason;
}

class ProductExcelParseResult {
  final bool cancelled;
  final String fileName;
  final String sheetName;
  final String? fatalError;
  final int blankRowCount;
  final List<ParsedProductExcelRow> rows;
  final List<ProductExcelParseIssue> issues;
  final List<String> recognizedColumns;

  const ProductExcelParseResult({
    this.cancelled = false,
    this.fileName = '',
    this.sheetName = '',
    this.fatalError,
    this.blankRowCount = 0,
    this.rows = const [],
    this.issues = const [],
    this.recognizedColumns = const [],
  });

  bool get hasFatalError => fatalError != null && fatalError!.isNotEmpty;
}

class ExcelImportResult {
  final int successCount;
  final int failedCount;
  final List<String> errors;

  ExcelImportResult({
    required this.successCount,
    required this.failedCount,
    required this.errors,
  });
}

/// Layanan impor/ekspor Excel (`.xlsx`) dengan skema header fleksibel,
/// SKU acak opsional, normalisasi angka/barcode Indonesia, serta file
/// template + panduan kolom untuk input massal yang cepat.
class ExcelService {
  static const List<String> productExportHeaders = [
    'Kode SKU (Opsional)',
    'Nama Produk *',
    'Barcode (Opsional)',
    'Kategori',
    'Satuan',
    'Harga Modal',
    'Harga Jual *',
    'Stok Awal',
    'Min Stok Alert',
    'Tipe (Barang/Jasa)',
    'Merek',
    'Model / Varian',
    'Catatan',
  ];

  static final Map<String, ProductExcelField> _headerAliases = {
    'kode sku': ProductExcelField.sku,
    'kode sku opsional': ProductExcelField.sku,
    'sku': ProductExcelField.sku,
    'sku opsional': ProductExcelField.sku,
    'kode': ProductExcelField.sku,
    'kode produk': ProductExcelField.sku,
    'kode barang': ProductExcelField.sku,
    'code': ProductExcelField.sku,
    'product code': ProductExcelField.sku,
    'nama produk': ProductExcelField.name,
    'nama': ProductExcelField.name,
    'nama barang': ProductExcelField.name,
    'produk': ProductExcelField.name,
    'name': ProductExcelField.name,
    'product name': ProductExcelField.name,
    'barcode': ProductExcelField.barcode,
    'barcode opsional': ProductExcelField.barcode,
    'kode barcode': ProductExcelField.barcode,
    'kode batang': ProductExcelField.barcode,
    'ean': ProductExcelField.barcode,
    'upc': ProductExcelField.barcode,
    'gtin': ProductExcelField.barcode,
    'kategori': ProductExcelField.category,
    'category': ProductExcelField.category,
    'kelompok': ProductExcelField.category,
    'grup': ProductExcelField.category,
    'satuan': ProductExcelField.baseUnit,
    'satuan dasar': ProductExcelField.baseUnit,
    'unit': ProductExcelField.baseUnit,
    'base unit': ProductExcelField.baseUnit,
    'uom': ProductExcelField.baseUnit,
    'harga modal': ProductExcelField.costPrice,
    'hpp': ProductExcelField.costPrice,
    'modal': ProductExcelField.costPrice,
    'harga beli': ProductExcelField.costPrice,
    'cost': ProductExcelField.costPrice,
    'cost price': ProductExcelField.costPrice,
    'harga jual': ProductExcelField.sellingPrice,
    'harga': ProductExcelField.sellingPrice,
    'jual': ProductExcelField.sellingPrice,
    'price': ProductExcelField.sellingPrice,
    'selling price': ProductExcelField.sellingPrice,
    'stok awal': ProductExcelField.stock,
    'stok': ProductExcelField.stock,
    'stock': ProductExcelField.stock,
    'qty': ProductExcelField.stock,
    'jumlah': ProductExcelField.stock,
    'sisa stok': ProductExcelField.stock,
    'min stok alert': ProductExcelField.minStockAlert,
    'min stok': ProductExcelField.minStockAlert,
    'stok minimum': ProductExcelField.minStockAlert,
    'stok min': ProductExcelField.minStockAlert,
    'minimum stok': ProductExcelField.minStockAlert,
    'min stock': ProductExcelField.minStockAlert,
    'min stock alert': ProductExcelField.minStockAlert,
    'tipe': ProductExcelField.type,
    'tipe barang jasa': ProductExcelField.type,
    'jenis': ProductExcelField.type,
    'is service': ProductExcelField.type,
    'jasa': ProductExcelField.type,
    'merek': ProductExcelField.brand,
    'merk': ProductExcelField.brand,
    'brand': ProductExcelField.brand,
    'model': ProductExcelField.model,
    'model varian': ProductExcelField.model,
    'varian': ProductExcelField.model,
    'catatan': ProductExcelField.description,
    'deskripsi': ProductExcelField.description,
    'keterangan': ProductExcelField.description,
    'description': ProductExcelField.description,
    'notes': ProductExcelField.description,
  };

  /// Menormalisasi spasi berlebih pada nama tampilan produk.
  static String normalizeDisplayText(String raw) {
    return raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Kunci unik nama produk untuk deduplikasi case-insensitive & spasi.
  static String normalizeNameKey(String raw) {
    return normalizeDisplayText(raw).toLowerCase();
  }

  /// Kunci unik kode SKU / barcode (trim & lowercase).
  static String normalizeCodeKey(String raw) {
    return raw.trim().toLowerCase();
  }

  static String _normalizeHeaderKey(String raw) {
    return raw
        .toLowerCase()
        .replaceAll('*', ' ')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Mengekstrak teks polos dari tipe `CellValue` milik `excel: ^4.0.6`.
  static String? extractPlainText(CellValue? cell) {
    if (cell == null) return null;
    return switch (cell) {
      TextCellValue() => cell.value.toString().trim(),
      IntCellValue() => cell.value.toString(),
      DoubleCellValue() => _doubleToPlainString(cell.value),
      BoolCellValue() => cell.value ? 'true' : 'false',
      DateCellValue() =>
        '${cell.year.toString().padLeft(4, '0')}-${cell.month.toString().padLeft(2, '0')}-${cell.day.toString().padLeft(2, '0')}',
      DateTimeCellValue() =>
        '${cell.year.toString().padLeft(4, '0')}-${cell.month.toString().padLeft(2, '0')}-${cell.day.toString().padLeft(2, '0')}',
      TimeCellValue() => cell.toString(),
      FormulaCellValue() => cell.formula.trim(),
    };
  }

  static String _doubleToPlainString(double val) {
    if (!val.isFinite) return '';
    if (val == val.truncateToDouble() &&
        val.abs() <= 9007199254740991) {
      return val.toStringAsFixed(0);
    }
    return val.toString();
  }

  /// Mem-parsing sel barcode agar angka panjang EAN/UPC tidak berubah menjadi `.0`.
  static ({String value, String? error}) parseBarcodeCell(CellValue? cell) {
    if (cell == null) return (value: '', error: null);
    switch (cell) {
      case IntCellValue():
        if (cell.value < 0) {
          return (value: '', error: 'Barcode tidak boleh bernilai negatif.');
        }
        return (value: cell.value.toString(), error: null);
      case DoubleCellValue():
        final val = cell.value;
        if (!val.isFinite || val < 0) {
          return (value: '', error: 'Format angka barcode tidak valid.');
        }
        if (val != val.truncateToDouble() || val > 9007199254740991) {
          return (
            value: '',
            error:
                'Barcode angka terlalu panjang / desimal. Ubah format sel barcode di Excel ke Text.',
          );
        }
        return (value: val.toStringAsFixed(0), error: null);
      case FormulaCellValue():
        return (
          value: '',
          error:
              'Sel barcode berisi rumus (${cell.formula}). Tempel sebagai nilai (Paste Values).',
        );
      case TextCellValue():
        var text = cell.value.toString().trim();
        if (text.isEmpty) return (value: '', error: null);
        if (RegExp(r'^[+-]?\d+([.,]\d+)?[eE][+-]?\d+$').hasMatch(text)) {
          return (
            value: '',
            error:
                'Barcode "$text" terpotong notasi ilmiah Excel. Ubah kolom Barcode menjadi format Text di Excel.',
          );
        }
        if (RegExp(r'^\d+\.0+$').hasMatch(text)) {
          text = text.split('.').first;
        }
        return (value: text, error: null);
      case BoolCellValue():
      case DateCellValue():
      case DateTimeCellValue():
      case TimeCellValue():
        return (
          value: '',
          error: 'Tipe sel barcode tidak valid. Gunakan teks atau angka barcode.',
        );
    }
  }

  /// Mem-parsing sel angka / rupiah secara fleksibel (`Rp 15.000`, `15.000,50`, `15,000.50`, dll.).
  static ({double? value, String? error}) parseFlexibleNumber(
    CellValue? cell, {
    required String fieldLabel,
    double? defaultValue,
    bool requiredField = false,
    bool allowNegative = false,
  }) {
    if (cell == null) {
      if (requiredField) {
        return (value: null, error: '$fieldLabel wajib diisi angka.');
      }
      return (value: defaultValue, error: null);
    }

    switch (cell) {
      case IntCellValue():
        final v = cell.value.toDouble();
        if (!allowNegative && v < 0) {
          return (value: null, error: '$fieldLabel tidak boleh negatif.');
        }
        return (value: v, error: null);
      case DoubleCellValue():
        final v = cell.value;
        if (!v.isFinite) {
          return (value: null, error: '$fieldLabel bukan angka yang valid.');
        }
        if (!allowNegative && v < 0) {
          return (value: null, error: '$fieldLabel tidak boleh negatif.');
        }
        return (value: v, error: null);
      case FormulaCellValue():
        return (
          value: null,
          error:
              '$fieldLabel berisi rumus (${cell.formula}). Salin lalu Paste Values sebelum impor.',
        );
      case BoolCellValue():
      case DateCellValue():
      case DateTimeCellValue():
      case TimeCellValue():
        return (value: null, error: '$fieldLabel harus berupa angka.');
      case TextCellValue():
        var raw = cell.value.toString().trim();
        if (raw.isEmpty) {
          if (requiredField) {
            return (value: null, error: '$fieldLabel wajib diisi angka.');
          }
          return (value: defaultValue, error: null);
        }

        var normalized = raw
            .replaceAll(RegExp(r'rp\.?', caseSensitive: false), '')
            .replaceAll(RegExp(r'idr', caseSensitive: false), '')
            .replaceAll(RegExp(r'\s+'), '')
            .trim();
        if (normalized.isEmpty || normalized == '-') {
          if (requiredField) {
            return (value: null, error: '$fieldLabel wajib diisi angka.');
          }
          return (value: defaultValue, error: null);
        }

        final hasDot = normalized.contains('.');
        final hasComma = normalized.contains(',');
        if (hasDot && hasComma) {
          final lastDot = normalized.lastIndexOf('.');
          final lastComma = normalized.lastIndexOf(',');
          if (lastComma > lastDot) {
            // 1.250.000,50 -> 1250000.50
            normalized = normalized.replaceAll('.', '').replaceAll(',', '.');
          } else {
            // 1,250,000.50 -> 1250000.50
            normalized = normalized.replaceAll(',', '');
          }
        } else if (hasDot) {
          // 15.000 or 1.250.000 -> Indonesian thousands grouping
          if (RegExp(r'^-?\d{1,3}(\.\d{3})+$').hasMatch(normalized)) {
            normalized = normalized.replaceAll('.', '');
          }
        } else if (hasComma) {
          if (RegExp(r'^-?\d{1,3}(,\d{3})+$').hasMatch(normalized)) {
            normalized = normalized.replaceAll(',', '');
          } else {
            normalized = normalized.replaceAll(',', '.');
          }
        }

        final parsed = double.tryParse(normalized);
        if (parsed == null || !parsed.isFinite) {
          return (
            value: null,
            error: '$fieldLabel ("$raw") bukan angka yang valid.',
          );
        }
        if (!allowNegative && parsed < 0) {
          return (value: null, error: '$fieldLabel tidak boleh negatif.');
        }
        return (value: parsed, error: null);
    }
  }

  static bool _parseServiceFlag(String raw) {
    final lower = raw.trim().toLowerCase();
    return lower == '1' ||
        lower == 'ya' ||
        lower == 'yes' ||
        lower == 'true' ||
        lower == 'jasa' ||
        lower == 'layanan' ||
        lower == 'service';
  }

  static Map<ProductExcelField, int> _resolveHeaderMapping(List<Data?> row) {
    final mapping = <ProductExcelField, int>{};
    for (int col = 0; col < row.length; col++) {
      final cellText = extractPlainText(row[col]?.value);
      if (cellText == null || cellText.isEmpty) continue;
      final normalized = _normalizeHeaderKey(cellText);
      final field = _headerAliases[normalized];
      if (field != null && !mapping.containsKey(field)) {
        mapping[field] = col;
      }
    }
    return mapping;
  }

  static ({String sheetName, Sheet sheet, int headerRowIndex, Map<ProductExcelField, int> mapping})?
      _findBestProductSheet(Excel excel) {
    final sheetNames = excel.tables.keys.toList();
    sheetNames.sort((a, b) {
      int score(String name) {
        final low = name.toLowerCase();
        if (low.contains('panduan') || low.contains('guide')) return 10;
        if (low.contains('template') || low.contains('master') || low.contains('produk')) {
          return 0;
        }
        return 5;
      }

      return score(a).compareTo(score(b));
    });

    for (final sheetName in sheetNames) {
      final sheet = excel.tables[sheetName];
      if (sheet == null || sheet.rows.isEmpty) continue;
      final maxHeaderScan = sheet.rows.length < 6 ? sheet.rows.length : 6;
      for (int r = 0; r < maxHeaderScan; r++) {
        final mapping = _resolveHeaderMapping(sheet.rows[r]);
        final hasName = mapping.containsKey(ProductExcelField.name);
        if (hasName && mapping.length >= 2) {
          return (
            sheetName: sheetName,
            sheet: sheet,
            headerRowIndex: r,
            mapping: mapping,
          );
        }
      }
    }
    return null;
  }

  /// Memilih file `.xlsx` dari penyimpanan perangkat dan mem-parsing sesuai skema produk.
  static Future<ProductExcelParseResult> pickAndParseProductsExcelDetailed() async {
    final pickedFile = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls'],
    );

    if (pickedFile == null || pickedFile.path == null) {
      return const ProductExcelParseResult(cancelled: true);
    }

    Uint8List? bytes;
    final file = File(pickedFile.path!);
    if (await file.exists()) {
      bytes = await file.readAsBytes();
    }

    if (bytes == null || bytes.isEmpty) {
      return ProductExcelParseResult(
        fileName: pickedFile.name,
        fatalError: 'File Excel kosong atau tidak dapat dibaca.',
      );
    }

    return parseProductsExcelBytes(
      bytes,
      fileName: pickedFile.name,
    );
  }

  /// Mem-parsing bytes file `.xlsx` menjadi baris produk tervalidasi.
  /// - SKU boleh dikosongkan / kolom SKU boleh tidak ada (otomatis di-random saat impor).
  /// - Mendukung urutan kolom bebas berdasarkan nama header.
  static ProductExcelParseResult parseProductsExcelBytes(
    Uint8List bytes, {
    String fileName = 'import.xlsx',
  }) {
    if (bytes.isEmpty) {
      return ProductExcelParseResult(
        fileName: fileName,
        fatalError: 'File Excel kosong.',
      );
    }

    final Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (_) {
      return ProductExcelParseResult(
        fileName: fileName,
        fatalError:
            'File tidak dapat dibaca sebagai Excel (.xlsx). Pastikan file berformat .xlsx (Excel Workbook) yang valid.',
      );
    }

    final detected = _findBestProductSheet(excel);
    if (detected == null) {
      return ProductExcelParseResult(
        fileName: fileName,
        fatalError:
            'Header kolom produk tidak ditemukan. Pastikan ada baris judul dengan kolom minimal "Nama Produk" dan "Harga Jual", atau gunakan Unduh Template Excel.',
      );
    }

    final sheet = detected.sheet;
    final mapping = detected.mapping;
    if (!mapping.containsKey(ProductExcelField.sellingPrice)) {
      return ProductExcelParseResult(
        fileName: fileName,
        sheetName: detected.sheetName,
        fatalError: 'Kolom wajib "Harga Jual" belum ada di baris header Excel.',
      );
    }

    CellValue? cellAt(List<Data?> row, ProductExcelField field) {
      final col = mapping[field];
      if (col == null || col >= row.length) return null;
      return row[col]?.value;
    }

    final rows = <ParsedProductExcelRow>[];
    final issues = <ProductExcelParseIssue>[];
    var blankRowCount = 0;

    for (int r = detected.headerRowIndex + 1; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      final excelRowNum = r + 1;

      var allEmpty = true;
      for (final colIdx in mapping.values) {
        if (colIdx < row.length) {
          final txt = extractPlainText(row[colIdx]?.value);
          if (txt != null && txt.isNotEmpty) {
            allEmpty = false;
            break;
          }
        }
      }
      if (allEmpty) {
        blankRowCount++;
        continue;
      }

      final rawName = extractPlainText(cellAt(row, ProductExcelField.name)) ?? '';
      final name = normalizeDisplayText(rawName);
      if (name.isEmpty) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: 'Nama Produk wajib diisi.',
          ),
        );
        continue;
      }

      final sellRes = parseFlexibleNumber(
        cellAt(row, ProductExcelField.sellingPrice),
        fieldLabel: 'Harga Jual',
        requiredField: true,
      );
      if (sellRes.error != null || sellRes.value == null) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: sellRes.error ?? 'Harga Jual tidak valid.',
          ),
        );
        continue;
      }

      final costRes = parseFlexibleNumber(
        cellAt(row, ProductExcelField.costPrice),
        fieldLabel: 'Harga Modal',
        defaultValue: 0.0,
      );
      if (costRes.error != null) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: costRes.error!,
          ),
        );
        continue;
      }

      final stockRes = parseFlexibleNumber(
        cellAt(row, ProductExcelField.stock),
        fieldLabel: 'Stok Awal',
        defaultValue: 0.0,
      );
      if (stockRes.error != null) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: stockRes.error!,
          ),
        );
        continue;
      }

      final typeRaw = extractPlainText(cellAt(row, ProductExcelField.type)) ?? 'Barang';
      final isService = _parseServiceFlag(typeRaw);

      final minStockRes = parseFlexibleNumber(
        cellAt(row, ProductExcelField.minStockAlert),
        fieldLabel: 'Min Stok Alert',
        defaultValue: isService ? 0.0 : 5.0,
      );
      if (minStockRes.error != null) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: minStockRes.error!,
          ),
        );
        continue;
      }

      final barcodeRes = parseBarcodeCell(cellAt(row, ProductExcelField.barcode));
      if (barcodeRes.error != null) {
        issues.add(
          ProductExcelParseIssue(
            rowNumber: excelRowNum,
            reason: barcodeRes.error!,
          ),
        );
        continue;
      }

      final skuRaw = extractPlainText(cellAt(row, ProductExcelField.sku)) ?? '';
      final categoryRaw = extractPlainText(cellAt(row, ProductExcelField.category)) ?? '';
      final unitRaw = extractPlainText(cellAt(row, ProductExcelField.baseUnit)) ?? '';
      final brandRaw = extractPlainText(cellAt(row, ProductExcelField.brand)) ?? '';
      final modelRaw = extractPlainText(cellAt(row, ProductExcelField.model)) ?? '';
      final descRaw = extractPlainText(cellAt(row, ProductExcelField.description)) ?? '';

      rows.add(
        ParsedProductExcelRow(
          rowNumber: excelRowNum,
          code: skuRaw.trim(),
          name: name,
          barcode: barcodeRes.value,
          category: categoryRaw.trim().isEmpty ? 'Umum' : normalizeDisplayText(categoryRaw),
          baseUnit: unitRaw.trim().isEmpty ? 'Pcs' : normalizeDisplayText(unitRaw),
          costPrice: costRes.value ?? 0.0,
          sellingPrice: sellRes.value!,
          stock: isService ? 0.0 : (stockRes.value ?? 0.0),
          minStockAlert: isService ? 0.0 : (minStockRes.value ?? 5.0),
          isService: isService,
          brand: normalizeDisplayText(brandRaw),
          model: normalizeDisplayText(modelRaw),
          description: descRaw.trim(),
        ),
      );
    }

    final headerNames = <String>[
      for (final f in mapping.keys) f.name,
    ];

    return ProductExcelParseResult(
      fileName: fileName,
      sheetName: detected.sheetName,
      blankRowCount: blankRowCount,
      rows: rows,
      issues: issues,
      recognizedColumns: headerNames,
    );
  }

  /// Helper kompatibel untuk pemanggil lama. Mengimpor memakai jalur aman dengan SKU opsional.
  static Future<List<ProductModel>> pickAndParseProductsExcel() async {
    final result = await pickAndParseProductsExcelDetailed();
    if (result.cancelled || result.hasFatalError) return [];
    return [
      for (final row in result.rows)
        row.toNewProductModel(
          assignedSku: row.hasExplicitSku
              ? row.code
              : 'PRD-${DateTime.now().millisecondsSinceEpoch % 100000}-${row.rowNumber}',
        ),
    ];
  }

  static void _styleHeaderRow(Sheet sheet, int columnCount) {
    final headerStyle = CellStyle(
      bold: true,
      fontColorHex: ExcelColor.white,
      backgroundColorHex: ExcelColor.fromHexString('FF1B5E20'),
      horizontalAlign: HorizontalAlign.Left,
      verticalAlign: VerticalAlign.Center,
    );
    for (int col = 0; col < columnCount; col++) {
      sheet
          .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0))
          .cellStyle = headerStyle;
    }
  }

  static void _appendGuideSheet(Excel excel) {
    final guide = excel['Panduan Kolom'];
    guide.appendRow([
      TextCellValue('Kolom'),
      TextCellValue('Status'),
      TextCellValue('Default Jika Kosong'),
      TextCellValue('Keterangan & Aturan Anti-Duplikat'),
    ]);
    _styleHeaderRow(guide, 4);

    final rows = <List<String>>[
      [
        'Kode SKU (Opsional)',
        'Opsional',
        'Auto-Random (PRD-XXXXXX)',
        'Kosongkan saja agar aplikasi otomatis membuat Kode SKU unik acak dan tidak bentrok.',
      ],
      [
        'Nama Produk *',
        'Wajib',
        '-',
        'Nama barang/jasa. Jika nama sama persis (huruf besar/kecil & spasi berlebih dianggap sama), tidak akan digandakan.',
      ],
      [
        'Barcode (Opsional)',
        'Opsional',
        'Kosong',
        'Jika diisi, format sel sebagai Text agar nol depan/13 digit utuh. Barcode sama tidak akan membuat produk ganda.',
      ],
      [
        'Kategori',
        'Opsional',
        'Umum',
        'Contoh: Sembako, Minuman, Elektronik, Jasa Servis.',
      ],
      [
        'Satuan',
        'Opsional',
        'Pcs',
        'Satuan dasar jual: Pcs, Botol, Bungkus, Kg, Lusin, Dus, Unit.',
      ],
      [
        'Harga Modal',
        'Opsional',
        '0',
        'Harga modal / HPP per satuan dasar (angka tanpa huruf atau format Rupiah).',
      ],
      [
        'Harga Jual *',
        'Wajib',
        '-',
        'Harga jual ke pelanggan dalam angka >= 0.',
      ],
      [
        'Stok Awal',
        'Opsional',
        '0',
        'Stok awal di rak toko saat produk baru dibuat. Produk duplikat tidak menumpuk stok secara diam-diam.',
      ],
      [
        'Min Stok Alert',
        'Opsional',
        '5',
        'Batas peringatan stok menipis (otomatis 0 untuk tipe Jasa).',
      ],
      [
        'Tipe (Barang/Jasa)',
        'Opsional',
        'Barang',
        'Isi "Barang" atau "Jasa". Produk Jasa tidak melacak stok fisik.',
      ],
      [
        'Merek',
        'Opsional',
        'Kosong',
        'Nama merek atau brand produk.',
      ],
      [
        'Model / Varian',
        'Opsional',
        'Kosong',
        'Varian rasa, ukuran, warna, atau tipe seri.',
      ],
      [
        'Catatan',
        'Opsional',
        'Kosong',
        'Keterangan tambahan produk.',
      ],
    ];

    for (final r in rows) {
      guide.appendRow([for (final v in r) TextCellValue(v)]);
    }
  }

  /// Menghasilkan bytes template `.xlsx` siap pakai dengan contoh SKU kosong (otomatis) & panduan.
  static Uint8List buildProductTemplateExcelBytes() {
    final excel = Excel.createExcel();
    final sheet = excel['Template Produk'];
    excel.delete('Sheet1');

    sheet.appendRow([for (final h in productExportHeaders) TextCellValue(h)]);
    _styleHeaderRow(sheet, productExportHeaders.length);

    // Contoh 1: SKU dikosongkan agar di-random otomatis oleh aplikasi
    sheet.appendRow([
      TextCellValue(''),
      TextCellValue('Contoh Indomie Goreng Original'),
      TextCellValue('8998866200010'),
      TextCellValue('Makanan'),
      TextCellValue('Bungkus'),
      DoubleCellValue(2800),
      DoubleCellValue(3500),
      DoubleCellValue(40),
      DoubleCellValue(10),
      TextCellValue('Barang'),
      TextCellValue('Indofood'),
      TextCellValue('85g'),
      TextCellValue('Kosongkan Kode SKU agar dibuat otomatis oleh aplikasi'),
    ]);

    // Contoh 2: SKU & Barcode dikosongkan, atau jasa
    sheet.appendRow([
      TextCellValue(''),
      TextCellValue('Contoh Air Mineral 600ml'),
      TextCellValue(''),
      TextCellValue('Minuman'),
      TextCellValue('Botol'),
      DoubleCellValue(2200),
      DoubleCellValue(3500),
      DoubleCellValue(24),
      DoubleCellValue(5),
      TextCellValue('Barang'),
      TextCellValue(''),
      TextCellValue('600ml'),
      TextCellValue('Contoh tanpa SKU & tanpa Barcode tetap bisa diimpor'),
    ]);

    _appendGuideSheet(excel);

    final encoded = excel.encode();
    return encoded == null ? Uint8List(0) : Uint8List.fromList(encoded);
  }

  /// Membagikan / mengunduh template `.xlsx` kosong + panduan kolom.
  static Future<String> exportProductTemplateExcel() async {
    final bytes = buildProductTemplateExcelBytes();
    if (bytes.isEmpty) return '';

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/Template_Impor_Produk_KasirToko.xlsx');
    await file.writeAsBytes(bytes, flush: true);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Template Impor Produk KasirToko (.xlsx)',
        text: 'Template Excel Impor Massal Produk KasirToko (SKU otomatis jika dikosongkan)',
      ),
    );
    return file.path;
  }

  /// Menghasilkan bytes `.xlsx` katalog produk beserta sheet panduan agar 100% kompatibel untuk ekspor-edit-impor ulang.
  static Uint8List buildProductsExcelBytes(
    List<ProductModel> products, {
    bool includeCostPrice = true,
  }) {
    final excel = Excel.createExcel();
    final sheet = excel['Master Produk'];
    excel.delete('Sheet1');

    sheet.appendRow([for (final h in productExportHeaders) TextCellValue(h)]);
    _styleHeaderRow(sheet, productExportHeaders.length);

    for (final p in products) {
      sheet.appendRow([
        TextCellValue(p.code),
        TextCellValue(p.name),
        TextCellValue(p.barcode),
        TextCellValue(p.category),
        TextCellValue(p.baseUnit),
        DoubleCellValue(includeCostPrice ? p.costPrice : 0.0),
        DoubleCellValue(p.sellingPrice),
        DoubleCellValue(p.isService ? 0.0 : p.stock),
        DoubleCellValue(p.isService ? 0.0 : p.minStockAlert),
        TextCellValue(p.isService ? 'Jasa' : 'Barang'),
        TextCellValue(p.brand),
        TextCellValue(p.model),
        TextCellValue(p.description),
      ]);
    }

    _appendGuideSheet(excel);

    final encoded = excel.encode();
    return encoded == null ? Uint8List(0) : Uint8List.fromList(encoded);
  }

  static Future<String> exportProductsToExcel(
    List<ProductModel> products, {
    bool includeCostPrice = true,
  }) async {
    final bytes = buildProductsExcelBytes(
      products,
      includeCostPrice: includeCostPrice,
    );
    if (bytes.isEmpty) return '';

    final tempDir = await getTemporaryDirectory();
    final file = File(
      '${tempDir.path}/Master_Produk_${DateTime.now().millisecondsSinceEpoch}.xlsx',
    );
    await file.writeAsBytes(bytes, flush: true);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Export Master Produk KasirToko',
        text: 'Export Master Produk KasirToko (${products.length} produk)',
      ),
    );
    return file.path;
  }

  static Future<String> exportTransactionsToExcel(List<TransactionModel> transactions) async {
    final excel = Excel.createExcel();
    final sheet = excel['Laporan Penjualan'];
    excel.delete('Sheet1');

    sheet.appendRow([
      TextCellValue('No. Nota'),
      TextCellValue('Tanggal'),
      TextCellValue('Kasir'),
      TextCellValue('Pelanggan'),
      TextCellValue('Metode Bayar'),
      TextCellValue('Subtotal'),
      TextCellValue('Diskon'),
      TextCellValue('Pajak'),
      TextCellValue('Total Transaksi'),
      TextCellValue('Status'),
    ]);

    for (final t in transactions) {
      sheet.appendRow([
        TextCellValue(t.invoiceNumber),
        TextCellValue(DateHelper.formatFull(t.date)),
        TextCellValue(t.cashierName),
        TextCellValue(t.customerName),
        TextCellValue(t.paymentMethod.toUpperCase()),
        DoubleCellValue(t.subtotal),
        DoubleCellValue(t.discountTotal),
        DoubleCellValue(t.taxAmount),
        DoubleCellValue(t.grandTotal),
        TextCellValue(t.status),
      ]);
    }

    final bytes = excel.encode();
    if (bytes == null) return '';

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/Laporan_Penjualan_${DateTime.now().millisecondsSinceEpoch}.xlsx');
    await file.writeAsBytes(bytes);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        text: 'Export Laporan Penjualan KasirToko',
      ),
    );
    return file.path;
  }
}
