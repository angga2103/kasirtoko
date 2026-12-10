import 'dart:math';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/product_excel_dao.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/product_unit.dart';
import 'package:kasirtoko/models/store_profile.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/products/product_list_screen.dart';
import 'package:kasirtoko/services/excel_service.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/widgets/product_excel_dialogs.dart';

class _TestAuthProvider extends AuthProvider {
  final UserModel _user;

  _TestAuthProvider(this._user);

  @override
  UserModel? get currentUser => _user;

  @override
  List<UserModel> get activeUsers => [_user];

  @override
  bool get isLoggedIn => true;

  @override
  bool hasPermission(String permissionKey) =>
      _user.isOwnerOrAdmin || _user.hasPermission(permissionKey);
}

class _StubSettingsProvider extends SettingsProvider {
  @override
  BusinessType get businessType => BusinessType.general;
}

Uint8List _encodeSheet(
  List<List<CellValue?>> rows, {
  String sheetName = 'Produk',
}) {
  final excel = Excel.createExcel();
  final sheet = excel[sheetName];
  if (sheetName != 'Sheet1') {
    excel.delete('Sheet1');
  }
  for (final r in rows) {
    sheet.appendRow(r);
  }
  return Uint8List.fromList(excel.encode()!);
}

Future<void> _drain(WidgetTester tester, {int steps = 12}) async {
  for (int i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

void main() {
  sqfliteFfiInit();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    databaseFactory = databaseFactoryFfi;
  });

  group('ExcelService Schema Parsing & Template/Export', () {
    test('parses custom sheet without SKU column, banner row above header, IDR strings & EAN-13 numeric barcode', () {
      final bytes = _encodeSheet([
        [TextCellValue('DAFTAR HARGA TOKO SEJAHTERA')],
        [
          TextCellValue('Nama Produk'),
          TextCellValue('Harga Jual'),
          TextCellValue('Barcode'),
          TextCellValue('Harga Modal'),
          TextCellValue('Stok'),
          TextCellValue('Satuan'),
          TextCellValue('Kategori'),
        ],
        [
          TextCellValue('  Indomie   Goreng  '),
          TextCellValue('Rp 3.500'),
          DoubleCellValue(8998866200010.0),
          TextCellValue('2.850,50'),
          IntCellValue(24),
          TextCellValue('Bungkus'),
          TextCellValue('Makanan'),
        ],
        [
          TextCellValue('Jasa Pengiriman'),
          TextCellValue('15,000'),
          TextCellValue(''),
          TextCellValue('0'),
          TextCellValue('99'),
          TextCellValue('Trip'),
          TextCellValue('Layanan'),
        ],
        [null, null, null, null, null, null, null],
      ]);

      final res = ExcelService.parseProductsExcelBytes(bytes, fileName: 'custom.xlsx');
      expect(res.hasFatalError, isFalse);
      expect(res.issues, isEmpty);
      expect(res.blankRowCount, 1);
      expect(res.rows.length, 2);

      final first = res.rows[0];
      expect(first.hasExplicitSku, isFalse);
      expect(first.name, 'Indomie Goreng');
      expect(first.sellingPrice, 3500.0);
      expect(first.barcode, '8998866200010');
      expect(first.costPrice, 2850.5);
      expect(first.stock, 24.0);
      expect(first.baseUnit, 'Bungkus');
      expect(first.category, 'Makanan');

      final second = res.rows[1];
      expect(second.hasExplicitSku, isFalse);
      expect(second.name, 'Jasa Pengiriman');
      expect(second.sellingPrice, 15000.0);
      expect(second.barcode, '');
    });

    test('reports row-level parse errors for scientific barcode, formulas, missing price or missing name', () {
      final bytes = _encodeSheet([
        [
          TextCellValue('Nama Produk'),
          TextCellValue('Barcode'),
          TextCellValue('Harga Jual'),
        ],
        [
          TextCellValue('Valid Tanpa SKU'),
          TextCellValue(''),
          DoubleCellValue(5000),
        ],
        [
          TextCellValue('Barcode Ilmiah'),
          TextCellValue('8.99276E+12'),
          DoubleCellValue(6000),
        ],
        [
          TextCellValue('Harga Rumus'),
          TextCellValue(''),
          FormulaCellValue('=B2*1.2'),
        ],
        [
          TextCellValue('Tanpa Harga'),
          TextCellValue(''),
          null,
        ],
        [
          TextCellValue(''),
          TextCellValue('899111222'),
          DoubleCellValue(7000),
        ],
      ]);

      final res = ExcelService.parseProductsExcelBytes(bytes);
      expect(res.hasFatalError, isFalse);
      expect(res.rows.length, 1);
      expect(res.rows.single.name, 'Valid Tanpa SKU');
      expect(res.issues.length, 4);
      expect(res.issues[0].rowNumber, 3);
      expect(res.issues[1].rowNumber, 4);
      expect(res.issues[2].rowNumber, 5);
      expect(res.issues[3].rowNumber, 6);
    });

    test('template and catalog export generate valid 2-sheet workbooks that round-trip cleanly', () {
      final templateBytes = ExcelService.buildProductTemplateExcelBytes();
      final templateExcel = Excel.decodeBytes(templateBytes);
      expect(templateExcel.tables.containsKey('Template Produk'), isTrue);
      expect(templateExcel.tables.containsKey('Panduan Kolom'), isTrue);

      final parsedTemplate = ExcelService.parseProductsExcelBytes(
        templateBytes,
        fileName: 'template.xlsx',
      );
      expect(parsedTemplate.hasFatalError, isFalse);
      expect(parsedTemplate.sheetName, 'Template Produk');
      expect(parsedTemplate.rows.length, 2);
      expect(parsedTemplate.rows[0].hasExplicitSku, isFalse);
      expect(parsedTemplate.rows[1].hasExplicitSku, isFalse);

      final exportedBytes = ExcelService.buildProductsExcelBytes(
        [
          ProductModel(
            id: 1,
            code: 'PRD-880011',
            name: 'Gula Pasir 1Kg',
            category: 'Sembako',
            barcode: '8990001112223',
            baseUnit: 'Kg',
            costPrice: 13500,
            sellingPrice: 16500,
            stock: 30,
            minStockAlert: 5,
          ),
        ],
        includeCostPrice: false,
      );
      final parsedExport = ExcelService.parseProductsExcelBytes(exportedBytes);
      expect(parsedExport.hasFatalError, isFalse);
      expect(parsedExport.rows.length, 1);
      expect(parsedExport.rows.single.code, 'PRD-880011');
      expect(parsedExport.rows.single.costPrice, 0.0);
      expect(parsedExport.rows.single.sellingPrice, 16500.0);
    });
  });

  group('ProductExcelDao Deduplication, Random SKU & Stock Integrity', () {
    setUp(() async {
      await DatabaseHelper.instance.openTestDatabase();
    });

    tearDown(() async {
      await DatabaseHelper.instance.closeTestDatabase();
    });

    test('bulk import auto-generates unique random SKUs without collisions and records stock movements', () async {
      final initialActive = await DatabaseHelper.instance.getProducts();
      final dao = ProductExcelDao(random: Random(42));
      // Insert 1 archived product & 1 active product to verify zero collision
      final archivedId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'PRD-200001',
          name: 'Produk Terhapus',
          sellingPrice: 5000,
        ),
      );
      await DatabaseHelper.instance.deleteProduct(archivedId);

      await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'PRD-100001',
          name: 'Produk Awal',
          barcode: '8990000000001',
          sellingPrice: 10000,
          stock: 10,
        ),
      );

      final rows = <List<CellValue?>>[
        [
          TextCellValue('Kode SKU (Opsional)'),
          TextCellValue('Nama Produk *'),
          TextCellValue('Harga Jual *'),
          TextCellValue('Stok Awal'),
          TextCellValue('Tipe (Barang/Jasa)'),
        ],
      ];
      for (int i = 1; i <= 120; i++) {
        rows.add([
          TextCellValue(''),
          TextCellValue('Produk Massal $i'),
          DoubleCellValue(2000.0 + i * 100),
          DoubleCellValue(i % 2 == 0 ? 15.0 : 0.0),
          TextCellValue(i == 120 ? 'Jasa' : 'Barang'),
        ]);
      }

      final parsed = ExcelService.parseProductsExcelBytes(
        _encodeSheet(rows, sheetName: 'Master Produk'),
        fileName: 'massal_120.xlsx',
      );
      final summary = await dao.executeImport(parsed);

      expect(summary.insertedCount, 120);
      expect(summary.autoGeneratedSkuCount, 120);
      expect(summary.totalSkipped, 0);

      final active = await DatabaseHelper.instance.getProducts();
      expect(active.length, initialActive.length + 1 + 120);
      final importedSkus = active.map((p) => p.code).toSet();
      expect(importedSkus.length, active.length);
      expect(importedSkus.contains('PRD-200001'), isFalse);

      final serviceItem = active.firstWhere((p) => p.name == 'Produk Massal 120');
      expect(serviceItem.isService, isTrue);
      expect(serviceItem.trackStock, isFalse);
      expect(serviceItem.stock, 0.0);

      final db = await DatabaseHelper.instance.database;
      final importMoves = await db.query(
        'inventory_movements',
        where: "reference_type = 'excel_import'",
      );
      // Rows 2,4,...,118 have stock 15 (59 rows; row 120 is Jasa so stock=0)
      expect(importMoves.length, 59);
      expect(
        importMoves.every((m) => m['movement_type'] == MovementTypes.manualAdjust),
        isTrue,
      );
    });

    test('blocks duplicate Name, Barcode (product/SKU/unit), intra-file duplicates & archived SKU collisions', () async {
      final baseCount = (await DatabaseHelper.instance.getProducts()).length;
      final archivedId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'OLD-SKU-1',
          name: 'Barang Arsip',
          sellingPrice: 1000,
        ),
      );
      await DatabaseHelper.instance.deleteProduct(archivedId);

      await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'PRD-EXISTING',
          name: 'Indomie Goreng',
          barcode: '8998866200010',
          sellingPrice: 3500,
          stock: 20,
          units: [
            ProductUnitModel(
              productId: 0,
              unitName: 'Dus',
              conversionFactor: 40,
              sellingPrice: 132000,
              barcode: '8998866209999',
            ),
          ],
        ),
      );

      final bytes = _encodeSheet([
        [
          TextCellValue('Kode SKU'),
          TextCellValue('Nama Produk'),
          TextCellValue('Barcode'),
          TextCellValue('Harga Jual'),
          TextCellValue('Stok'),
        ],
        // Baris 2: Duplikat nama (spasi & huruf besar berbeda) terhadap DB
        [
          TextCellValue(''),
          TextCellValue('  indomie   GORENG '),
          TextCellValue(''),
          DoubleCellValue(4000),
          DoubleCellValue(10),
        ],
        // Baris 3: Nama beda tapi barcode sama dg DB product
        [
          TextCellValue(''),
          TextCellValue('Mie Instan Spesial'),
          DoubleCellValue(8998866200010.0),
          DoubleCellValue(4000),
          DoubleCellValue(10),
        ],
        // Baris 4: Nama beda tapi barcode sama dg DB unit barcode (Dus)
        [
          TextCellValue(''),
          TextCellValue('Mie Dus Lain'),
          TextCellValue('8998866209999'),
          DoubleCellValue(130000),
          DoubleCellValue(2),
        ],
        // Baris 5: Nama beda tapi pakai SKU produk terhapus -> skipConflict aman
        [
          TextCellValue('OLD-SKU-1'),
          TextCellValue('Barang Pakai SKU Lama'),
          TextCellValue(''),
          DoubleCellValue(9000),
          DoubleCellValue(5),
        ],
        // Baris 6: Produk baru valid #1 tanpa SKU -> HARUS MASUK
        [
          TextCellValue(''),
          TextCellValue('Teh Botol 450ml'),
          TextCellValue('8996001300012'),
          DoubleCellValue(5000),
          DoubleCellValue(12),
        ],
        // Baris 7: Duplikat Nama dalam file yg sama dg Baris 6 -> HARUS DITOLAK
        [
          TextCellValue(''),
          TextCellValue('teh  botol   450ml'),
          TextCellValue('8996001300099'),
          DoubleCellValue(5500),
          DoubleCellValue(8),
        ],
        // Baris 8: Duplikat Barcode dalam file yg sama dg Baris 6 -> HARUS DITOLAK
        [
          TextCellValue(''),
          TextCellValue('Minuman Teh Lain'),
          TextCellValue('8996001300012'),
          DoubleCellValue(5500),
          DoubleCellValue(8),
        ],
      ]);

      final parsed = ExcelService.parseProductsExcelBytes(bytes, fileName: 'dedup.xlsx');
      final dao = ProductExcelDao();
      final summary = await dao.executeImport(parsed);

      expect(summary.insertedCount, 1);
      expect(summary.autoGeneratedSkuCount, 1);
      expect(summary.skippedDuplicateDbCount, 3);
      expect(summary.conflictCount, 1);
      expect(summary.skippedDuplicateFileCount, 2);

      final active = await DatabaseHelper.instance.getProducts();
      expect(active.length, baseCount + 2);
      final indomie = active.firstWhere((p) => p.name == 'Indomie Goreng');
      expect(indomie.stock, 20.0); // Stok lama TIDAK menumpuk!
      expect(indomie.sellingPrice, 3500.0);

      final teh = active.firstWhere((p) => p.name == 'Teh Botol 450ml');
      expect(teh.code.startsWith('PRD-'), isTrue);
      expect(teh.stock, 12.0);
    });

    test('round-trip export -> re-import skips duplicates by default and updates price without stacking stock in update mode', () async {
      final p1Id = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-A1',
          name: 'Kopi Hitam Sachet',
          category: 'Minuman',
          barcode: '8991000001',
          baseUnit: 'Sachet',
          costPrice: 1200,
          sellingPrice: 2000,
          stock: 50,
          minStockAlert: 10,
        ),
      );
      await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-B2',
          name: 'Gula Jawa 500g',
          category: 'Sembako',
          barcode: '8991000002',
          baseUnit: 'Pcs',
          costPrice: 8000,
          sellingPrice: 11000,
          stock: 15,
          minStockAlert: 5,
        ),
      );

      final dao = ProductExcelDao();

      // 1. Export & re-import langsung (skipDuplicates) -> 0 baru, 0 double, stok utuh
      final initialList = await DatabaseHelper.instance.getProducts();
      final exportedBytes = ExcelService.buildProductsExcelBytes(initialList);
      final reimportSame = ExcelService.parseProductsExcelBytes(exportedBytes);
      final skipSummary = await dao.executeImport(
        reimportSame,
        mode: ExcelImportConflictMode.skipDuplicates,
      );
      expect(skipSummary.insertedCount, 0);
      expect(skipSummary.skippedDuplicateDbCount, initialList.length);

      // 2. Uji konflik lintas produk (Nama = Kopi Hitam, Barcode = milik Gula Jawa) -> selalu ditolak!
      final crossConflictParsed = ExcelService.parseProductsExcelBytes(
        _encodeSheet([
          [TextCellValue('Nama Produk'), TextCellValue('Barcode'), TextCellValue('Harga Jual')],
          [TextCellValue('Kopi Hitam Sachet'), TextCellValue('8991000002'), DoubleCellValue(2500)],
        ]),
      );
      final conflictSummary = await dao.executeImport(
        crossConflictParsed,
        mode: ExcelImportConflictMode.updateExistingInfo,
      );
      expect(conflictSummary.updatedCount, 0);
      expect(conflictSummary.conflictCount, 1);

      // 3. Edit harga memakai file minimal 2 kolom (Nama + Harga Jual, tanpa SKU & tanpa mengubah stok/kategori)
      final priceOnlyParsed = ExcelService.parseProductsExcelBytes(
        _encodeSheet([
          [TextCellValue('Nama Produk'), TextCellValue('Harga Jual'), TextCellValue('Stok')],
          [TextCellValue('Kopi Hitam Sachet'), DoubleCellValue(2500), DoubleCellValue(999)],
          [TextCellValue('Produk Baru Sekaligus'), DoubleCellValue(7500), DoubleCellValue(8)],
        ]),
      );
      final updateSummary = await dao.executeImport(
        priceOnlyParsed,
        mode: ExcelImportConflictMode.updateExistingInfo,
      );
      expect(updateSummary.updatedCount, 1);
      expect(updateSummary.insertedCount, 1);

      final after = await DatabaseHelper.instance.getProducts();
      expect(after.length, initialList.length + 1);
      final kopi = after.firstWhere((p) => p.id == p1Id);
      expect(kopi.code, 'SKU-A1'); // SKU asli dipertahankan
      expect(kopi.sellingPrice, 2500.0); // Harga terupdate
      expect(kopi.stock, 50.0); // Stok TIDAK tertumpuk atau tertimpa 999!
      expect(kopi.category, 'Minuman'); // Kategori dipertahankan
      expect(kopi.costPrice, 1200.0); // Harga modal tidak terhapus jadi 0
    });
  });

  group('Excel Import Preview & ProductListScreen Widget Tests (320x640 @ 1.5x)', () {
    testWidgets('ProductListScreen shows template/import actions in empty state & popup menu without overflow', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
        final db = await DatabaseHelper.instance.database;
        await db.update('products', {'is_active': 0});
      });
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
      });

      final owner = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);
      final auth = _TestAuthProvider(owner);
      final prodProv = ProductProvider();
      final settingsProv = _StubSettingsProvider();
      await tester.runAsync(() => prodProv.loadProducts());

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: ProductListScreen()),
          ),
        ),
      );
      await _drain(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Unduh Template Excel'), findsOneWidget);
      expect(find.text('Impor dari Excel'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Unduh Template Excel (.xlsx)'), findsOneWidget);
      expect(find.text('Impor Massal Excel (.xlsx)'), findsOneWidget);
      expect(find.text('Ekspor Katalog ke Excel (.xlsx)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ProductExcelImportPreviewDialog renders cleanly and commits anti-duplicate import at 320x640 @ 1.5x', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
        final db = await DatabaseHelper.instance.database;
        await db.update('products', {'is_active': 0});
      });
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
      });

      await tester.runAsync(
        () => DatabaseHelper.instance.insertProduct(
          ProductModel(
            code: 'PRD-EXIST',
            name: 'Produk Sudah Ada',
            barcode: '8990001234567',
            sellingPrice: 10000,
            stock: 5,
          ),
        ),
      );

      final owner = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);
      final auth = _TestAuthProvider(owner);
      final prodProv = ProductProvider();
      await tester.runAsync(() => prodProv.loadProducts());

      final baseCount = prodProv.allProducts.length;
      final bytes = _encodeSheet([
        [TextCellValue('Nama Produk'), TextCellValue('Barcode'), TextCellValue('Harga Jual'), TextCellValue('Stok')],
        [TextCellValue('Produk Sudah Ada'), TextCellValue(''), DoubleCellValue(12000), DoubleCellValue(50)],
        [TextCellValue('Produk Baru UI'), TextCellValue(''), DoubleCellValue(8500), DoubleCellValue(10)],
        [TextCellValue('produk baru ui'), TextCellValue(''), DoubleCellValue(9000), DoubleCellValue(10)],
      ]);
      final parseResult = ExcelService.parseProductsExcelBytes(bytes, fileName: 'uji_ui.xlsx');

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      ProductExcelImportSummary? dialogSummary;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      dialogSummary = await showProductExcelImportPreviewDialog(
                        context,
                        parseResult: parseResult,
                        productProvider: prodProv,
                        authProvider: auth,
                      );
                    },
                    child: const Text('Buka Preview'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Preview'));
      await _drain(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Preview Impor Produk Excel'), findsOneWidget);
      expect(find.text('Baru: 1'), findsOneWidget);
      expect(find.text('Duplikat/Konflik: 2'), findsOneWidget);
      expect(find.text('Impor 1 Produk'), findsOneWidget);

      await tester.tap(find.text('Impor 1 Produk'));
      await _drain(tester);
      expect(tester.takeException(), isNull);
      expect(dialogSummary, isNotNull);
      expect(dialogSummary!.insertedCount, 1);
      expect(dialogSummary!.autoGeneratedSkuCount, 1);
      expect(dialogSummary!.skippedDuplicateDbCount, 1);
      expect(dialogSummary!.skippedDuplicateFileCount, 1);
      expect(prodProv.allProducts.length, baseCount + 1);
    });
  });
}
