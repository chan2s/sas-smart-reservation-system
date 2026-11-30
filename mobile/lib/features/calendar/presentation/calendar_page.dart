import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

final _calendarProvider = FutureProvider.autoDispose
    .family<List<Map<String, dynamic>>, ({String start, String end})>(
      (ref, range) => ref
          .watch(catalogRepositoryProvider)
          .calendar(start: range.start, end: range.end),
    );

class CalendarPage extends ConsumerStatefulWidget {
  const CalendarPage({super.key});

  @override
  ConsumerState<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends ConsumerState<CalendarPage> {
  late DateTime _month;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
  }

  @override
  Widget build(BuildContext context) {
    final start = AppTime.apiDate(_month);
    final end = AppTime.apiDate(DateTime(_month.year, _month.month + 1, 0));
    final key = (start: start, end: end);
    final events = ref.watch(_calendarProvider(key));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Calendar'),
        actions: [
          IconButton(
            onPressed: () => setState(
              () => _month = DateTime(_month.year, _month.month - 1),
            ),
            icon: const Icon(Icons.chevron_left),
          ),
          Center(
            child: Text(
              '${_month.month.toString().padLeft(2, '0')}/${_month.year}',
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          IconButton(
            onPressed: () => setState(
              () => _month = DateTime(_month.year, _month.month + 1),
            ),
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: events,
          onRefresh: () async {
            ref.invalidate(_calendarProvider);
            await ref.read(_calendarProvider(key).future);
          },
          emptyCheck: (list) => list.isEmpty,
          empty: EmptyState(
            icon: Icons.calendar_month_outlined,
            title: 'No events this month',
            message: 'Reservations scheduled in this month will appear here.',
            action: OutlinedButton(
              onPressed: () => setState(() => _month = DateTime.now()),
              child: const Text('This month'),
            ),
          ),
          builder: (list) {
            final sorted = [...list]
              ..sort(
                (a, b) => (a['start'] ?? '').toString().compareTo(
                  (b['start'] ?? '').toString(),
                ),
              );
            String? lastDate;
            return RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(_calendarProvider);
                await ref.read(_calendarProvider(key).future);
              },
              child: ListView(
                padding: const EdgeInsets.all(14),
                children: [
                  for (final event in sorted) ...[
                    if (lastDate !=
                        (event['start'] ?? '').toString().split('T').first)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8),
                        child: Text(
                          AppTime.dateLong(
                            (event['start'] ?? '').toString().split('T').first,
                          ),
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    Builder(
                      builder: (context) {
                        final startValue = (event['start'] ?? '')
                            .toString()
                            .split('T');
                        lastDate = startValue.first;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            onTap: event['id'] == null
                                ? null
                                : () => context.push(
                                    '/reservations/${event['id']}',
                                  ),
                            leading: Container(
                              width: 46,
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              decoration: BoxDecoration(
                                color: const Color(
                                  0xFF0E6B4F,
                                ).withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    AppTime.time12(
                                      startValue.length > 1
                                          ? startValue[1]
                                          : '',
                                    ),
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFF0E6B4F),
                                    ),
                                  ),
                                  Text(
                                    event['status_label']?.toString() ?? '',
                                    style: const TextStyle(fontSize: 8),
                                  ),
                                ],
                              ),
                            ),
                            title: Text(
                              event['title']?.toString() ??
                                  event['event_name']?.toString() ??
                                  'Reservation',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                            subtitle: Text(
                              '${event['facility'] ?? ''} • '
                              '${event['requester'] ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            trailing: event['status'] == null
                                ? null
                                : StatusChip(
                                    status: event['status'].toString(),
                                    label: event['status_label']?.toString(),
                                  ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
