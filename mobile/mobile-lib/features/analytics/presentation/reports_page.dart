import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:open_filex/open_filex.dart';

import '../../../core/widgets/ui.dart';
import '../../../shared/models/dashboard.dart';
import '../../../shared/providers.dart';

final _reportsProvider = FutureProvider.autoDispose<List<ReportDefinition>>(
  (ref) => ref.watch(catalogRepositoryProvider).reports(),
);

final _reportDetailProvider = FutureProvider.autoDispose
    .family<ReportDetail, String>(
      (ref, slug) => ref.watch(catalogRepositoryProvider).report(slug),
    );

class ReportsPage extends ConsumerWidget {
  const ReportsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reports = ref.watch(_reportsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reports'),
        actions: [
          IconButton(
            onPressed: () => ref.invalidate(_reportsProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: reports,
          emptyCheck: (list) => list.isEmpty,
          empty: const EmptyState(title: 'No reports available'),
          onRefresh: () async {
            ref.invalidate(_reportsProvider);
            await ref.read(_reportsProvider.future);
          },
          builder: (list) => ListView.separated(
            padding: const EdgeInsets.all(14),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(height: 9),
            itemBuilder: (context, index) {
              final report = list[index];
              return Card(
                child: ListTile(
                  onTap: () => context.push('/reports/${report.slug}'),
                  leading: const Icon(Icons.table_chart_outlined),
                  title: Text(
                    report.title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    report.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class ReportDetailPage extends ConsumerStatefulWidget {
  const ReportDetailPage({super.key, required this.slug});

  final String slug;

  @override
  ConsumerState<ReportDetailPage> createState() => _ReportDetailPageState();
}

class _ReportDetailPageState extends ConsumerState<ReportDetailPage> {
  bool _exporting = false;

  Future<void> _export(String format) async {
    setState(() => _exporting = true);
    try {
      final file = await ref
          .read(catalogRepositoryProvider)
          .exportReport(widget.slug, format);
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done && mounted) {
        showInfoSnack(context, 'Saved to ${file.path}');
      }
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = ref.watch(_reportDetailProvider(widget.slug));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Report'),
        actions: [
          PopupMenuButton<String>(
            enabled: !_exporting,
            onSelected: _export,
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'csv', child: Text('Export CSV')),
              PopupMenuItem(value: 'xlsx', child: Text('Export XLSX')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncView(
          value: report,
          onRefresh: () async {
            ref.invalidate(_reportDetailProvider(widget.slug));
            await ref.read(_reportDetailProvider(widget.slug).future);
          },
          builder: (detail) => ListView(
            padding: const EdgeInsets.all(14),
            children: [
              if (_exporting) const LinearProgressIndicator(),
              SectionCard(
                title: detail.title,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(detail.description),
                    const SizedBox(height: 6),
                    Text(
                      '${detail.count} row${detail.count == 1 ? '' : 's'}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (detail.headers.isEmpty)
                const EmptyState(title: 'No preview data')
              else
                SectionCard(
                  title: 'Preview',
                  padding: const EdgeInsets.all(8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingTextStyle: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 11.5,
                      ),
                      dataTextStyle: const TextStyle(fontSize: 11),
                      columns: detail.headers
                          .map((header) => DataColumn(label: Text(header)))
                          .toList(),
                      rows: detail.rows
                          .take(100)
                          .map(
                            (row) => DataRow(
                              cells: row
                                  .map((cell) => DataCell(Text(cell)))
                                  .toList(),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ),
              if (detail.rows.length > 100)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Showing the first 100 rows. Export for the full report.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
