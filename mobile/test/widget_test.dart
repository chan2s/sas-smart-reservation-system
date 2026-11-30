import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/theme/app_theme.dart';
import 'package:gso_reserve/core/widgets/ui.dart';

void main() {
  testWidgets('status chip renders labels without relying on colour alone', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const Scaffold(
          body: Column(
            children: [
              StatusChip(status: 'APPROVED', label: 'Approved'),
              StatusChip(status: 'EXPIRED'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Approved'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
  });
}
