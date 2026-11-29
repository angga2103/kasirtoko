import 'package:flutter/foundation.dart';
import '../database/db_helper.dart';
import '../models/customer.dart';

class CustomerProvider extends ChangeNotifier {
  List<CustomerModel> _customers = [];
  bool _isLoading = false;

  List<CustomerModel> get customers => _customers;
  bool get isLoading => _isLoading;

  Future<void> loadCustomers({String? query, bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
      notifyListeners();
    }
    try {
      _customers = await DatabaseHelper.instance.getCustomers(query: query);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<CustomerModel> saveCustomer(CustomerModel customer) async {
    late final CustomerModel saved;
    if (customer.id == null) {
      final insertedId = await DatabaseHelper.instance.insertCustomer(customer);
      saved = CustomerModel(
        id: insertedId,
        name: customer.name,
        phone: customer.phone,
        address: customer.address,
        email: customer.email,
        points: customer.points,
        notes: customer.notes,
        createdAt: customer.createdAt,
      );
    } else {
      await DatabaseHelper.instance.updateCustomer(customer);
      saved = customer;
    }
    await loadCustomers(silent: true);
    return saved;
  }

  Future<void> deleteCustomer(int id) async {
    await DatabaseHelper.instance.deleteCustomer(id);
    await loadCustomers(silent: true);
  }
}
