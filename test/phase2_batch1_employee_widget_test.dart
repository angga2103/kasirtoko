import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/screens/employees/employee_management_screen.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await DateHelper.ensureInitialized();
  });

  tearDown(() async {
    SecurityHelper.resetTestConfiguration();
  });

  testWidgets('EmployeeManagementScreen allows selecting Sales Lapangan with safe defaults & zero overflow', (tester) async {
    SecurityHelper.configureForTesting(
      pepperProvider: InMemoryPepperProvider(Uint8List.fromList(List.filled(32, 3))),
      iterations: 50000,
    );
    late AuthProvider auth;
    await tester.runAsync(() async {
      await DatabaseHelper.instance.openTestDatabase();
      auth = AuthProvider();
      expect(await auth.loginWithPin('123456'), isTrue);
      await auth.loadUsers(includeInactive: true);
    });

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
    });

    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ChangeNotifierProvider<AuthProvider>.value(
        value: auth,
        child: const MaterialApp(
          home: EmployeeManagementScreen(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // Open Add Employee screen
    final addBtn = find.text('Tambah Karyawan');
    expect(addBtn, findsOneWidget);
    await tester.tap(addBtn);
    await tester.pumpAndSettle();

    // Switch role dropdown to Sales Lapangan
    final dropdown = find.byType(DropdownButtonFormField<String>);
    expect(dropdown, findsOneWidget);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sales Lapangan').last);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Sales Lapangan secara bawaan tidak memiliki Akses Kasir (POS)'),
      findsOneWidget,
    );

    // Verify Akses Kasir (POS) switch is OFF by default
    final posTile = find.widgetWithText(SwitchListTile, 'Akses Kasir (POS)');
    await tester.ensureVisible(posTile);
    await tester.pumpAndSettle();
    final posSwitch = tester.widget<SwitchListTile>(posTile);
    expect(posSwitch.value, isFalse);

    // Toggling POS ON displays warning banner
    await tester.tap(posTile);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Peringatan: Role Sales Lapangan tetap diblokir dari terminal kasir LAN StafKasirtoko'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
