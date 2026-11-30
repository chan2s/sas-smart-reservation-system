import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/theme/app_theme.dart';
import 'package:gso_reserve/features/reservations/presentation/reservation_card.dart';
import 'package:gso_reserve/shared/models/reservation.dart';

void main() {
  testWidgets('reservation card shows status, venue and schedule', (
    tester,
  ) async {
    final reservation = Reservation.fromJson({
      'id': 5,
      'reservation_id': 'GSO-2026-000005',
      'event_name': 'Research Conference',
      'facility': 'University Gymnasium',
      'date': '2026-12-04',
      'start_time': '08:00:00',
      'end_time': '12:00:00',
      'status': 'PENDING',
      'status_label': 'Pending',
      'organization': 'CAS',
      'changes_requested': true,
    });

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: ReservationCard(
              reservation: reservation,
              showRequester: true,
            ),
          ),
        ),
      ),
    );

    expect(find.text('GSO-2026-000005'), findsOneWidget);
    expect(find.text('Research Conference'), findsOneWidget);
    expect(find.text('University Gymnasium'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('CAS'), findsOneWidget);
    expect(
      find.text('GSO requested changes. Review and resubmit.'),
      findsOneWidget,
    );
  });
}
