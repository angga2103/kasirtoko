import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../database/cashier_accountability_dao.dart';
import '../../database/db_helper.dart';
import '../../database/multi_device_dao.dart';
import '../../models/cashier_accountability.dart';
import '../../models/cash_register.dart';
import '../../models/paired_terminal.dart';
import '../../models/print_job.dart';
import '../../models/product.dart';
import '../../models/product_unit.dart';
import '../../models/promo.dart';
import '../../models/receipt_config.dart';
import '../../models/transaction.dart';
import '../../models/transaction_item.dart';
import '../../models/user.dart';
import '../promo_engine.dart';

class CheckoutDomainException implements Exception {
  final int httpStatus;
  final String errorCode;
  final String message;
  final Map<String, dynamic> details;

  const CheckoutDomainException({
    required this.httpStatus,
    required this.errorCode,
    required this.message,
    this.details = const {},
  });

  @override
  String toString() => '$errorCode: $message';
}

class AuthoritativeCheckoutResult {
  final TransactionModel transaction;
  final bool idempotentReplay;
  final PrintJobModel? printJob;

  const AuthoritativeCheckoutResult({
    required this.transaction,
    required this.idempotentReplay,
    this.printJob,
  });
}

class AuthoritativeCheckoutService {
  final DatabaseHelper _dbHelper;
  final MultiDeviceDao _dao;

  /// Serializes asynchronous checkout orchestration so concurrent requests from N
  /// terminals never race pricing, stock, credit balance, or invoice generation.
  Future<void> _mutexChain = Future<void>.value();

  AuthoritativeCheckoutService({
    DatabaseHelper? dbHelper,
    MultiDeviceDao? dao,
  })  : _dbHelper = dbHelper ?? DatabaseHelper.instance,
        _dao = dao ?? MultiDeviceDao(dbHelper: dbHelper);

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _mutexChain;
    final completer = Completer<void>();
    _mutexChain = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
  }

  Future<AuthoritativeCheckoutResult> executeStaffCheckout({
    required PairedTerminalModel terminal,
    required UserModel cashier,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
  }) {
    return _synchronized(() => _executeLocked(
          terminal: terminal,
          cashier: cashier,
          idempotencyKey: idempotencyKey,
          payload: payload,
        ));
  }

  Future<AuthoritativeCheckoutResult> _executeLocked({
    required PairedTerminalModel terminal,
    required UserModel cashier,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
  }) async {
    final cleanIdem = idempotencyKey.trim();
    if (cleanIdem.isEmpty) {
      throw const CheckoutDomainException(
        httpStatus: 400,
        errorCode: 'VALIDATION_ERROR',
        message: 'Header X-Idempotency-Key wajib disertakan untuk transaksi.',
      );
    }

    // 1. Idempotency replay guard
    final existingTrx = await _dao.getTransactionByIdempotencyKey(cleanIdem);
    if (existingTrx != null) {
      final existingJob = await _findAutoPrintJobForKey(cleanIdem);
      return AuthoritativeCheckoutResult(
        transaction: existingTrx,
        idempotentReplay: true,
        printJob: existingJob,
      );
    }

    final rawItems = payload['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      throw const CheckoutDomainException(
        httpStatus: 400,
        errorCode: 'VALIDATION_ERROR',
        message: 'Keranjang belanja kosong.',
      );
    }

    // 2. Shift, Cash Register & Personal Accountability validation
    final requestedShiftId = (payload['shift_id'] as num?)?.toInt();
    final requestedRegId = (payload['cash_register_id'] as num?)?.toInt();
    final requestedAcctId = (payload['accountability_session_id'] as num?)?.toInt();
    final acctDao = CashierAccountabilityDao(dbHelper: _dbHelper);
    CashierAccountabilitySessionModel? openAcct;
    if (cashier.id != null) {
      openAcct = await acctDao.getOpenSessionForCashier(cashier.id!);
      if (requestedAcctId != null &&
          (openAcct == null || openAcct.id != requestedAcctId)) {
        final localDb = await _dbHelper.database;
        final r = await localDb.query(
          'cashier_accountability_sessions',
          where: 'id = ?',
          whereArgs: [requestedAcctId],
          limit: 1,
        );
        if (r.isEmpty) {
          throw CheckoutDomainException(
            httpStatus: 409,
            errorCode: 'ACCOUNTABILITY_SESSION_INVALID',
            message: 'Sesi kasir #$requestedAcctId tidak ditemukan.',
          );
        }
        final cand = CashierAccountabilitySessionModel.fromMap(r.first);
        if (cand.cashierId != cashier.id || !cand.isOpen) {
          throw CheckoutDomainException(
            httpStatus: 409,
            errorCode: 'ACCOUNTABILITY_SESSION_INVALID',
            message: 'Sesi kasir #${cand.sessionCode} bukan milik Anda atau sudah ditutup.',
          );
        }
        openAcct = cand;
      }
    }

    CashRegisterModel? authorizedReg;
    try {
      authorizedReg = await _dbHelper.resolveAuthorizedCashRegister(
        cashierId: cashier.id!,
        terminalId: terminal.terminalId,
        requestedRegisterId: requestedRegId,
      );
    } catch (e) {
      if (openAcct == null) {
        throw CheckoutDomainException(
          httpStatus: 409,
          errorCode: 'REGISTER_UNAUTHORIZED',
          message: e.toString().replaceFirst('Bad state: ', ''),
        );
      }
    }

    final activeShift = authorizedReg != null
        ? await _dbHelper.getCurrentOpenShift(
            cashierId: cashier.id,
            terminalId: terminal.terminalId,
            cashRegisterId: authorizedReg.id,
          )
        : null;

    int? effectiveShiftId;
    if (activeShift != null && activeShift.isOpen) {
      final isIndividualBlocked =
          activeShift.drawerMode == DrawerMode.individualDrawer &&
          activeShift.cashierId != cashier.id;
      if (requestedShiftId != null && requestedShiftId != activeShift.id) {
        throw CheckoutDomainException(
          httpStatus: 409,
          errorCode: 'SHIFT_CONFLICT',
          message: 'Shift aktif saat ini adalah #${activeShift.id}, bukan #$requestedShiftId.',
        );
      }
      if (isIndividualBlocked) {
        if (openAcct != null && openAcct.shiftId == null && requestedShiftId == null) {
          // Independent accountability session without physical drawer conflict
          effectiveShiftId = null;
        } else {
          throw const CheckoutDomainException(
            httpStatus: 409,
            errorCode: 'SHIFT_CONFLICT',
            message: 'Mode INDIVIDUAL_DRAWER: kasir wajib bertransaksi pada shift pribadinya sendiri.',
          );
        }
      } else {
        effectiveShiftId = activeShift.id;
      }
    } else if (openAcct != null && openAcct.isOpen) {
      effectiveShiftId = null;
    } else {
      throw const CheckoutDomainException(
        httpStatus: 409,
        errorCode: 'SHIFT_CLOSED',
        message: 'Shift pada laci kas yang ditugaskan belum dibuka.',
      );
    }

    // 3. Discounts permission verification
    final manualDiscount = ((payload['manual_discount'] as num?)?.toDouble() ?? 0.0).clamp(0.0, double.infinity);
    var hasItemDiscount = false;
    for (final raw in rawItems) {
      final m = Map<String, dynamic>.from(raw as Map);
      if (((m['item_discount'] as num?)?.toDouble() ?? 0.0) > 0.0) {
        hasItemDiscount = true;
        break;
      }
    }
    if ((manualDiscount > 0 || hasItemDiscount) &&
        !cashier.hasPermission(AppPermissions.applyDiscount)) {
      throw const CheckoutDomainException(
        httpStatus: 403,
        errorCode: 'PERMISSION_DENIED',
        message: 'Akun Anda tidak memiliki izin memberikan diskon manual.',
      );
    }

    // 4. Authoritative line items, units, tiered pricing & stock resolution
    final db = await _dbHelper.database;
    final resolvedItems = <TransactionItemModel>[];
    final requestedQtyPerProduct = <int, double>{};
    final categoryByProductId = <int, String>{};
    final availableStockByProductId = <int, double>{};

    for (final raw in rawItems) {
      if (raw is! Map) {
        throw const CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message: 'Format item transaksi tidak valid.',
        );
      }
      final m = Map<String, dynamic>.from(raw);
      if (m['is_promo_bonus'] == true) {
        // Ignore any client-injected bonus item: Admin PromoEngine is sole authority
        continue;
      }
      final productId = (m['product_id'] as num?)?.toInt();
      final qty = (m['qty'] as num?)?.toDouble() ?? 0.0;
      final unitNameReq = (m['unit_name'] ?? '').toString().trim();
      final itemDiscount = ((m['item_discount'] as num?)?.toDouble() ?? 0.0).clamp(0.0, double.infinity);

      if (productId == null || qty <= 0) {
        throw const CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message: 'Produk ID dan qty (> 0) wajib valid.',
        );
      }

      final pRows = await db.query(
        'products',
        where: 'id = ? AND is_active = 1',
        whereArgs: [productId],
        limit: 1,
      );
      if (pRows.isEmpty) {
        throw CheckoutDomainException(
          httpStatus: 409,
          errorCode: 'PRICE_OR_PROMO_CHANGED',
          message: 'Produk ID #$productId tidak ditemukan atau sudah dinonaktifkan Admin.',
        );
      }
      final ProductModel product = await _dbHelper.hydrateProductTxn(db, pRows.first);
      categoryByProductId[product.id!] = product.category;
      if (product.managesStock) {
        availableStockByProductId[product.id!] = product.stock;
      }

      String finalUnitName = product.baseUnit;
      double conversion = 1.0;
      double unitPrice = product.tieredPrices.isNotEmpty
          ? product.getPriceForQty(qty)
          : product.sellingPrice;

      if (unitNameReq.isNotEmpty && unitNameReq != product.baseUnit) {
        ProductUnitModel? matchedUnit;
        for (final u in product.units) {
          if (u.unitName.toLowerCase() == unitNameReq.toLowerCase()) {
            matchedUnit = u;
            break;
          }
        }
        if (matchedUnit == null) {
          throw CheckoutDomainException(
            httpStatus: 409,
            errorCode: 'PRICE_OR_PROMO_CHANGED',
            message: 'Satuan "$unitNameReq" pada "${product.name}" telah berubah di Admin.',
          );
        }
        finalUnitName = matchedUnit.unitName;
        conversion = matchedUnit.conversionFactor;
        unitPrice = matchedUnit.sellingPrice;
      }

      final grossLine = qty * unitPrice;
      if (itemDiscount > grossLine + 0.01) {
        throw CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message: 'Diskon item "${product.name}" melebihi subtotal item.',
        );
      }
      final netLine = (grossLine - itemDiscount).clamp(0.0, double.infinity);
      final baseDeduct = product.isService ? 0.0 : qty * conversion;

      if (product.managesStock) {
        requestedQtyPerProduct[product.id!] =
            (requestedQtyPerProduct[product.id!] ?? 0.0) + baseDeduct;
        if (requestedQtyPerProduct[product.id!]! > product.stock + 0.0001) {
          throw CheckoutDomainException(
            httpStatus: 409,
            errorCode: 'INSUFFICIENT_STOCK',
            message:
                'Stok "${product.name}" tidak mencukupi (tersedia ${product.stock}, diminta ${requestedQtyPerProduct[product.id!]}).',
            details: {
              'product_id': product.id,
              'available_stock': product.stock,
              'requested_qty': requestedQtyPerProduct[product.id!],
            },
          );
        }
      }

      resolvedItems.add(
        TransactionItemModel(
          productId: product.id!,
          productCode: product.code,
          productName: product.name,
          unitName: finalUnitName,
          conversionFactor: conversion,
          qty: qty,
          unitPrice: unitPrice,
          discount: itemDiscount,
          subtotal: netLine,
          costPrice: product.costPrice, // Stored safely on Admin DB ONLY; stripped from LAN response!
          isService: product.isService,
        ),
      );
    }

    if (resolvedItems.isEmpty) {
      throw const CheckoutDomainException(
        httpStatus: 400,
        errorCode: 'VALIDATION_ERROR',
        message: 'Minimal 1 item berbayar wajib ada dalam keranjang transaksi.',
      );
    }

    final subtotal = resolvedItems.fold<double>(0.0, (s, e) => s + e.subtotal);

    // 5. Authoritative Promo Engine Evaluation (auto-apply + optional explicit selection + quota)
    final allActivePromos = await _dbHelper.getActivePromos();
    final promoId = (payload['promo_id'] as num?)?.toInt();
    final promoOptOut = payload['promo_opt_out'] == true;
    PromoModel? manualPromo;
    if (promoId != null && !promoOptOut) {
      for (final p in allActivePromos) {
        if (p.id == promoId && p.isRunning) {
          manualPromo = p;
          break;
        }
      }
      if (manualPromo == null) {
        throw const CheckoutDomainException(
          httpStatus: 409,
          errorCode: 'PRICE_OR_PROMO_CHANGED',
          message: 'Promo yang dipilih sudah tidak aktif, berakhir, atau kuota habis.',
        );
      }
    }

    final promoResult = PromoEngine.evaluate(
      cartItems: resolvedItems,
      availablePromos: allActivePromos,
      categoryByProductId: categoryByProductId,
      availableStockByProductId: availableStockByProductId,
      manualPromo: manualPromo,
      promoOptOut: promoOptOut,
    );
    final double promoDiscount = promoResult.totalCartDiscount;
    final double promoFreeValue = promoResult.totalFreeGoodsValue;
    final allFinalItems = <TransactionItemModel>[
      ...resolvedItems,
      ...promoResult.bonusItems,
    ];

    final combinedDiscount = (manualDiscount + promoDiscount).clamp(0.0, subtotal);
    final discountedSubtotal = (subtotal - combinedDiscount).clamp(0.0, subtotal);

    // 6. Tax & Store Settings
    final settings = await _dbHelper.getAllSettings();
    final taxEnabled = (settings['tax_enabled'] ?? '0') == '1';
    final taxRate = double.tryParse(settings['tax_rate'] ?? '0') ?? 0.0;
    final taxAmount = (taxEnabled && taxRate > 0) ? discountedSubtotal * (taxRate / 100.0) : 0.0;
    final grandTotal = discountedSubtotal + taxAmount;

    final expectedGrandTotal = (payload['expected_grand_total'] as num?)?.toDouble();
    if (expectedGrandTotal != null && (expectedGrandTotal - grandTotal).abs() > 1.0) {
      throw CheckoutDomainException(
        httpStatus: 409,
        errorCode: 'PRICE_OR_PROMO_CHANGED',
        message:
            'Total server berubah (Server Rp ${grandTotal.toStringAsFixed(0)} vs Terminal Rp ${expectedGrandTotal.toStringAsFixed(0)}). Sinkronkan katalog terlebih dahulu.',
        details: {
          'server_grand_total': grandTotal,
          'expected_grand_total': expectedGrandTotal,
          'server_subtotal': subtotal,
          'server_discount_total': combinedDiscount,
          'server_tax_amount': taxAmount,
        },
      );
    }

    // 7. Customer & Payment validation
    final customerId = (payload['customer_id'] as num?)?.toInt();
    String customerName = (payload['customer_name'] ?? 'Pelanggan Umum').toString().trim();
    String customerPhone = (payload['customer_phone'] ?? '').toString().trim();
    if (customerName.isEmpty) customerName = 'Pelanggan Umum';

    final requestedMethod = (payload['payment_method'] ?? 'tunai').toString().trim().toLowerCase();
    const allowedMethods = {'tunai', 'qris', 'transfer', 'kasbon', 'saldo_kredit', 'campuran'};
    if (!allowedMethods.contains(requestedMethod)) {
      throw const CheckoutDomainException(
        httpStatus: 400,
        errorCode: 'VALIDATION_ERROR',
        message: 'Metode pembayaran tidak valid.',
      );
    }

    final creditUsed = ((payload['credit_used'] as num?)?.toDouble() ?? 0.0).clamp(0.0, grandTotal);
    final netDue = (grandTotal - creditUsed).clamp(0.0, grandTotal);
    final effectiveMethod = netDue <= 0.01 && creditUsed > 0 ? 'saldo_kredit' : requestedMethod;
    final rawAmountPaid = (payload['amount_paid'] as num?)?.toDouble() ?? 0.0;

    double cashAmount = 0.0;
    double qrisAmount = 0.0;
    double transferAmount = 0.0;
    double kasbonAmount = 0.0;
    final breakdownRefs = <String, String>{};

    if (effectiveMethod == 'campuran') {
      cashAmount = (payload['cash_amount'] as num?)?.toDouble() ?? 0.0;
      qrisAmount = (payload['qris_amount'] as num?)?.toDouble() ?? 0.0;
      transferAmount = (payload['transfer_amount'] as num?)?.toDouble() ?? 0.0;
      kasbonAmount = (payload['kasbon_amount'] as num?)?.toDouble() ?? 0.0;

      final rawList = payload['payment_breakdown'];
      if (rawList is List && rawList.isNotEmpty) {
        double listCash = 0, listQris = 0, listTransfer = 0, listKasbon = 0;
        for (final entry in rawList) {
          if (entry is! Map) continue;
          final m = (entry['method'] ?? '').toString().trim().toLowerCase();
          final amt = (entry['amount'] as num?)?.toDouble() ?? 0.0;
          final ref = (entry['reference_no'] ?? '').toString().trim();
          if (amt < 0) {
            throw const CheckoutDomainException(
              httpStatus: 400,
              errorCode: 'VALIDATION_ERROR',
              message: 'Nominal komponen pembayaran campuran tidak boleh negatif.',
            );
          }
          if (ref.isNotEmpty && m.isNotEmpty) breakdownRefs[m] = ref;
          switch (m) {
            case 'tunai':
              listCash += amt;
              break;
            case 'qris':
              listQris += amt;
              break;
            case 'transfer':
              listTransfer += amt;
              break;
            case 'kasbon':
              listKasbon += amt;
              break;
          }
        }
        if (cashAmount == 0 && qrisAmount == 0 && transferAmount == 0 && kasbonAmount == 0) {
          cashAmount = listCash;
          qrisAmount = listQris;
          transferAmount = listTransfer;
          kasbonAmount = listKasbon;
        }
      }

      if (cashAmount < 0 || qrisAmount < 0 || transferAmount < 0 || kasbonAmount < 0) {
        throw const CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message: 'Komponen pembayaran campuran tidak boleh negatif.',
        );
      }
      final splitSum = cashAmount + qrisAmount + transferAmount + kasbonAmount;
      if ((splitSum - netDue).abs() > 1.0) {
        throw CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message:
              'Total rincian pembayaran campuran (Rp ${splitSum.toStringAsFixed(0)}) harus sama dengan sisa tagihan (Rp ${netDue.toStringAsFixed(0)}).',
        );
      }
      if (cashAmount > 0.001 && rawAmountPaid + 0.01 < cashAmount) {
        throw CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message:
              'Uang tunai diterima (Rp ${rawAmountPaid.toStringAsFixed(0)}) kurang dari porsi tunai (Rp ${cashAmount.toStringAsFixed(0)}).',
        );
      }
    } else {
      if (effectiveMethod == 'tunai' && rawAmountPaid + 0.01 < netDue) {
        throw CheckoutDomainException(
          httpStatus: 400,
          errorCode: 'VALIDATION_ERROR',
          message:
              'Nominal uang tunai kurang (Tagihan Rp ${netDue.toStringAsFixed(0)}, Dibayar Rp ${rawAmountPaid.toStringAsFixed(0)}).',
        );
      }
      if (effectiveMethod == 'tunai') cashAmount = netDue;
      if (effectiveMethod == 'qris') qrisAmount = netDue;
      if (effectiveMethod == 'transfer') transferAmount = netDue;
      if (effectiveMethod == 'kasbon') kasbonAmount = netDue;
    }

    final bool hasKasbonPart = effectiveMethod == 'kasbon' || kasbonAmount > 0.001;
    if ((hasKasbonPart || effectiveMethod == 'saldo_kredit' || creditUsed > 0) &&
        (customerId == null || customerName.toLowerCase() == 'pelanggan umum')) {
      throw const CheckoutDomainException(
        httpStatus: 409,
        errorCode: 'INVALID_CUSTOMER_RULE',
        message: 'Pelanggan Umum tidak dapat menggunakan Kasbon atau Saldo Kredit. Pilih pelanggan terdaftar.',
      );
    }
    if (creditUsed > 0 && customerId != null) {
      final bal = await _dbHelper.getCustomerCreditBalance(customerId);
      if (bal + 0.01 < creditUsed) {
        throw CheckoutDomainException(
          httpStatus: 409,
          errorCode: 'INSUFFICIENT_CREDIT',
          message:
              'Saldo kredit tidak mencukupi (Tersedia Rp ${bal.toStringAsFixed(0)}, Diminta Rp ${creditUsed.toStringAsFixed(0)}).',
        );
      }
    }

    final double finalPaid = effectiveMethod == 'campuran'
        ? (rawAmountPaid >= cashAmount ? rawAmountPaid : cashAmount)
        : ((effectiveMethod == 'tunai' || effectiveMethod == 'kasbon') ? rawAmountPaid : netDue);
    final double finalChange = effectiveMethod == 'campuran'
        ? (cashAmount > 0.001 ? (finalPaid - cashAmount).clamp(0.0, double.infinity) : 0.0)
        : (effectiveMethod == 'tunai' ? (finalPaid - netDue).clamp(0.0, double.infinity) : 0.0);

    final breakdownList = <Map<String, dynamic>>[];
    if (creditUsed > 0.001) {
      breakdownList.add({'method': 'saldo_kredit', 'amount': creditUsed});
    }
    if (cashAmount > 0.001) {
      breakdownList.add({
        'method': 'tunai',
        'amount': cashAmount,
        'tendered': effectiveMethod == 'campuran' ? finalPaid : finalPaid,
        'change': finalChange,
      });
    }
    if (qrisAmount > 0.001) {
      breakdownList.add({
        'method': 'qris',
        'amount': qrisAmount,
        if (breakdownRefs['qris'] != null) 'reference_no': breakdownRefs['qris'],
      });
    }
    if (transferAmount > 0.001) {
      breakdownList.add({
        'method': 'transfer',
        'amount': transferAmount,
        if (breakdownRefs['transfer'] != null) 'reference_no': breakdownRefs['transfer'],
      });
    }
    if (kasbonAmount > 0.001) {
      breakdownList.add({'method': 'kasbon', 'amount': kasbonAmount});
    }

    // 8. Official Server Invoice & Atomic DB Insert
    final now = DateTime.now();
    final invoiceNumber = _generateServerInvoice(
      prefix: settings['invoice_prefix'] ?? 'INV',
      terminalCode: terminal.terminalCode.isNotEmpty ? terminal.terminalCode : terminal.terminalId,
      now: now,
    );
    final receiptConfigRaw = settings['receipt_config_json'] ?? '';
    final receiptConfig = receiptConfigRaw.isNotEmpty
        ? ReceiptConfigModel.fromJson(receiptConfigRaw)
        : ReceiptConfigModel(
            paperSize: settings['printer_paper_size'] ?? '58mm',
            footerText: settings['receipt_footer'] ?? 'Terima kasih atas kunjungan Anda!',
          );
    final snapshot = {
      'store_name': settings['store_name'] ?? 'KasirToko',
      'store_address': settings['store_address'] ?? '',
      'store_phone': settings['store_phone'] ?? '',
      'receipt_config': receiptConfig.toMap(),
      'printed_at': now.toIso8601String(),
    };

    final effectiveRegId = authorizedReg?.id ?? openAcct?.cashRegisterId ?? 1;
    final trx = TransactionModel(
      invoiceNumber: invoiceNumber,
      date: now,
      cashierId: cashier.id!,
      cashierName: cashier.name,
      terminalId: terminal.terminalId,
      cashRegisterId: effectiveRegId,
      idempotencyKey: cleanIdem,
      customerId: customerId,
      shiftId: effectiveShiftId,
      accountabilitySessionId: openAcct?.id,
      customerName: customerName,
      customerPhone: customerPhone,
      subtotal: subtotal,
      discountTotal: combinedDiscount,
      promoFreeValue: promoFreeValue,
      taxAmount: taxAmount,
      promoName: promoResult.primaryPromoLabel,
      promoSnapshotJson: promoResult.snapshotJson,
      grandTotal: grandTotal,
      paymentMethod: effectiveMethod,
      creditUsed: creditUsed,
      cashAmount: cashAmount,
      qrisAmount: qrisAmount,
      transferAmount: transferAmount,
      kasbonAmount: kasbonAmount,
      paymentBreakdownJson: jsonEncode(breakdownList),
      amountPaid: finalPaid,
      changeAmount: finalChange,
      status: 'completed',
      qrCodePayload: 'TRX|$invoiceNumber|${grandTotal.toInt()}',
      note: (payload['note'] ?? '').toString(),
      printerSnapshotJson: jsonEncode(snapshot),
      items: allFinalItems,
    );

    UserModel? sharedOverrideAuthorizer;
    final rawAdminPin = (payload['admin_override_pin'] ?? '').toString().trim();
    final overrideReason = (payload['override_reason'] ?? '').toString().trim();
    if (rawAdminPin.isNotEmpty) {
      final check = await _dbHelper.verifyAdminOverridePinServer(
        pin: rawAdminPin,
        overrideReason: overrideReason,
        scopeKey: terminal.terminalId,
      );
      if (check.authorizer == null) {
        throw CheckoutDomainException(
          httpStatus: check.httpStatus,
          errorCode: check.errorCode,
          message: check.errorMessage,
          details: check.retryAfterSeconds != null
              ? {'retry_after_seconds': check.retryAfterSeconds!}
              : const {},
        );
      }
      sharedOverrideAuthorizer = check.authorizer!;
    }

    late final int insertedId;
    try {
      insertedId = await _dbHelper.insertTransactionWithBroadcast(
        trx,
        shiftId: effectiveShiftId,
        terminalId: terminal.terminalId,
        cashRegisterId: effectiveRegId,
        accountabilitySessionId: openAcct?.id,
        sharedShiftAdminAuthorizer: sharedOverrideAuthorizer,
        sharedShiftOverrideReason: overrideReason,
      );
    } catch (e) {
      final cleanMsg = e.toString().replaceFirst('Bad state: ', '');
      final errorCode = cleanMsg.startsWith('ATTENDANCE_REQUIRED:')
          ? 'ATTENDANCE_REQUIRED'
          : (cleanMsg.startsWith('SHIFT_') ? 'SHIFT_CONFLICT' : 'INSUFFICIENT_STOCK');
      throw CheckoutDomainException(
        httpStatus: 409,
        errorCode: errorCode,
        message: cleanMsg,
      );
    }

    await db.insert('audit_logs', {
      'timestamp': now.toIso8601String(),
      'user_id': cashier.id ?? 0,
      'user_name': cashier.name,
      'user_role': cashier.role,
      'action_type': 'transaksi_staff',
      'module': 'POS Multi-Perangkat',
      'object_id': invoiceNumber,
      'before_value': '',
      'after_value':
          'terminal=${terminal.terminalId}, shift=${effectiveShiftId ?? "-"}, acct=${openAcct?.id ?? "-"}, reg=$effectiveRegId, total=${grandTotal.toStringAsFixed(0)}, method=$effectiveMethod',
      'details': 'Transaksi $invoiceNumber disahkan oleh server untuk ${terminal.terminalName} (${cashier.name}).',
    });

    final savedTrx = (await _dao.getTransactionById(insertedId))!;

    // 9. Post-commit Print Enqueue with strict drawer guards
    final autoPrintSetting = (settings['auto_print_staff_transactions'] ?? '1') == '1';
    final requestPrint = payload['request_print'] is bool
        ? payload['request_print'] as bool
        : autoPrintSetting;

    PrintJobModel? printJob;
    if (requestPrint) {
      final printerId = terminal.defaultPrinterId ?? authorizedReg?.printerId;
      final canAutoOpenDrawer =
          savedTrx.netCashCollected > 0.001 && terminal.allowAutoOpenDrawer;
      printJob = await _dao.enqueuePrintJob(
        terminalId: terminal.terminalId,
        cashierId: cashier.id,
        transactionId: savedTrx.id,
        invoiceNumber: savedTrx.invoiceNumber,
        printerId: printerId,
        jobType: PrintJobType.receipt,
        isReprint: false,
        openDrawerRequested: canAutoOpenDrawer,
        idempotencyKey: 'AUTO:$cleanIdem',
      );
    }

    return AuthoritativeCheckoutResult(
      transaction: savedTrx,
      idempotentReplay: false,
      printJob: printJob,
    );
  }

  Future<PrintJobModel?> _findAutoPrintJobForKey(String idemKey) async {
    final db = await _dbHelper.database;
    final rows = await db.query(
      'print_jobs',
      where: 'idempotency_key = ?',
      whereArgs: ['AUTO:$idemKey'],
      limit: 1,
    );
    return rows.isNotEmpty ? PrintJobModel.fromMap(rows.first) : null;
  }

  /// Menghasilkan nomor nota ringkas agar muat 1 baris pada kertas thermal 58 mm (`NO: INV-YYYYMMDD-XXXXXX`),
  /// sambil menyisipkan tag 2 karakter dari kode terminal untuk mencegah bentrok antar kasir.
  String _generateServerInvoice({
    required String prefix,
    required String terminalCode,
    required DateTime now,
  }) {
    final cleanPrefix = prefix.trim().isEmpty ? 'INV' : prefix.trim();
    final dateStr =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final rand = (Random.secure().nextInt(9000) + 1000).toString();
    final digitsOnly = terminalCode.replaceAll(RegExp(r'[^0-9]'), '');
    final alphaNum = terminalCode.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
    final tag = digitsOnly.length >= 2
        ? digitsOnly.substring(digitsOnly.length - 2)
        : (alphaNum.length >= 2
            ? alphaNum.substring(alphaNum.length - 2)
            : alphaNum.padLeft(2, '0'));
    return '$cleanPrefix-$dateStr-$tag$rand';
  }
}
