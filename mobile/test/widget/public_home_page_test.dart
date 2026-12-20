import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/theme/app_theme.dart';
import 'package:gso_reserve/features/auth/presentation/auth_controller.dart';
import 'package:gso_reserve/features/auth/domain/user.dart';
import 'package:gso_reserve/features/public_reservation/presentation/public_home_page.dart';

const String _heading = 'Reserve campus facilities\nand resources';
const String _subtitle =
    'Submit a reservation request, track its status, and manage event '
    'details in one place.';

class _SignedOutController extends AuthController {
  @override
  Future<AppUser?> build() async => null;
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required Size size,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [authControllerProvider.overrideWith(_SignedOutController.new)],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const PublicHomePage(),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('hero fits on a small phone without overflow', (tester) async {
    await _pumpPage(tester, size: const Size(320, 480));

    expect(tester.takeException(), isNull);
    expect(find.text(_heading), findsOneWidget);
    expect(find.text(_subtitle), findsOneWidget);

    // The subtitle must sit completely inside the purple hero, above the cards.
    final subtitleRect = tester.getRect(find.text(_subtitle));
    final cardRect = tester.getRect(find.text('Make a reservation'));
    expect(subtitleRect.bottom, lessThanOrEqualTo(cardRect.top));
  });

  testWidgets('hero fits with a larger system text scale', (tester) async {
    await _pumpPage(tester, size: const Size(360, 640), textScale: 1.6);

    expect(tester.takeException(), isNull);
    expect(find.text(_subtitle), findsOneWidget);
  });

  testWidgets('hero fits on a wide screen', (tester) async {
    await _pumpPage(tester, size: const Size(800, 1280));

    expect(tester.takeException(), isNull);
    expect(find.text(_subtitle), findsOneWidget);
  });

  testWidgets('landing page scrolls to the tracking card', (tester) async {
    await _pumpPage(tester, size: const Size(360, 640));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Track a reservation'), findsOneWidget);
    expect(find.text('Track reservation'), findsOneWidget);
  });
}
