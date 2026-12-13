import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../database/db_helper.dart';
import '../../models/customer.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/cash_flow_provider.dart';
import '../../providers/customer_provider.dart';
import '../../providers/debt_provider.dart';
import '../../providers/printer_provider.dart';
import '../../providers/product_provider.dart';
import '../../providers/pos_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/printer/printer_manager.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/quick_cash_helper.dart';
import '../attendance/admin_override_dialog.dart';
import '../attendance/attendance_camera_screen.dart';
import 'receipt_dialog.dart';

class PaymentDialog extends StatefulWidget {
  const PaymentDialog({super.key});

  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  final TextEditingController _cashCtrl = TextEditingController();
  final TextEditingController _splitCashCtrl = TextEditingController();
  final TextEditingController _splitQrisCtrl = TextEditingController();
  final TextEditingController _splitTransferCtrl = TextEditingController();
  final TextEditingController _splitKasbonCtrl = TextEditingController();
  late TextEditingController _customerNameCtrl;
  late TextEditingController _customerPhoneCtrl;
  final TextEditingController _noteCtrl = TextEditingController();

  String _paymentMethod = 'tunai';
  double _paidAmount = 0.0;
  double _splitCashAmt = 0.0;
  double _splitQrisAmt = 0.0;
  double _splitTransferAmt = 0.0;
  double _splitKasbonAmt = 0.0;
  int? _selectedCustomerId;
  double _customerCreditBalance = 0.0;
  bool _useCreditBalance = false;
  bool _isSubmitting = false;

  double get _splitTotal =>
      _splitCashAmt + _splitQrisAmt + _splitTransferAmt + _splitKasbonAmt;

  @override
  void initState() {
    super.initState();
    final pos = Provider.of<PosProvider>(context, listen: false);
    _paidAmount = pos.grandTotal;
    _cashCtrl.text = _paidAmount.toInt().toString();
    _selectedCustomerId = pos.customerId;
    _customerNameCtrl = TextEditingController(text: pos.customerName);
    _customerPhoneCtrl = TextEditingController(text: pos.customerPhone);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final auth = Provider.of<AuthProvider>(context, listen: false);
      final cashFlow = Provider.of<CashFlowProvider>(context, listen: false);
      final custProv = Provider.of<CustomerProvider>(context, listen: false);
      await Future.wait([
        if (_selectedCustomerId != null) _loadCustomerCredit(_selectedCustomerId),
        cashFlow.checkOpenShift(cashierId: auth.currentUser?.id, terminalId: 'ADMIN'),
        custProv.loadCustomers(),
      ]);
    });
  }

  Future<void> _loadCustomerCredit(int? customerId) async {
    if (customerId == null) {
      if (!mounted) return;
      final pos = Provider.of<PosProvider>(context, listen: false);
      pos.setCreditUsed(0.0);
      setState(() {
        _customerCreditBalance = 0.0;
        _useCreditBalance = false;
        if (_paymentMethod != 'kasbon') {
          _paidAmount = pos.grandTotal;
          _cashCtrl.text = pos.grandTotal.toInt().toString();
        }
      });
      return;
    }
    final bal = await DatabaseHelper.instance.getCustomerCreditBalance(customerId);
    if (!mounted) return;
    final pos = Provider.of<PosProvider>(context, listen: false);
    final shouldUse = _useCreditBalance && bal > 0;
    final applied = shouldUse ? bal.clamp(0.0, pos.grandTotal) : 0.0;
    pos.setCreditUsed(applied);
    setState(() {
      _customerCreditBalance = bal;
      if (bal <= 0) _useCreditBalance = false;
      final netDue = (pos.grandTotal - applied).clamp(0.0, pos.grandTotal);
      if (_paymentMethod == 'campuran') {
        _splitCashAmt = netDue;
        _splitQrisAmt = 0.0;
        _splitTransferAmt = 0.0;
        _splitKasbonAmt = 0.0;
        _splitCashCtrl.text = netDue.toInt().toString();
        _splitQrisCtrl.text = '0';
        _splitTransferCtrl.text = '0';
        _splitKasbonCtrl.text = '0';
        _paidAmount = netDue;
        _cashCtrl.text = netDue.toInt().toString();
      } else if (_paymentMethod != 'kasbon') {
        _paidAmount = netDue;
        _cashCtrl.text = netDue.toInt().toString();
      }
    });
  }

  void _toggleUseCredit(bool enable) {
    final pos = Provider.of<PosProvider>(context, listen: false);
    final applied = (enable && _customerCreditBalance > 0)
        ? _customerCreditBalance.clamp(0.0, pos.grandTotal)
        : 0.0;
    pos.setCreditUsed(applied);
    final netDue = (pos.grandTotal - applied).clamp(0.0, pos.grandTotal);
    setState(() {
      _useCreditBalance = enable && _customerCreditBalance > 0;
      if (_paymentMethod == 'campuran') {
        _splitCashAmt = netDue;
        _splitQrisAmt = 0.0;
        _splitTransferAmt = 0.0;
        _splitKasbonAmt = 0.0;
        _splitCashCtrl.text = netDue.toInt().toString();
        _splitQrisCtrl.text = '0';
        _splitTransferCtrl.text = '0';
        _splitKasbonCtrl.text = '0';
        _paidAmount = netDue;
        _cashCtrl.text = netDue.toInt().toString();
      } else if (_paymentMethod != 'kasbon') {
        _paidAmount = netDue;
        _cashCtrl.text = netDue.toInt().toString();
      }
    });
  }

  @override
  void dispose() {
    _cashCtrl.dispose();
    _splitCashCtrl.dispose();
    _splitQrisCtrl.dispose();
    _splitTransferCtrl.dispose();
    _splitKasbonCtrl.dispose();
    _customerNameCtrl.dispose();
    _customerPhoneCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  double _parseNum(String raw) =>
      double.tryParse(raw.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;

  void _fillSplitRemaining(String targetField, double netDue) {
    final otherSum = switch (targetField) {
      'tunai' => _splitQrisAmt + _splitTransferAmt + _splitKasbonAmt,
      'qris' => _splitCashAmt + _splitTransferAmt + _splitKasbonAmt,
      'transfer' => _splitCashAmt + _splitQrisAmt + _splitKasbonAmt,
      _ => _splitCashAmt + _splitQrisAmt + _splitTransferAmt,
    };
    final rem = (netDue - otherSum).clamp(0.0, netDue);
    setState(() {
      if (targetField == 'tunai') {
        _splitCashAmt = rem;
        _splitCashCtrl.text = rem.toInt().toString();
        _paidAmount = rem;
        _cashCtrl.text = rem.toInt().toString();
      } else if (targetField == 'qris') {
        _splitQrisAmt = rem;
        _splitQrisCtrl.text = rem.toInt().toString();
      } else if (targetField == 'transfer') {
        _splitTransferAmt = rem;
        _splitTransferCtrl.text = rem.toInt().toString();
      } else {
        _splitKasbonAmt = rem;
        _splitKasbonCtrl.text = rem.toInt().toString();
      }
    });
  }

  void _setQuickCash(double amount) {
    setState(() {
      _paidAmount = amount;
      _cashCtrl.text = amount.toInt().toString();
    });
  }

  Future<void> _submitPayment() async {
    if (_isSubmitting) return;
    final pos = Provider.of<PosProvider>(context, listen: false);
    if (pos.isEmpty || pos.isCheckingOut) return;

    final auth = Provider.of<AuthProvider>(context, listen: false);
    final productProv = Provider.of<ProductProvider>(context, listen: false);
    final cashFlow = Provider.of<CashFlowProvider>(context, listen: false);
    final debtProv = Provider.of<DebtProvider>(context, listen: false);
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final printerProv = Provider.of<PrinterProvider>(context, listen: false);

    if (!cashFlow.hasActiveCashSession) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Shift atau sesi kasir belum dibuka! Buka shift terlebih dahulu sebelum transaksi.'),
          backgroundColor: AppTheme.accentRed,
        ),
      );
      return;
    }

    final double appliedCredit =
        (_useCreditBalance && _selectedCustomerId != null && _customerCreditBalance > 0)
            ? _customerCreditBalance.clamp(0.0, pos.grandTotal)
            : 0.0;
    final double netDue = (pos.grandTotal - appliedCredit).clamp(0.0, pos.grandTotal);
    final String effectiveMethod =
        netDue <= 0.01 && appliedCredit > 0 ? 'saldo_kredit' : _paymentMethod;

    if (effectiveMethod == 'tunai' && netDue > 0.01 && _paidAmount < netDue) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nominal uang diterima kurang dari sisa tagihan!')),
      );
      return;
    }
    if (effectiveMethod == 'campuran') {
      if ((_splitTotal - netDue).abs() > 1.0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Total pembagian Campuran (${CurrencyHelper.format(_splitTotal)}) harus sama dengan sisa tagihan (${CurrencyHelper.format(netDue)}).',
            ),
            backgroundColor: AppTheme.accentRed,
          ),
        );
        return;
      }
      if (_splitCashAmt > 0.001 && _paidAmount + 0.01 < _splitCashAmt) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Uang tunai diterima kurang dari nominal porsi Tunai.'),
            backgroundColor: AppTheme.accentRed,
          ),
        );
        return;
      }
    }

    final bool usesKasbon =
        effectiveMethod == 'kasbon' || (effectiveMethod == 'campuran' && _splitKasbonAmt > 0.001);
    final cleanCustName = _customerNameCtrl.text.trim();
    if (usesKasbon &&
        (_selectedCustomerId == null ||
            cleanCustName.isEmpty ||
            cleanCustName.toLowerCase() == 'pelanggan umum')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Kasbon hanya untuk pelanggan terdaftar. Pilih atau daftarkan pelanggan terlebih dahulu.'),
          backgroundColor: AppTheme.accentRed,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    pos.setCustomerInfo(
      (usesKasbon || appliedCredit > 0)
          ? cleanCustName
          : (cleanCustName.isEmpty ? 'Pelanggan Umum' : cleanCustName),
      _customerPhoneCtrl.text,
      customerId: _selectedCustomerId,
    );
    pos.setCreditUsed(appliedCredit);
    pos.setPaymentMethod(effectiveMethod);
    if (effectiveMethod == 'campuran') {
      pos.setSplitPayment(
        cashAmount: _splitCashAmt,
        qrisAmount: _splitQrisAmt,
        transferAmount: _splitTransferAmt,
        kasbonAmount: _splitKasbonAmt,
      );
      pos.setAmountPaid(_splitCashAmt > 0 ? _paidAmount : netDue);
    } else {
      pos.setSplitPayment(cashAmount: 0, qrisAmount: 0, transferAmount: 0, kasbonAmount: 0);
      pos.setAmountPaid(
          effectiveMethod == 'tunai' || effectiveMethod == 'kasbon' ? _paidAmount : netDue);
    }

    final cashier = auth.currentUser;
    final customInvoice = settings.generateTransactionNumber();

    await _executeCheckoutTransaction(
      pos: pos,
      auth: auth,
      productProv: productProv,
      cashFlow: cashFlow,
      debtProv: debtProv,
      settings: settings,
      printerProv: printerProv,
      cashier: cashier,
      customInvoice: customInvoice,
    );
  }

  Future<void> _executeCheckoutTransaction({
    required PosProvider pos,
    required AuthProvider auth,
    required ProductProvider productProv,
    required CashFlowProvider cashFlow,
    required DebtProvider debtProv,
    required SettingsProvider settings,
    required PrinterProvider printerProv,
    required UserModel? cashier,
    required String customInvoice,
    UserModel? sharedShiftAdminAuthorizer,
    String sharedShiftOverrideReason = '',
  }) async {
    try {
      final transaction = await pos.checkout(
        cashierId: cashier?.id ?? 1,
        cashierName: cashier?.name ?? 'Kasir',
        customInvoiceNumber: customInvoice,
        activeShiftId: cashFlow.currentShift?.id,
        activeAccountabilitySessionId: cashFlow.activeAccountabilitySession?.id,
        attendanceId: cashFlow.activeCheckIn?.id,
        terminalId: cashFlow.currentShift?.terminalId ??
            cashFlow.activeAccountabilitySession?.terminalId ??
            'ADMIN',
        cashRegisterId: cashFlow.currentShift?.cashRegisterId ??
            cashFlow.activeAccountabilitySession?.cashRegisterId,
        idempotencyKey: 'ADMIN-$customInvoice',
        note: _noteCtrl.text.trim(),
        storeName: settings.storeName,
        storeAddress: settings.storeAddress,
        storePhone: settings.storePhone,
        receiptConfig: settings.receiptConfig,
        sharedShiftAdminAuthorizer: sharedShiftAdminAuthorizer,
        sharedShiftOverrideReason: sharedShiftOverrideReason,
      );

      if (transaction == null) {
        if (mounted) {
          setState(() => _isSubmitting = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Transaksi tidak dapat diproses. Periksa keranjang dan status shift.'),
              backgroundColor: AppTheme.accentRed,
            ),
          );
        }
        return;
      }

      await auth.logAction(
        'transaksi_selesai',
        'Transaksi ${transaction.invoiceNumber}: ${CurrencyHelper.format(transaction.grandTotal)} (${transaction.paymentMethod.toUpperCase()})',
        module: 'transaksi',
        objectId: transaction.invoiceNumber,
      );

      // Sync background providers
      await productProv.loadProducts();
      await cashFlow.checkOpenShift(cashierId: cashier?.id, terminalId: 'ADMIN');
      if (transaction.paymentMethod == 'kasbon' || transaction.effectiveKasbonAmount > 0.001) {
        await debtProv.loadDebts();
      }

      // Auto-print if configured
      if (settings.receiptConfig.autoPrint) {
        await PrinterManager.printTransactionReceipt(
          printer: printerProv.defaultPrinter,
          transaction: transaction,
          storeName: settings.storeName,
          storeAddress: settings.storeAddress,
          storePhone: settings.storePhone,
          receiptConfig: settings.receiptConfig,
          logoPath: settings.logoPath,
        );
      }

      if (!mounted) return;
      Navigator.pop(context); // Close PaymentDialog
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => ReceiptDialog(transaction: transaction),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Bad state: ', '').replaceFirst('StateError: ', '');
      if (msg.contains('ATTENDANCE_REQUIRED') && sharedShiftAdminAuthorizer == null) {
        setState(() => _isSubmitting = false);
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Absensi Kasir Diperlukan'),
            content: Text(
              'Kasir "${cashier?.name ?? "Kasir"}" belum absen masuk sebelum bertransaksi di Laci Bersama.\n\n'
              'Silakan absen masuk terlebih dahulu atau minta otorisasi PIN Admin.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: const Text('Batal'),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.admin_panel_settings_rounded, size: 17),
                label: const Text('Otorisasi Admin (PIN)'),
                onPressed: () => Navigator.pop(ctx, 'override'),
              ),
              ElevatedButton.icon(
                icon: const Icon(Icons.camera_front_rounded, size: 17),
                label: const Text('Absen Selfie'),
                onPressed: () => Navigator.pop(ctx, 'checkin'),
              ),
            ],
          ),
        );
        if (!mounted || choice == null) return;
        if (choice == 'checkin') {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AttendanceCameraScreen()),
          );
          if (mounted) {
            await cashFlow.checkOpenShift(cashierId: cashier?.id, terminalId: 'ADMIN');
          }
          return;
        }
        if (choice == 'override') {
          final overrideRes = await showAdminOverrideDialog(
            context,
            title: 'Otorisasi Transaksi Laci Bersama',
            subtitle:
                'Masukkan PIN Owner/Admin/Supervisor untuk mengesahkan kehadiran "${cashier?.name ?? "Kasir"}" pada transaksi laci bersama.',
            permissionCheck: (u) =>
                u.canRecordCollectiveAttendance || u.canManageOthersShifts,
            defaultReason: 'Otorisasi transaksi kasir bersama',
          );
          if (overrideRes != null && mounted) {
            setState(() => _isSubmitting = true);
            await _executeCheckoutTransaction(
              pos: pos,
              auth: auth,
              productProv: productProv,
              cashFlow: cashFlow,
              debtProv: debtProv,
              settings: settings,
              printerProv: printerProv,
              cashier: cashier,
              customInvoice: customInvoice,
              sharedShiftAdminAuthorizer: overrideRes.authorizer,
              sharedShiftOverrideReason: overrideRes.reason,
            );
          }
          return;
        }
      }

      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: AppTheme.accentRed,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pos = Provider.of<PosProvider>(context);
    final custProv = Provider.of<CustomerProvider>(context);
    final cashFlow = Provider.of<CashFlowProvider>(context);
    final registeredCustomers = custProv.customers
        .where((c) => c.id != null && c.name.trim().toLowerCase() != 'pelanggan umum')
        .toList();
    final double appliedCredit =
        (_useCreditBalance && _selectedCustomerId != null && _customerCreditBalance > 0)
            ? _customerCreditBalance.clamp(0.0, pos.grandTotal)
            : 0.0;
    final double netDue = (pos.grandTotal - appliedCredit).clamp(0.0, pos.grandTotal);
    final double targetCashDue = _paymentMethod == 'campuran' ? _splitCashAmt : netDue;
    final double change = (_paidAmount >= targetCashDue) ? (_paidAmount - targetCashDue) : 0.0;
    final bool splitBalanced = (_splitTotal - netDue).abs() <= 1.0 &&
        (_splitCashAmt <= 0.001 || _paidAmount + 0.01 >= _splitCashAmt);
    final bool needsRegCustomer =
        _paymentMethod == 'kasbon' || (_paymentMethod == 'campuran' && _splitKasbonAmt > 0.001);
    final bool canPay = !_isSubmitting &&
        !pos.isEmpty &&
        cashFlow.hasActiveCashSession &&
        !(netDue > 0.01 && _paymentMethod == 'tunai' && _paidAmount < netDue) &&
        !(netDue > 0.01 && _paymentMethod == 'campuran' && !splitBalanced);

    final quickNominals = QuickCashHelper.suggestNominals(netDue);
    final hasExactInNominals = quickNominals.any((n) => (n - netDue).abs() < 1);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Konfirmasi Pembayaran',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _isSubmitting ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
              const Divider(),

              // Summary Banner
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.primaryGreen.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.primaryGreen.withValues(alpha: 0.25)),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            '${pos.itemCount} Jenis (${pos.totalUnitsCount.toInt()} Item)',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Subtotal: ${CurrencyHelper.format(pos.subtotal)}',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                          ),
                        ),
                      ],
                    ),
                    if (pos.appliedPromos.isNotEmpty)
                      ...pos.appliedPromos.map((ap) {
                        final discLabel = ap.promo.promoType == 'diskon_persen'
                            ? 'Promo: ${ap.promo.name} (${ap.percentageApplied.toStringAsFixed(ap.percentageApplied.truncateToDouble() == ap.percentageApplied ? 0 : 1)}%)'
                            : (ap.promo.promoType == 'beli_x_gratis_y'
                                ? 'Promo: ${ap.promo.name} (+${ap.freeItemsQty.toInt()} Gratis)'
                                : 'Promo: ${ap.promo.name}');
                        final valText = ap.discountAmount > 0
                            ? '-${CurrencyHelper.format(ap.discountAmount)}'
                            : (ap.freeItemsValue > 0
                                ? 'Gratis ${CurrencyHelper.format(ap.freeItemsValue)}'
                                : '-');
                        return Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  discLabel,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: ap.discountAmount > 0 ? Colors.pink : AppTheme.primaryGreen,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                valText,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ap.discountAmount > 0 ? Colors.pink : AppTheme.primaryGreen,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    if (pos.manualCartDiscount > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Flexible(
                              child: Text('Diskon Manual', style: TextStyle(fontSize: 12, color: Colors.pink)),
                            ),
                            Text('-${CurrencyHelper.format(pos.manualCartDiscount)}',
                                style: const TextStyle(fontSize: 12, color: Colors.pink, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    if (pos.cartDiscount > 0 && pos.appliedPromos.isEmpty && pos.manualCartDiscount <= 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Flexible(
                              child: Text('Potongan', style: TextStyle(fontSize: 12, color: Colors.pink)),
                            ),
                            Text('-${CurrencyHelper.format(pos.cartDiscount)}',
                                style: const TextStyle(fontSize: 12, color: Colors.pink, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    if (pos.taxAmount > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text('Pajak (${pos.taxRate.toStringAsFixed(0)}%)',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                            ),
                            Text(CurrencyHelper.format(pos.taxAmount),
                                style: const TextStyle(fontSize: 12)),
                          ],
                        ),
                      ),
                    const Divider(height: 14),
                    const Text('TOTAL TAGIHAN', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                    Text(
                      CurrencyHelper.format(pos.grandTotal),
                      style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: AppTheme.primaryGreen),
                    ),
                    if (appliedCredit > 0) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Expanded(
                            child: Text(
                              'Potong Saldo Kredit Retur:',
                              style: TextStyle(fontSize: 12, color: AppTheme.accentBlue, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '-${CurrencyHelper.format(appliedCredit)}',
                            style: const TextStyle(fontSize: 12, color: AppTheme.accentBlue, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Expanded(
                            child: Text(
                              'Sisa Harus Dibayar:',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            CurrencyHelper.format(netDue),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.primaryGreen),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (_customerCreditBalance > 0 && _selectedCustomerId != null) ...[
                const SizedBox(height: 10),
                Material(
                  color: AppTheme.accentBlue.withValues(alpha: 0.08),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: AppTheme.accentBlue.withValues(alpha: 0.35)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: CheckboxListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    value: _useCreditBalance,
                    onChanged: (v) => _toggleUseCredit(v ?? false),
                    title: const Text('Gunakan Saldo Kredit Retur Pelanggan',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                    subtitle: Text(
                      'Saldo tersedia: ${CurrencyHelper.format(_customerCreditBalance)}',
                      style: const TextStyle(fontSize: 11, color: AppTheme.accentBlue),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),

              if (netDue <= 0.01 && appliedCredit > 0) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryGreenSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.primaryGreen.withValues(alpha: 0.4)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.account_balance_wallet_rounded, color: AppTheme.primaryGreen),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '100% dibayar menggunakan Saldo Kredit Retur pelanggan. Tidak ada kas laci masuk.',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.primaryGreen),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ] else ...[
                // Payment Methods
                const Text('Metode Pembayaran:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale = AppBreakpoints.textScaleFactor(context, max: 1.5);
                    final b1 = _buildMethodButton('tunai', 'Tunai', Icons.payments_rounded);
                    final b2 = _buildMethodButton('qris', 'QRIS', Icons.qr_code_2_rounded);
                    final b3 = _buildMethodButton('transfer', 'Transfer', Icons.account_balance_rounded);
                    final b4 = _buildMethodButton('kasbon', 'Kasbon', Icons.hourglass_top_rounded);
                    final b5 = _buildMethodButton('campuran', 'Campuran', Icons.call_split_rounded);
                    final rowFits5 = (constraints.maxWidth - 24) / 5 >= 62 * textScale;
                    if (rowFits5) {
                      return Row(
                        children: [
                          Expanded(child: b1),
                          const SizedBox(width: 6),
                          Expanded(child: b2),
                          const SizedBox(width: 6),
                          Expanded(child: b3),
                          const SizedBox(width: 6),
                          Expanded(child: b4),
                          const SizedBox(width: 6),
                          Expanded(child: b5),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        Row(children: [
                          Expanded(child: b1),
                          const SizedBox(width: 8),
                          Expanded(child: b2),
                          const SizedBox(width: 8),
                          Expanded(child: b3),
                        ]),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(child: b4),
                          const SizedBox(width: 8),
                          Expanded(child: b5),
                        ]),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),

                if (_paymentMethod == 'tunai') ...[
                  const Text('Uang Diterima:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _cashCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    decoration: const InputDecoration(prefixText: 'Rp '),
                    onChanged: (val) {
                      setState(() {
                        _paidAmount = double.tryParse(val.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
                      });
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (!hasExactInNominals && netDue > 0)
                        _buildQuickCashChip('Uang Pas', netDue),
                      ...quickNominals.map((amt) {
                        final isExact = (amt - netDue).abs() < 1;
                        final formatted = CurrencyHelper.format(amt);
                        return _buildQuickCashChip(isExact ? '$formatted (Pas)' : formatted, amt);
                      }),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(10)),
                    child: AppBreakpoints.spaceBetweenRow(
                      const Text('Kembalian:', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text(
                        CurrencyHelper.format(change),
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: _paidAmount >= netDue ? AppTheme.primaryGreen : AppTheme.accentRed,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                ] else if (_paymentMethod == 'qris') ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.blue.shade200),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                          child: QrImageView(
                            data: 'KASIRTOKO-QRIS|${netDue.toInt()}',
                            size: 64,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Pembayaran QRIS',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                              Text(
                                'Pastikan dana ${CurrencyHelper.format(netDue)} telah masuk sebelum menyelesaikan transaksi.',
                                style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ] else if (_paymentMethod == 'kasbon') ...[
                  TextField(
                    controller: _cashCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Uang Muka / DP (Isi 0 jika full tempo)',
                      prefixText: 'Rp ',
                    ),
                    onChanged: (val) {
                      setState(() {
                        _paidAmount = _parseNum(val);
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                ] else if (_paymentMethod == 'campuran') ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.teal.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            const Text(
                              'Pembagian Pembayaran Campuran',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                            ),
                            Text(
                              (_splitTotal - netDue).abs() <= 1.0
                                  ? 'Pas (${CurrencyHelper.format(_splitTotal)})'
                                  : 'Selisih: ${CurrencyHelper.format(_splitTotal - netDue)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: (_splitTotal - netDue).abs() <= 1.0
                                    ? AppTheme.primaryGreen
                                    : AppTheme.accentRed,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            ActionChip(
                              label: const Text('Sisa -> Tunai', style: TextStyle(fontSize: 11)),
                              onPressed: () => _fillSplitRemaining('tunai', netDue),
                            ),
                            ActionChip(
                              label: const Text('Sisa -> QRIS', style: TextStyle(fontSize: 11)),
                              onPressed: () => _fillSplitRemaining('qris', netDue),
                            ),
                            ActionChip(
                              label: const Text('Sisa -> Transfer', style: TextStyle(fontSize: 11)),
                              onPressed: () => _fillSplitRemaining('transfer', netDue),
                            ),
                            ActionChip(
                              label: const Text('Sisa -> Kasbon', style: TextStyle(fontSize: 11)),
                              onPressed: () => _fillSplitRemaining('kasbon', netDue),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _splitCashCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Porsi Tunai',
                                  prefixText: 'Rp ',
                                  filled: true,
                                  fillColor: Colors.white,
                                ),
                                onChanged: (val) => setState(() {
                                  _splitCashAmt = _parseNum(val);
                                  if (_paidAmount < _splitCashAmt) {
                                    _paidAmount = _splitCashAmt;
                                    _cashCtrl.text = _splitCashAmt.toInt().toString();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _splitQrisCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Porsi QRIS',
                                  prefixText: 'Rp ',
                                  filled: true,
                                  fillColor: Colors.white,
                                ),
                                onChanged: (val) => setState(() => _splitQrisAmt = _parseNum(val)),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _splitTransferCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Porsi Transfer',
                                  prefixText: 'Rp ',
                                  filled: true,
                                  fillColor: Colors.white,
                                ),
                                onChanged: (val) => setState(() => _splitTransferAmt = _parseNum(val)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _splitKasbonCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Sisa Kasbon',
                                  prefixText: 'Rp ',
                                  filled: true,
                                  fillColor: Colors.white,
                                ),
                                onChanged: (val) => setState(() => _splitKasbonAmt = _parseNum(val)),
                              ),
                            ),
                          ],
                        ),
                        if (_splitCashAmt > 0.001) ...[
                          const SizedBox(height: 8),
                          TextField(
                            controller: _cashCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Uang Tunai Diterima (utk Kembalian)',
                              prefixText: 'Rp ',
                              filled: true,
                              fillColor: Colors.white,
                            ),
                            onChanged: (val) => setState(() => _paidAmount = _parseNum(val)),
                          ),
                          const SizedBox(height: 4),
                          AppBreakpoints.spaceBetweenRow(
                            const Text('Kembalian Tunai:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            Text(
                              CurrencyHelper.format(change),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: _paidAmount >= _splitCashAmt ? AppTheme.primaryGreen : AppTheme.accentRed,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],

              if (!cashFlow.hasActiveCashSession)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentRedSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.accentRed.withValues(alpha: 0.4)),
                  ),
                  child: const Text(
                    'Shift atau sesi kasir sedang tutup! Buka shift/sesi terlebih dahulu sebelum transaksi.',
                    style: TextStyle(fontSize: 12, color: AppTheme.accentRed, fontWeight: FontWeight.w600),
                  ),
                ),

              if (needsRegCustomer) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.accentOrange.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.accentOrange.withValues(alpha: 0.35)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.verified_user_rounded, size: 16, color: AppTheme.accentOrange),
                          const SizedBox(width: 6),
                          const Expanded(
                            child: Text(
                              'Pelanggan Terdaftar (Wajib untuk Kasbon) *',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.accentOrange),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () => _quickAddRegisteredCustomer(custProv),
                            icon: const Icon(Icons.person_add_alt_1_rounded, size: 15),
                            label: const Text('+ Daftar Baru', style: TextStyle(fontSize: 11)),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (registeredCustomers.isEmpty)
                        const Text(
                          'Belum ada pelanggan terdaftar. Tekan "+ Daftar Baru" di atas untuk mendaftarkan pelanggan.',
                          style: TextStyle(fontSize: 11.5, color: AppTheme.accentRed),
                        )
                      else
                        DropdownButtonFormField<int?>(
                          initialValue: registeredCustomers.any((c) => c.id == _selectedCustomerId)
                              ? _selectedCustomerId
                              : null,
                          isExpanded: true,
                          isDense: false,
                          itemHeight: null,
                          decoration: const InputDecoration(
                            labelText: 'Pilih Pelanggan Terdaftar *',
                            prefixIcon: Icon(Icons.person_pin_rounded, size: 20),
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          ),
                          hint: const Text('Pilih pelanggan (Pelanggan Umum tidak diizinkan)', maxLines: 1, overflow: TextOverflow.ellipsis),
                          selectedItemBuilder: (_) => registeredCustomers
                              .map(
                                (c) => Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(
                                    c.phone.isNotEmpty ? '${c.name} (${c.phone})' : c.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    softWrap: false,
                                  ),
                                ),
                              )
                              .toList(),
                          items: registeredCustomers
                              .map((c) => DropdownMenuItem<int?>(
                                    value: c.id,
                                    child: Text(
                                      c.phone.isNotEmpty ? '${c.name} (${c.phone})' : c.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ))
                              .toList(),
                          onChanged: (custId) {
                            final picked = registeredCustomers.cast<CustomerModel?>().firstWhere(
                                  (c) => c?.id == custId,
                                  orElse: () => null,
                                );
                            setState(() {
                              _selectedCustomerId = custId;
                              _customerNameCtrl.text = picked?.name ?? '';
                              _customerPhoneCtrl.text = picked?.phone ?? '';
                            });
                            _loadCustomerCredit(custId);
                          },
                        ),
                    ],
                  ),
                ),
              ] else ...[
                if (registeredCustomers.isNotEmpty) ...[
                  DropdownButtonFormField<int?>(
                    initialValue: registeredCustomers.any((c) => c.id == _selectedCustomerId) ? _selectedCustomerId : null,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Pelanggan Terdaftar (Opsional)',
                      prefixIcon: Icon(Icons.people_outline_rounded, size: 20),
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => [
                      'Pelanggan Umum / Input Manual',
                      ...registeredCustomers.map((c) => c.phone.isNotEmpty ? '${c.name} (${c.phone})' : c.name),
                    ]
                        .map(
                          (l) => Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                          ),
                        )
                        .toList(),
                    items: [
                      const DropdownMenuItem<int?>(
                        value: null,
                        child: Text('Pelanggan Umum / Input Manual', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      ...registeredCustomers.map((c) => DropdownMenuItem<int?>(
                            value: c.id,
                            child: Text(c.phone.isNotEmpty ? '${c.name} (${c.phone})' : c.name, overflow: TextOverflow.ellipsis),
                          )),
                    ],
                    onChanged: (custId) {
                      setState(() {
                        _selectedCustomerId = custId;
                        if (custId == null) {
                          _customerNameCtrl.text = 'Pelanggan Umum';
                          _customerPhoneCtrl.clear();
                        } else {
                          final picked = registeredCustomers.firstWhere((c) => c.id == custId);
                          _customerNameCtrl.text = picked.name;
                          _customerPhoneCtrl.text = picked.phone;
                        }
                      });
                      _loadCustomerCredit(custId);
                    },
                  ),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: _customerNameCtrl,
                  onChanged: (_) => _selectedCustomerId = null,
                  decoration: const InputDecoration(
                    labelText: 'Nama Pelanggan (Opsional)',
                    prefixIcon: Icon(Icons.person_rounded, size: 20),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _customerPhoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'No. WhatsApp Pelanggan',
                    hintText: '08xxxxxxxxxx',
                    prefixIcon: Icon(Icons.phone_android_rounded, size: 20),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: _noteCtrl,
                decoration: const InputDecoration(labelText: 'Catatan Nota (Opsional)'),
              ),
              const SizedBox(height: 16),

              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: canPay ? _submitPayment : null,
                  child: Text(
                    _isSubmitting ? 'MEMPROSES TRANSAKSI...' : 'SELESAIKAN TRANSAKSI',
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMethodButton(String method, String label, IconData icon) {
    final isSelected = _paymentMethod == method;
    return InkWell(
      onTap: () {
        setState(() {
          _paymentMethod = method;
          final pos = Provider.of<PosProvider>(context, listen: false);
          final net = pos.netPayable;
          if (method == 'kasbon') {
            _paidAmount = 0;
            _cashCtrl.text = '0';
          } else if (method == 'campuran') {
            _splitCashAmt = net;
            _splitQrisAmt = 0;
            _splitTransferAmt = 0;
            _splitKasbonAmt = 0;
            _splitCashCtrl.text = net.toInt().toString();
            _splitQrisCtrl.text = '0';
            _splitTransferCtrl.text = '0';
            _splitKasbonCtrl.text = '0';
            _paidAmount = net;
            _cashCtrl.text = net.toInt().toString();
          } else {
            _paidAmount = net;
            _cashCtrl.text = net.toInt().toString();
          }
        });
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primaryGreen.withValues(alpha: 0.12) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? AppTheme.primaryGreen : Colors.black12,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(icon, color: isSelected ? AppTheme.primaryGreen : AppTheme.textMuted, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? AppTheme.primaryGreen : AppTheme.textDark,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickCashChip(String label, double amount) {
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 11)),
      onPressed: () => _setQuickCash(amount),
      backgroundColor: Colors.grey.shade100,
    );
  }

  Future<void> _quickAddRegisteredCustomer(CustomerProvider custProv) async {
    final saved = await showDialog<CustomerModel?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _QuickAddCustomerDialog(custProv: custProv),
    );
    if (!mounted || saved == null) return;
    setState(() {
      _selectedCustomerId = saved.id;
      _customerNameCtrl.text = saved.name;
      _customerPhoneCtrl.text = saved.phone;
    });
    await _loadCustomerCredit(saved.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Pelanggan "${saved.name}" tersimpan dan dipilih.'),
        backgroundColor: AppTheme.success,
      ),
    );
  }
}

class _QuickAddCustomerDialog extends StatefulWidget {
  final CustomerProvider custProv;

  const _QuickAddCustomerDialog({required this.custProv});

  @override
  State<_QuickAddCustomerDialog> createState() => _QuickAddCustomerDialogState();
}

class _QuickAddCustomerDialogState extends State<_QuickAddCustomerDialog> {
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  bool _saving = false;
  String? _errText;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final cleanName = _nameCtrl.text.trim();
    final cleanPhone = _phoneCtrl.text.trim();
    if (cleanName.isEmpty || cleanName.toLowerCase() == 'pelanggan umum') {
      setState(() => _errText = 'Masukkan nama pelanggan yang valid (bukan Pelanggan Umum).');
      return;
    }
    if (cleanPhone.isEmpty) {
      setState(() => _errText = 'Nomor HP/WA wajib diisi untuk pencatatan kasbon.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _errText = null;
    });
    try {
      final saved = await widget.custProv.saveCustomer(
        CustomerModel(name: cleanName, phone: cleanPhone, address: _addressCtrl.text.trim()),
      );
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errText = 'Gagal menyimpan pelanggan: ${e.toString().replaceFirst('Bad state: ', '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: const Text('Daftarkan Pelanggan Baru'),
        content: AppBreakpoints.scrollableDialogContent(
          context,
          maxWidth: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameCtrl,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Nama Lengkap Pelanggan *'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _phoneCtrl,
                enabled: !_saving,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'No. HP / WhatsApp *'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _addressCtrl,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Alamat (Opsional)'),
              ),
              if (_errText != null) ...[
                const SizedBox(height: 8),
                Text(_errText!, style: const TextStyle(color: AppTheme.accentRed, fontSize: 12)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(null),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Menyimpan...' : 'Simpan & Pilih'),
          ),
        ],
      ),
    );
  }
}
