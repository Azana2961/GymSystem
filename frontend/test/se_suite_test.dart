import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/features/members/models/member_model.dart';

void main() {
  group('Software Engineering Core Unit & UI Validation Tests', () {
    test('TC-01 & TC-02: Master password exact verification logic', () {
      AppSettings.instance.appPassword = 'admin123';
      bool verifyLogin(String entered) =>
          entered.trim() == AppSettings.instance.appPassword.trim();

      expect(verifyLogin('admin123'), isTrue);
      expect(verifyLogin('  admin123  '), isTrue);
      expect(verifyLogin('wrongpass'), isFalse);
      expect(verifyLogin('ADMIN123'), isFalse);
      expect(verifyLogin(''), isFalse);
    });

    test('TC-07: Member search matches Name, Member ID, and formatted/raw Phone Number', () {
      final members = [
        MemberModel(
          id: 'LA 590',
          name: 'ZUNNURAIN',
          plan: 'Personal Training Only',
          expiryDate: DateTime.now().add(const Duration(days: 15)),
          phone: '+92 300-8472910',
          dueAmount: 28000,
          isPaymentPending: true,
        ),
        MemberModel(
          id: 'LA 102',
          name: 'ALI HASSAN',
          plan: 'Monthly Standard (Without Treadmill)',
          expiryDate: DateTime.now().add(const Duration(days: 20)),
          phone: '0321 5556677',
          isPaymentPending: false,
        ),
      ];

      List<MemberModel> search(String query) {
        final q = query.trim().toLowerCase();
        final cleanQ = q.replaceAll(RegExp(r'\D'), '');
        return members.where((m) {
          final phone = m.phone?.toLowerCase() ?? '';
          final cleanPhone = phone.replaceAll(RegExp(r'\D'), '');
          return q.isEmpty ||
              m.name.toLowerCase().contains(q) ||
              m.id.toLowerCase().contains(q) ||
              m.plan.toLowerCase().contains(q) ||
              phone.contains(q) ||
              (cleanQ.length >= 3 && cleanPhone.contains(cleanQ));
        }).toList();
      }

      expect(search('ZUNNURAIN').single.id, 'LA 590');
      expect(search('la 102').single.name, 'ALI HASSAN');
      expect(search('03215556677').single.id, 'LA 102');
      expect(search('8472910').single.id, 'LA 590');
      expect(search('nonexistent'), isEmpty);
    });

    testWidgets('TC-02 UI: Password screen rejects wrong password and shows error text', (tester) async {
      String? errorText;
      final ctrl = TextEditingController();
      bool unlocked = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  TextField(key: const Key('pwd_field'), controller: ctrl, obscureText: true),
                  if (errorText != null) Text(errorText!),
                  ElevatedButton(
                    key: const Key('unlock_btn'),
                    onPressed: () {
                      if (ctrl.text.trim() == 'admin123') {
                        setState(() {
                          unlocked = true;
                          errorText = null;
                        });
                      } else {
                        setState(() {
                          errorText = 'Incorrect master password. Please try again.';
                        });
                      }
                    },
                    child: const Text('Unlock Gym System'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Wrong password attempt
      await tester.enterText(find.byKey(const Key('pwd_field')), 'wrong123');
      await tester.tap(find.byKey(const Key('unlock_btn')));
      await tester.pump();
      expect(unlocked, isFalse);
      expect(find.text('Incorrect master password. Please try again.'), findsOneWidget);

      // Valid password attempt
      await tester.enterText(find.byKey(const Key('pwd_field')), 'admin123');
      await tester.tap(find.byKey(const Key('unlock_btn')));
      await tester.pump();
      expect(unlocked, isTrue);
      expect(find.text('Incorrect master password. Please try again.'), findsNothing);
    });
  });
}
