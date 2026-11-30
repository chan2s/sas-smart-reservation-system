import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/providers.dart';

final _trendsProvider = FutureProvider.autoDispose<List<TrendPoint>>(
  (ref) => ref.watch(catalogRepositoryProvider).trends(),
);
final _utilizationProvider = FutureProvider.autoDispose<Utilization>(
  (ref) => ref.watch(catalogRepositoryProvider).utilization(),
);
final _insightsProvider = FutureProvider.autoDispose<Insights>(
  (ref) => ref.watch(catalogRepositoryProvider).insights(),
);

class AnalyticsPage extends ConsumerWidget {
  const AnalyticsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(dashboardProvider);
    final trends = ref.watch(_trendsProvider);
    final utilization = ref.watch(_utilizationProvider);
    final insights = ref.watch(_insightsProvider);

    Future<void> refresh() async {
      ref.invalidate(dashboardProvider);
      ref.invalidate(_trendsProvider);
      ref.invalidate(_utilizationProvider);
      ref.invalidate(_insightsProvider);
      await ref.read(_trendsProvider.future);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Analytics'),
        actions: [
          IconButton(onPressed: refresh, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              summary.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(30),
                  child: LoadingView(),
                ),
                error: (error, _) => ErrorView(
                  message: '$error',
                  onRetry: () => ref.invalidate(dashboardProvider),
                ),
                data: (data) => Row(
                  children: [
                    Expanded(
                      child: _Metric(
                        label: 'Reservations',
                        value: '${data.totalReservations}',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Metric(
                        label: 'Pending',
                        value: '${data.pendingRequests}',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Metric(
                        label: 'Cancellation',
                        value:
                            '${(data.cancellationRate * 100).toStringAsFixed(1)}%',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Metric(
                        label: 'No-show',
                        value: '${(data.noShowRate * 100).toStringAsFixed(1)}%',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Reservation trend',
                child: trends.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => Text('$error'),
                  data: (points) {
                    final max = points.fold<int>(
                      1,
                      (value, point) =>
                          point.total > value ? point.total : value,
                    );
                    return Column(
                      children: [
                        for (final point in points)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 50,
                                  child: Text(
                                    point.label,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: LinearProgressIndicator(
                                      value: point.total / max,
                                      minHeight: 9,
                                      backgroundColor: Colors.grey.shade200,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 32,
                                  child: Text(
                                    '${point.total}',
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Utilization (30 days)',
                child: utilization.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => Text('$error'),
                  data: (data) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InfoRow(
                        label: 'Facilities',
                        value:
                            '${(data.facilityOverall * 100).toStringAsFixed(1)}%',
                        emphasis: true,
                      ),
                      InfoRow(
                        label: 'Equipment',
                        value:
                            '${(data.equipmentOverall * 100).toStringAsFixed(1)}%',
                        emphasis: true,
                      ),
                      const Divider(height: 18),
                      for (final row in data.facilities.take(6))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  row.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              Text(
                                '${(row.utilization * 100).toStringAsFixed(0)}%',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Insights',
                child: insights.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => Text('$error'),
                  data: (data) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InfoRow(
                        label: 'Cancellation rate',
                        value:
                            '${(data.cancellationRate * 100).toStringAsFixed(1)}%',
                      ),
                      InfoRow(
                        label: 'No-show rate',
                        value: '${(data.noShowRate * 100).toStringAsFixed(1)}%',
                      ),
                      const Divider(height: 18),
                      const Text(
                        'Most requested facilities',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                      for (final item in data.mostRequestedFacilities.take(5))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${item.name} — ${item.count}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      const SizedBox(height: 10),
                      const Text(
                        'Most requested equipment',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                      for (final item in data.mostRequestedEquipment.take(5))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${item.name} — ${item.quantity} units',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            Text(
              value,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: Color(0xFF0E6B4F),
              ),
            ),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }
}
