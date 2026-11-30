import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/admin.dart';
import '../../../shared/providers.dart';

class UserManagementPage extends ConsumerStatefulWidget {
  const UserManagementPage({super.key});

  @override
  ConsumerState<UserManagementPage> createState() => _UserManagementPageState();
}

class _UserManagementPageState extends ConsumerState<UserManagementPage> {
  final _search = TextEditingController();
  String _term = '';
  bool _loading = true;
  String? _error;
  Paged<AdminUser>? _page;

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
      final page = await ref.read(adminRepositoryProvider).users(search: _term);
      if (!mounted) return;
      setState(() {
        _page = page;
        _loading = false;
        _error = null;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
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

  Future<void> _create() async {
    final username = TextEditingController();
    final email = TextEditingController();
    final firstName = TextEditingController();
    final lastName = TextEditingController();
    var role = 'REQUESTER';
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Create account'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: username,
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: firstName,
                  decoration: const InputDecoration(labelText: 'First name'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: lastName,
                  decoration: const InputDecoration(labelText: 'Last name'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: const [
                    DropdownMenuItem(
                      value: 'REQUESTER',
                      child: Text('Requester'),
                    ),
                    DropdownMenuItem(value: 'STAFF', child: Text('GSO staff')),
                    DropdownMenuItem(
                      value: 'ADMIN',
                      child: Text('Administrator'),
                    ),
                    DropdownMenuItem(
                      value: 'ASSISTANT_CAMPUS_DIRECTOR_ADMIN_FINANCE',
                      child: Text('Assistant campus director (finance)'),
                    ),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => role = value ?? role),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'A one-time temporary password is generated and shown once.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (created == true) {
      try {
        final result = await ref.read(adminRepositoryProvider).createUser({
          'username': username.text.trim(),
          'email': email.text.trim(),
          'first_name': firstName.text.trim(),
          'last_name': lastName.text.trim(),
          'role': role,
        });
        final temp = result['temporary_password']?.toString();
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Account created'),
            content: SelectableText(
              temp == null || temp.isEmpty
                  ? 'The account was created.'
                  : 'Temporary password (shown once):\n\n$temp',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Done'),
              ),
            ],
          ),
        );
        await _load();
      } catch (error) {
        if (mounted) showErrorSnack(context, error);
      }
    }
    username.dispose();
    email.dispose();
    firstName.dispose();
    lastName.dispose();
  }

  Future<void> _manage(AdminUser user) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                user.displayName,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text('${user.username} • ${user.roleLabel}'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: const Text('Change role'),
              onTap: () => Navigator.pop(sheetContext, 'role'),
            ),
            ListTile(
              leading: Icon(
                user.isActive
                    ? Icons.pause_circle_outline
                    : Icons.play_circle_outline,
              ),
              title: Text(
                user.isActive ? 'Deactivate account' : 'Activate account',
              ),
              onTap: () => Navigator.pop(sheetContext, 'status'),
            ),
            ListTile(
              leading: const Icon(Icons.password),
              title: const Text('Reset password'),
              onTap: () => Navigator.pop(sheetContext, 'password'),
            ),
            if (!user.isProtected)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text(
                  'Delete account',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () => Navigator.pop(sheetContext, 'delete'),
              ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    try {
      switch (action) {
        case 'role':
          final role = await _pickRole(user);
          if (role == null) return;
          await ref.read(adminRepositoryProvider).updateUser(user.id, {
            'role': role,
          });
          if (mounted) showInfoSnack(context, 'Role updated.');
        case 'status':
          final confirmed = await confirmAction(
            context,
            title: user.isActive ? 'Deactivate account?' : 'Activate account?',
            message: user.isActive
                ? 'The user keeps read-only access until reactivated.'
                : 'The user will be able to use the app normally.',
            confirmLabel: user.isActive ? 'Deactivate' : 'Activate',
            destructive: user.isActive,
          );
          if (!confirmed) return;
          await ref
              .read(adminRepositoryProvider)
              .setStatus(user.id, !user.isActive);
          if (mounted) showInfoSnack(context, 'Account status updated.');
        case 'password':
          final result = await ref
              .read(adminRepositoryProvider)
              .resetPassword(user.id);
          final temp = result['temporary_password']?.toString();
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Password reset'),
              content: SelectableText(
                temp == null || temp.isEmpty
                    ? 'The password was updated.'
                    : 'Temporary password (shown once):\n\n$temp',
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Done'),
                ),
              ],
            ),
          );
        case 'delete':
          final confirmed = await confirmAction(
            context,
            title: 'Delete account?',
            message:
                'The account is removed and reservation ownership is anonymized. '
                'This cannot be undone.',
            confirmLabel: 'Delete',
            destructive: true,
          );
          if (!confirmed) return;
          await ref.read(adminRepositoryProvider).deleteUser(user.id);
          if (mounted) showInfoSnack(context, 'Account deleted.');
      }
      await _load();
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    }
  }

  Future<String?> _pickRole(AdminUser user) async {
    var role = user.role;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Change role'),
          content: DropdownButtonFormField<String>(
            initialValue: role,
            decoration: const InputDecoration(labelText: 'Role'),
            items: const [
              DropdownMenuItem(value: 'REQUESTER', child: Text('Requester')),
              DropdownMenuItem(value: 'STAFF', child: Text('GSO staff')),
              DropdownMenuItem(value: 'ADMIN', child: Text('Administrator')),
              DropdownMenuItem(
                value: 'ASSISTANT_CAMPUS_DIRECTOR_ADMIN_FINANCE',
                child: Text('Assistant campus director (finance)'),
              ),
            ],
            onChanged: (value) => setDialogState(() => role = value ?? role),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, role),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('User management'),
        actions: [
          IconButton(
            onPressed: _create,
            icon: const Icon(Icons.person_add_alt),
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
                  hintText: 'Search username, name or email…',
                  prefixIcon: Icon(Icons.search),
                ),
                onSubmitted: (value) {
                  setState(() => _term = value.trim());
                  _load();
                },
              ),
            ),
            Expanded(
              child: _loading
                  ? const LoadingView()
                  : _error != null
                  ? ErrorView(message: _error!, onRetry: _load)
                  : (_page?.results.isEmpty ?? true)
                  ? const EmptyState(title: 'No accounts found')
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: _page!.results.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 7),
                        itemBuilder: (context, index) {
                          final user = _page!.results[index];
                          return Card(
                            child: ListTile(
                              onTap: () => _manage(user),
                              leading: CircleAvatar(
                                backgroundColor: user.isActive
                                    ? const Color(
                                        0xFF0E6B4F,
                                      ).withValues(alpha: 0.1)
                                    : Colors.red.withValues(alpha: 0.1),
                                child: Text(
                                  user.displayName.isEmpty
                                      ? '?'
                                      : user.displayName
                                            .substring(0, 1)
                                            .toUpperCase(),
                                  style: TextStyle(
                                    color: user.isActive
                                        ? const Color(0xFF0E6B4F)
                                        : Colors.red,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              title: Text(
                                user.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${user.username} • ${user.roleLabel}${user.isActive ? '' : ' • inactive'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(Icons.more_vert),
                            ),
                          );
                        },
                      ),
                    ),
            ),
            if (_page != null && _page!.count > 20)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  'Showing ${_page!.results.length} of ${_page!.count} accounts. '
                  'Refine the search to narrow results.',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
