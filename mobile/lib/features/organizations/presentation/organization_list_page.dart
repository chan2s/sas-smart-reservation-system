import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/admin.dart';
import '../../../shared/models/organization.dart';
import '../../../shared/providers.dart';
import '../../auth/presentation/auth_controller.dart';

final _organizationsProvider = StreamProvider.autoDispose
    .family<Paged<Organization>, ({String search, String status})>((
      ref,
      query,
    ) {
      final user = ref.watch(authControllerProvider).valueOrNull;
      if (user == null) return const Stream<Paged<Organization>>.empty();
      return ref
          .watch(catalogRepositoryProvider)
          .watchOrganizations(
            ownerId: user.id,
            search: query.search,
            status: query.status,
          );
    });

class OrganizationListPage extends ConsumerStatefulWidget {
  const OrganizationListPage({super.key});

  @override
  ConsumerState<OrganizationListPage> createState() =>
      _OrganizationListPageState();
}

class _OrganizationListPageState extends ConsumerState<OrganizationListPage> {
  final _search = TextEditingController();
  String _term = '';
  String _status = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = (search: _term, status: _status);
    final organizations = ref.watch(_organizationsProvider(key));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Organizations'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(_organizationsProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: TextField(
                controller: _search,
                decoration: const InputDecoration(
                  hintText: 'Search organization…',
                  prefixIcon: Icon(Icons.search),
                ),
                onSubmitted: (value) => setState(() => _term = value.trim()),
              ),
            ),
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final entry in const [
                    ('', 'All'),
                    ('PENDING', 'Pending'),
                    ('APPROVED', 'Approved'),
                    ('REJECTED', 'Rejected'),
                    ('SUSPENDED', 'Suspended'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: ChoiceChip(
                        label: Text(entry.$2),
                        selected: _status == entry.$1,
                        onSelected: (_) => setState(() => _status = entry.$1),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: AsyncView(
                value: organizations,
                emptyCheck: (page) => page.results.isEmpty,
                empty: const EmptyState(
                  icon: Icons.verified_outlined,
                  title: 'No organizations found',
                ),
                onRefresh: () async {
                  ref.invalidate(_organizationsProvider);
                  await ref.read(_organizationsProvider(key).future);
                },
                builder: (page) => RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(_organizationsProvider);
                    await ref.read(_organizationsProvider(key).future);
                  },
                  child: ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: page.results.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final org = page.results[index];
                      return Card(
                        child: ListTile(
                          onTap: () => context.push('/organizations/${org.id}'),
                          leading: CircleAvatar(
                            backgroundColor: Colors.grey.shade100,
                            child: Text(
                              org.acronym.isNotEmpty
                                  ? org.acronym.substring(0, 1)
                                  : org.name.substring(0, 1),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          title: Text(
                            org.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${org.isInternal ? 'Internal' : org.organizationTypeLabel} • '
                            '${org.memberCount} members • ${org.totalReservations} reservations',
                          ),
                          trailing: StatusChip(
                            status: org.verificationStatus,
                            label: org.verificationStatusLabel,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
