import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class RegisterPage extends ConsumerStatefulWidget {
  const RegisterPage({super.key});

  @override
  ConsumerState<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends ConsumerState<RegisterPage> {
  final _formKey = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _firstName = TextEditingController();
  final _lastName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _organizationName = TextEditingController();
  final _contactPerson = TextEditingController();
  final _contactEmail = TextEditingController();
  final _contactNumber = TextEditingController();
  final _address = TextEditingController();
  final _purpose = TextEditingController();

  String _affiliation = 'NORSU_FACULTY_STAFF';
  int? _organizationId;
  String _organizationType = 'GOVERNMENT_AGENCY';
  bool _submitting = false;

  static const _organizationTypes = <String, String>{
    'GOVERNMENT_AGENCY': 'Government agency',
    'NGO': 'NGO',
    'PRIVATE_ORGANIZATION': 'Private organization',
    'COMMUNITY_ORGANIZATION': 'Community organization',
    'SCHOOL_UNIVERSITY': 'School / university',
    'OTHER': 'Other',
  };

  @override
  void dispose() {
    for (final controller in [
      _username,
      _firstName,
      _lastName,
      _email,
      _password,
      _confirm,
      _organizationName,
      _contactPerson,
      _contactEmail,
      _contactNumber,
      _address,
      _purpose,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_password.text != _confirm.text) {
      showInfoSnack(context, 'Passwords do not match.', error: true);
      return;
    }
    if (_affiliation == 'NORSU_FACULTY_STAFF' && _organizationId == null) {
      showInfoSnack(
        context,
        'Select your college, office or unit.',
        error: true,
      );
      return;
    }
    setState(() => _submitting = true);
    final payload = <String, dynamic>{
      'username': _username.text.trim(),
      'password': _password.text,
      'first_name': _firstName.text.trim(),
      'last_name': _lastName.text.trim(),
      'email': _email.text.trim(),
      'affiliation': _affiliation,
      if (_affiliation == 'NORSU_FACULTY_STAFF')
        'organization_id': _organizationId,
      if (_affiliation == 'EXTERNAL_ORGANIZATION') ...{
        'organization_name': _organizationName.text.trim(),
        'organization_type': _organizationType,
        'contact_person': _contactPerson.text.trim(),
        'contact_email': _contactEmail.text.trim(),
        'contact_number': _contactNumber.text.trim(),
        'address': _address.text.trim(),
        'purpose': _purpose.text.trim(),
      },
    };
    try {
      await ref.read(authRepositoryProvider).register(payload);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Account created'),
          content: const Text(
            'Your account is pending administrator approval. You can sign in '
            'to view information, but creating reservations is enabled after '
            'approval.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Go to sign in'),
            ),
          ],
        ),
      );
      if (mounted) context.go('/login');
    } on ApiException catch (error) {
      if (!mounted) return;
      final fields = error.fieldErrors;
      showInfoSnack(
        context,
        fields.isNotEmpty
            ? fields.entries.map((e) => '${e.key}: ${e.value}').join('\n')
            : error.message,
        error: true,
      );
    } catch (error) {
      if (!mounted) return;
      showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final internalOrganizations = ref.watch(
      defaultInternalOrganizationsProvider,
    );
    final isExternal = _affiliation == 'EXTERNAL_ORGANIZATION';

    return Scaffold(
      appBar: AppBar(title: const Text('Create account')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionCard(
                      title: 'Account',
                      child: Column(
                        children: [
                          TextFormField(
                            controller: _username,
                            decoration: const InputDecoration(
                              labelText: 'Username',
                            ),
                            validator: (value) =>
                                (value ?? '').trim().length < 3
                                ? 'Enter a username (at least 3 characters).'
                                : null,
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _firstName,
                                  decoration: const InputDecoration(
                                    labelText: 'First name',
                                  ),
                                  validator: (value) =>
                                      (value ?? '').trim().isEmpty
                                      ? 'Required'
                                      : null,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextFormField(
                                  controller: _lastName,
                                  decoration: const InputDecoration(
                                    labelText: 'Last name',
                                  ),
                                  validator: (value) =>
                                      (value ?? '').trim().isEmpty
                                      ? 'Required'
                                      : null,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: _email,
                            keyboardType: TextInputType.emailAddress,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                            ),
                            validator: (value) {
                              final text = (value ?? '').trim();
                              if (!text.contains('@') || !text.contains('.')) {
                                return 'Enter a valid email address.';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: _password,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'Password',
                            ),
                            validator: (value) => (value ?? '').length < 8
                                ? 'Use at least 8 characters.'
                                : null,
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: _confirm,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'Confirm password',
                            ),
                            validator: (value) => value != _password.text
                                ? 'Passwords do not match.'
                                : null,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SectionCard(
                      title: 'Affiliation',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: _affiliation,
                            decoration: const InputDecoration(
                              labelText: 'I am affiliated as',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'NORSU_FACULTY_STAFF',
                                child: Text('NORSU faculty / staff'),
                              ),
                              DropdownMenuItem(
                                value: 'EXTERNAL_ORGANIZATION',
                                child: Text('External organization'),
                              ),
                            ],
                            onChanged: (value) {
                              if (value == null) return;
                              setState(() {
                                _affiliation = value;
                                _organizationId = null;
                              });
                            },
                          ),
                          const SizedBox(height: 12),
                          if (!isExternal)
                            internalOrganizations.when(
                              loading: () => const LinearProgressIndicator(),
                              error: (error, _) => Text(
                                'Could not load campus organizations: $error',
                                style: const TextStyle(color: Colors.red),
                              ),
                              data: (organizations) =>
                                  DropdownButtonFormField<int>(
                                    initialValue: _organizationId,
                                    isExpanded: true,
                                    decoration: const InputDecoration(
                                      labelText: 'College / office / unit',
                                    ),
                                    items: organizations
                                        .map(
                                          (org) => DropdownMenuItem(
                                            value: org.id,
                                            child: Text(
                                              org.displayName,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (value) =>
                                        setState(() => _organizationId = value),
                                  ),
                            ),
                          if (isExternal) ...[
                            TextFormField(
                              controller: _organizationName,
                              decoration: const InputDecoration(
                                labelText: 'Organization name',
                              ),
                              validator: (value) =>
                                  isExternal && (value ?? '').trim().isEmpty
                                  ? 'Required'
                                  : null,
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              initialValue: _organizationType,
                              decoration: const InputDecoration(
                                labelText: 'Organization type',
                              ),
                              items: _organizationTypes.entries
                                  .map(
                                    (entry) => DropdownMenuItem(
                                      value: entry.key,
                                      child: Text(entry.value),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (value) => setState(
                                () => _organizationType =
                                    value ?? _organizationType,
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _contactPerson,
                              decoration: const InputDecoration(
                                labelText: 'Contact person',
                              ),
                              validator: (value) =>
                                  isExternal && (value ?? '').trim().isEmpty
                                  ? 'Required'
                                  : null,
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _contactEmail,
                              keyboardType: TextInputType.emailAddress,
                              decoration: const InputDecoration(
                                labelText: 'Contact email',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _contactNumber,
                              keyboardType: TextInputType.phone,
                              decoration: const InputDecoration(
                                labelText: 'Contact number',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _address,
                              decoration: const InputDecoration(
                                labelText: 'Address',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _purpose,
                              maxLines: 2,
                              decoration: const InputDecoration(
                                labelText: 'Purpose',
                              ),
                            ),
                          ],
                          if (!isExternal &&
                              internalOrganizations.hasValue &&
                              internalOrganizations.value!.isEmpty)
                            const Padding(
                              padding: EdgeInsets.only(top: 10),
                              child: Text(
                                'No campus organizations are published. Contact GSU.',
                                style: TextStyle(color: Colors.red),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Create account'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: () => context.go('/login'),
                      child: const Text('I already have an account'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
