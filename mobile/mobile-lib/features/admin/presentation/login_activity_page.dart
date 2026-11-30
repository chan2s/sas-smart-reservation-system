import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/admin.dart';
import '../../../shared/providers.dart';

class LoginActivityPage extends ConsumerStatefulWidget {
  const LoginActivityPage({super.key});

  @override
  ConsumerState<LoginActivityPage> createState() => _LoginActivityPageState();
}

class _LoginActivityPageState extends ConsumerState<LoginActivityPage> {
  final _search = TextEditingController();
  String _term = '';
  int _page = 1;
  bool _loading = true;
  String? _error;
  Paged<LoginActivityEntry>? _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final data = await ref
          .read(adminRepositoryProvider)
          .loginActivity(search: _term, page: _page);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Login activity'),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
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
                  hintText: 'Search user, email or IP…',
                  prefixIcon: Icon(Icons.search),
                ),
                onSubmitted: (value) {
                  setState(() {
                    _term = value.trim();
                    _page = 1;
                  });
                  _load();
                },
              ),
            ),
            Expanded(
              child: _loading
                  ? const LoadingView()
                  : _error != null
                  ? ErrorView(message: _error!, onRetry: _load)
                  : (_data?.results.isEmpty ?? true)
                  ? const EmptyState(title: 'No sign-in activity found')
                  : ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: _data!.results.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 7),
                      itemBuilder: (context, index) {
                        final entry = _data!.results[index];
                        return Card(
                          child: ListTile(
                            leading: const Icon(Icons.login),
                            title: Text(
                              entry.userName.isEmpty
                                  ? entry.email
                                  : entry.userName,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              '${entry.email}\n'
                              '${entry.methodLabel} • '
                              '${AppTime.dateTime(entry.createdAt)}'
                              '${entry.ipAddress == null ? '' : ' • ${entry.ipAddress}'}',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            isThreeLine: true,
                          ),
                        );
                      },
                    ),
            ),
            if (_data != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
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
                      'Page $_page • ${_data!.count} total',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    TextButton(
                      onPressed: _data!.hasMore
                          ? () {
                              setState(() => _page++);
                              _load();
                            }
                          : null,
                      child: const Text('Next'),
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
