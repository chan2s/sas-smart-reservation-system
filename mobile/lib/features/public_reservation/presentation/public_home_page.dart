import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../auth/presentation/auth_controller.dart';

class PublicHomePage extends ConsumerWidget {
  const PublicHomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            backgroundColor: AppTheme.brandDark,
            foregroundColor: Colors.white,
            actions: [
              if (user == null)
                TextButton(
                  onPressed: () => context.go('/login'),
                  child: const Text(
                    'Sign in',
                    style: TextStyle(color: Colors.white),
                  ),
                )
              else
                TextButton(
                  onPressed: () => context.go('/dashboard'),
                  child: const Text(
                    'Dashboard',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              const SizedBox(width: 8),
            ],
          ),
          // The hero sizes to its own text, so small screens and large text
          // scales scroll instead of clipping. Its gradient starts at the app
          // bar colour, so the two read as one purple header.
          const SliverToBoxAdapter(child: _HeroBanner()),
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                _ActionCard(
                  icon: Icons.add_business_rounded,
                  title: 'Make a reservation',
                  subtitle:
                      'Internal NORSU offices and external organizations can '
                      'request a facility without creating an account.',
                  buttonLabel: 'Start reservation',
                  onPressed: () => context.push('/reserve'),
                ),
                const SizedBox(height: 12),
                _ActionCard(
                  icon: Icons.search_rounded,
                  title: 'Track a reservation',
                  subtitle:
                      'Check the status of a submitted request using its '
                      'reference number. Edit pending details or request a new '
                      'schedule with an email code.',
                  buttonLabel: 'Track reservation',
                  onPressed: () => context.push('/track'),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.info_outline, color: AppTheme.brand),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Before you reserve',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final line in const [
                          'Reservations start no earlier than 8:00 AM.',
                          'Requests are reviewed by GSU staff before approval.',
                          'External requests may be subject to rental fees '
                              'computed by the GSU Office.',
                          'Only approved reservations block a facility schedule.',
                        ])
                          Padding(
                            padding: const EdgeInsets.only(bottom: 7),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.only(top: 5),
                                  child: Icon(
                                    Icons.circle,
                                    size: 5,
                                    color: AppTheme.brand,
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Text(
                                    line,
                                    style: TextStyle(
                                      color: Colors.grey.shade700,
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => context.push('/login'),
                  icon: const Icon(Icons.lock_outline),
                  label: Text(
                    user == null ? 'Sign in to your account' : 'Open dashboard',
                  ),
                ),
                const SizedBox(height: 28),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

/// Purple gradient hero of the public landing page.
///
/// It takes the height its text needs at the current width, screen height, and
/// text scale, so no part of it is ever clipped.
class _HeroBanner extends StatelessWidget {
  const _HeroBanner();

  static const double _horizontalPadding = 22;
  static const double _topPadding = 24;
  static const double _bottomPadding = 24;
  static const double _maxContentWidth = 560;

  static const TextStyle _badgeStyle = TextStyle(
    color: Colors.white,
    fontSize: 11,
    fontWeight: FontWeight.w800,
    letterSpacing: 1.1,
  );
  static const TextStyle _headingStyle = TextStyle(
    color: Colors.white,
    fontSize: 27,
    height: 1.15,
    fontWeight: FontWeight.w900,
  );
  static const TextStyle _subtitleStyle = TextStyle(
    color: Colors.white70,
    fontSize: 13.5,
    height: 1.4,
  );

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.brandDark, AppTheme.brand],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          _horizontalPadding,
          _topPadding,
          _horizontalPadding,
          _bottomPadding,
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text('NORSU GSU', style: _badgeStyle),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Reserve campus facilities\nand resources',
                  style: _headingStyle,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Submit a reservation request, track its status, and manage '
                  'event details in one place.',
                  style: _subtitleStyle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String buttonLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.brand.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: AppTheme.brand),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 5),
            Text(
              subtitle,
              style: TextStyle(color: Colors.grey.shade700, height: 1.4),
            ),
            const SizedBox(height: 14),
            // The button keeps its label on one line and wraps instead of
            // squeezing the card text on narrow screens.
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                onPressed: onPressed,
                child: Text(buttonLabel, textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
