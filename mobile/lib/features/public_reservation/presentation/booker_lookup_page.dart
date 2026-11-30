import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/otp_dialog.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class BookerLookupPage extends ConsumerStatefulWidget {
  const BookerLookupPage({super.key});

  @override
  ConsumerState<BookerLookupPage> createState() => _BookerLookupPageState();
}

class _BookerLookupPageState extends ConsumerState<BookerLookupPage> {
  final _phone = TextEditingController();
  bool _loading = false;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    final phone = _phone.text.trim();
    if (!RegExp(
      r'^(09\d{9}|\+639\d{9}|639\d{9})$',
    ).hasMatch(phone.replaceAll(RegExp(r'[\s\-()]'), ''))) {
      showInfoSnack(
        context,
        'Enter a valid Philippine mobile number.',
        error: true,
      );
      return;
    }
    setState(() => _loading = true);
    try {
      final repo = ref.read(publicRepositoryProvider);
      final challenge = await repo.bookerLookup(phone);
      if (!mounted) return;
      Map<String, dynamic>? result;
      final verified = await showOtpDialog(
        context,
        title: 'Verify returning booker',
        challenge: OtpChallenge(
          session: challenge.session,
          expiresAt: challenge.expiresAt,
          resendAvailableAt: challenge.resendAvailableAt,
          emailHint: challenge.emailHint,
        ),
        onResend: () async {
          final next = await repo.bookerResend(challenge.session);
          return OtpChallenge(
            session: next.session,
            expiresAt: next.expiresAt,
            resendAvailableAt: next.resendAvailableAt,
            emailHint: next.emailHint,
          );
        },
        onVerify: (otp, session) async {
          final details = await repo.bookerVerify(session, otp);
          result = {'session': details.session, 'details': details.values};
        },
      );
      if (!mounted) return;
      if (verified && result != null) {
        context.pop(result);
      }
    } on ApiException catch (error) {
      if (mounted) showInfoSnack(context, error.message, error: true);
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Returning booker')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.history_rounded, size: 52),
              const SizedBox(height: 12),
              const Text(
                'Load your saved details',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              Text(
                'Enter the mobile number used on a previous reservation. For '
                'privacy, details are only released after a code sent to the '
                'email address on file is verified.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade700, height: 1.4),
              ),
              const SizedBox(height: 22),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Mobile number',
                  hintText: '09XXXXXXXXX',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
                onSubmitted: (_) => _lookup(),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _loading ? null : _lookup,
                child: _loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Send verification code'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
