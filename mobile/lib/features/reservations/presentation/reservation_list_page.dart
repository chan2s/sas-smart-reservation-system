import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/json.dart';
import '../../../shared/models/reservation.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';
import 'reservation_card.dart';

class ReservationListPage extends ConsumerStatefulWidget {
  const ReservationListPage({super.key, this.initialStatus});

  final String? initialStatus;

  @override
  ConsumerState<ReservationListPage> createState() =>
      _ReservationListPageState();
}

class _ReservationListPageState extends ConsumerState<ReservationListPage> {
  static const _statuses = [
    ('', 'All'),
    ('PENDING', 'Pending'),
    ('APPROVED', 'Approved'),
    ('ACTIVE', 'Active'),
    ('COMPLETED', 'Completed'),
    ('REJECTED', 'Rejected'),
    ('CANCELLED', 'Cancelled'),
    ('EXPIRED', 'Expired'),
    ('NO_SHOW', 'No-show'),
  ];

  late String _status;
  final _searchController = TextEditingController();
  String _search = '';
  int _page = 1;
  bool _loading = false;
  String? _error;
  List<Reservation> _items = const [];
  int _count = 0;
  bool _fromCache = false;
  DateTime? _fetchedAt;

  @override
  void initState() {
    super.initState();
    _status = widget.initialStatus ?? '';
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final user = ref.read(authControllerProvider).valueOrNull;
    if (user == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repo = ref.read(reservationRepositoryProvider);
      final key = 'reservations:${user.id}:$_status:$_search:$_page';
      final cached = await ref
          .read(cacheRepositoryProvider)
          .fetch<ReservationPage>(
            ownerId: user.id,
            key: key,
            fetch: () =>
                repo.list(status: _status, search: _search, page: _page),
            encode: (page) => page.toCacheJson(),
            decode: (data) => ReservationPage.fromJson(jsonMap(data)),
          );
      if (!mounted) return;
      setState(() {
        _items = cached.value.results;
        _count = cached.value.count;
        _fromCache = cached.fromCache;
        _fetchedAt = cached.fetchedAt;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  bool get _hasNext => _page * 20 < _count;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).valueOrNull;
    final isStaff = user?.isStaff ?? false;

    return Scaffold(
      appBar: AppBar(
        title: Text(isStaff ? 'Reservation queue' : 'My reservations'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: (user?.canCreateReservations ?? false)
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/reservations/new'),
              icon: const Icon(Icons.add),
              label: const Text('New'),
            )
          : null,
      body: SafeArea(
        child: Column(
          children: [
            if (_fromCache) CachedBanner(fetchedAt: _fetchedAt),
            if (isStaff)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search event, reference, requester…',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchController.clear();
                              setState(() {
                                _search = '';
                                _page = 1;
                              });
                              _load();
                            },
                          ),
                  ),
                  onSubmitted: (value) {
                    setState(() {
                      _search = value.trim();
                      _page = 1;
                    });
                    _load();
                  },
                ),
              ),
            SizedBox(
              height: 52,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                itemBuilder: (context, index) {
                  final entry = _statuses[index];
                  return ChoiceChip(
                    label: Text(entry.$2),
                    selected: _status == entry.$1,
                    onSelected: (_) {
                      setState(() {
                        _status = entry.$1;
                        _page = 1;
                      });
                      _load();
                    },
                  );
                },
                separatorBuilder: (_, __) => const SizedBox(width: 7),
                itemCount: _statuses.length,
              ),
            ),
            Expanded(
              child: _loading && _items.isEmpty
                  ? const LoadingView()
                  : _error != null && _items.isEmpty
                  ? ErrorView(message: _error!, onRetry: _load)
                  : _items.isEmpty
                  ? EmptyState(
                      icon: Icons.event_busy_outlined,
                      title: 'No reservations found',
                      message: _status.isEmpty
                          ? 'Reservations will appear here once submitted.'
                          : 'No reservations currently have this status.',
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 90),
                        children: [
                          for (final reservation in _items)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: ReservationCard(
                                reservation: reservation,
                                showRequester: isStaff,
                              ),
                            ),
                          if (_count > 20)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                TextButton(
                                  onPressed: _page > 1
                                      ? () {
                                          setState(() => _page--);
                                          _load();
                                        }
                                      : null,
                                  child: const Text('Previous'),
                                ),
                                Text(
                                  'Page $_page of ${(_count / 20).ceil()}',
                                  style: TextStyle(
                                    color: Colors.grey.shade600,
                                    fontSize: 12,
                                  ),
                                ),
                                TextButton(
                                  onPressed: _hasNext
                                      ? () {
                                          setState(() => _page++);
                                          _load();
                                        }
                                      : null,
                                  child: const Text('Next'),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
