import 'package:flutter/material.dart';

import '../../../core/widgets/ui.dart';

class ApprovalLetterAdminPage extends StatelessWidget {
  const ApprovalLetterAdminPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Approval letter settings')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const EmptyState(
              icon: Icons.article_outlined,
              title: 'Manage template on the web',
              message:
                  'The approval-letter template editor uses a rich-text document '
                  'format and version history designed for the web application. '
                  'Mobile parity for this administrative screen is intentionally '
                  'deferred; reservations and generated documents are unaffected.',
            ),
            const SizedBox(height: 14),
            SectionCard(
              title: 'What remains available in the app',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final line in const [
                    'Staff can generate, preview and download the external '
                        'approval letter from a reservation.',
                    'Staff can resend the approval email and regenerate a '
                        'document.',
                    'Internal GSO and CAS routing letters are available from '
                        'the reservation detail screen.',
                    'Template signatory, wording and version restore remain web-only.',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '• $line',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
