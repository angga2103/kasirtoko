import 'package:flutter/foundation.dart';
import '../database/db_helper.dart';
import '../database/product_excel_dao.dart';
import '../models/product.dart';
import '../models/store_profile.dart';
import '../models/user.dart';
import '../services/excel_service.dart';

class ProductProvider extends ChangeNotifier {
  List<ProductModel> _allProducts = [];
  List<ProductModel> _products = [];
  List<Map<String, dynamic>> _expiringBatches = [];
  String _selectedCategory = 'Semua';
  String _searchQuery = '';
  bool _isLoading = false;

  List<ProductModel> get allProducts => _allProducts;
  List<ProductModel> get products => _products;
  List<Map<String, dynamic>> get expiringBatches => _expiringBatches;
  String get selectedCategory => _selectedCategory;
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;

  List<String> categoriesForBusiness(BusinessType type) {
    final set = <String>{...type.defaultCategories};
    for (final p in _allProducts) {
      if (p.category.isNotEmpty) set.add(p.category);
    }
    return set.toList();
  }

  List<String> get categories => categoriesForBusiness(BusinessType.general);

  int get lowStockCount => _allProducts.where((p) => p.isLowStock).length;
  int get expiringCount => _expiringBatches.length;

  ProductModel? findById(int id) {
    for (final p in _allProducts) {
      if (p.id == id) return p;
    }
    for (final p in _products) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> loadProducts({String? query, String? category}) async {
    _isLoading = true;
    notifyListeners();

    if (query != null) _searchQuery = query;
    if (category != null) _selectedCategory = category;

    _allProducts = await DatabaseHelper.instance.getProducts();
    _products = await DatabaseHelper.instance.getProducts(
      query: _searchQuery,
      category: _selectedCategory,
    );
    _expiringBatches = await DatabaseHelper.instance.getExpiringBatches();

    _isLoading = false;
    notifyListeners();
  }

  Future<ProductScanMatch?> findProductByBarcode(String barcode) async {
    return await DatabaseHelper.instance.findProductAndUnitByBarcode(barcode);
  }

  Future<BarcodeConflictResult?> checkBarcodeConflict(
    String barcode, {
    int? excludeProductId,
  }) async {
    return await DatabaseHelper.instance.findBarcodeConflict(
      barcode,
      excludeProductId: excludeProductId,
    );
  }

  Future<void> saveProduct(
    ProductModel product, {
    int userId = 1,
    String userName = 'Admin',
  }) async {
    if (product.id == null) {
      await DatabaseHelper.instance.insertProduct(product);
    } else {
      await DatabaseHelper.instance.updateProduct(
        product,
        userId: userId,
        userName: userName,
      );
    }
    await loadProducts();
  }

  Future<void> recordStockOut({
    required int productId,
    required String reasonCategory,
    required double qty,
    required String note,
    bool moveToDamagedBucket = false,
    int userId = 1,
    String userName = 'Admin',
    String userRole = '',
  }) async {
    await DatabaseHelper.instance.recordProductStockOut(
      productId: productId,
      reasonCategory: reasonCategory,
      qty: qty,
      note: note,
      moveToDamagedBucket: moveToDamagedBucket,
      userId: userId,
      userName: userName,
      userRole: userRole,
    );
    await loadProducts();
  }

  Future<void> deleteProduct(int id) async {
    await DatabaseHelper.instance.deleteProduct(id);
    await loadProducts();
  }

  Future<ExcelImportPreview> previewExcelImport(
    ProductExcelParseResult parsed, {
    ExcelImportConflictMode mode = ExcelImportConflictMode.skipDuplicates,
  }) {
    return ProductExcelDao().previewImport(parsed, mode: mode);
  }

  Future<ProductExcelImportSummary> executeExcelImport(
    ProductExcelParseResult parsed, {
    ExcelImportConflictMode mode = ExcelImportConflictMode.skipDuplicates,
    bool preserveExistingCostOnUpdate = false,
    int userId = 1,
    String userName = 'Admin',
    String userRole = AppRoles.admin,
  }) async {
    final summary = await ProductExcelDao().executeImport(
      parsed,
      mode: mode,
      preserveExistingCostOnUpdate: preserveExistingCostOnUpdate,
      userId: userId,
      userName: userName,
      userRole: userRole,
    );
    await loadProducts();
    return summary;
  }

  Future<int> importProducts(List<ProductModel> list) async {
    if (list.isEmpty) return 0;
    final rows = <ParsedProductExcelRow>[];
    for (int i = 0; i < list.length; i++) {
      final p = list[i];
      rows.add(
        ParsedProductExcelRow(
          rowNumber: i + 2,
          code: p.code.trim(),
          name: ExcelService.normalizeDisplayText(p.name),
          barcode: p.barcode.trim(),
          category: p.category.trim().isEmpty ? 'Umum' : p.category.trim(),
          baseUnit: p.baseUnit.trim().isEmpty ? 'Pcs' : p.baseUnit.trim(),
          costPrice: p.costPrice,
          sellingPrice: p.sellingPrice,
          stock: p.isService ? 0.0 : p.stock,
          minStockAlert: p.isService ? 0.0 : p.minStockAlert,
          isService: p.isService,
          brand: p.brand,
          model: p.model,
          description: p.description,
        ),
      );
    }
    final summary = await executeExcelImport(
      ProductExcelParseResult(
        fileName: 'import_list.xlsx',
        sheetName: 'Master Produk',
        rows: rows,
        recognizedColumns: const [
          'sku',
          'name',
          'barcode',
          'category',
          'baseUnit',
          'costPrice',
          'sellingPrice',
          'stock',
          'minStockAlert',
          'type',
        ],
      ),
      mode: ExcelImportConflictMode.skipDuplicates,
    );
    return summary.insertedCount;
  }
}
