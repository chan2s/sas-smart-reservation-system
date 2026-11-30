import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../network/api_exception.dart';

class OtpChallenge {
  const OtpChallenge({
    required this.session,
    required this.expiresAt,
    required this.resendAvailableAt,
    this.emailHint = '',
  });

  final String session;
  final String expiresAt;
  final String resendAvailableAt;
  final String emailHint;

  factory OtpChallenge.fromJson(Map<String, dynamic> json) => OtpChallenge(
    session: (json['verification_session'] ?? '').toString(),
    expiresAt: (json['expires_at'] ?? '').toString(),
    resendAvailableAt: (json['resend_available_at'] ?? '').toString(),
    emailHint: (json['email_hint'] ?? '').toString(),
  );
}

/// Six-box numeric OTP entry with server-driven resend countdown.
///
/// The verification session lives only in this dialog's state. It is never
/// persisted and is discarded when the dialog closes.
Future<bool> showOtpDialog(
  BuildContext context, {
  required String title,
  required OtpChallenge challenge,
  required Future<OtpChallenge> Function() onResend,
  required Future<void> Function(String otp, String session) onVerify,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _OtpDialog(
      title: title,
      initialChallenge: challenge,
      onResend: onResend,
      onVerify: onVerify,
    ),
  );
  return result ?? false;
}

class _OtpDialog extends StatefulWidget {
  const _OtpDialog({
    required this.title,
    required this.initialChallenge,
    required this.onResend,
    required this.onVerify,
  });

  final String title;
  final OtpChallenge initialChallenge;
  final Future<OtpChallenge> Function() onResend;
  final Future<void> Function(String otp, String session) onVerify;

  @override
  State<_OtpDialog> createState() => _OtpDialogState();
}

class _OtpDialogState extends State<_OtpDialog> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _ticker;
  late OtpChallenge _challenge;
  bool _verifying = false;
  bool _resending = false;
  String? _error;
  int _resendSeconds = 0;
  int _expirySeconds = 0;

  @override
  void initState() {
    super.initState();
    _challenge = widget.initialChallenge;
    _startTimers();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startTimers() {
    _ticker?.cancel();
    _updateCountdowns();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(_updateCountdowns);
    });
  }

  void _updateCountdowns() {
    final now = DateTime.now();
    final resend = DateTime.tryParse(_challenge.resendAvailableAt);
    final expiry = DateTime.tryParse(_challenge.expiresAt);
    _resendSeconds = resend == null
        ? 0
        : resend.difference(now).inSeconds.clamp(0, 9999);
    _expirySeconds = expiry == null
        ? 0
        : expiry.difference(now).inSeconds.clamp(0, 9999);
  }

  Future<void> _verify() async {
    final otp = _controller.text.trim();
    if (otp.length != 6) {
      setState(() => _error = 'Enter the 6-digit code.');
      return;
    }
    setState(() {
      _verifying = true;
      _error = null;
    });
    try {
      await widget.onVerify(otp, _challenge.session);
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _controller.clear();
        _verifying = false;
      });
      _focus.requestFocus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _verifying = false;
      });
    }
  }

  Future<void> _resend() async {
    setState(() {
      _resending = true;
      _error = null;
    });
    try {
      final next = await widget.onResend();
      if (!mounted) return;
      setState(() {
        _challenge = next;
        _resending = false;
        _controller.clear();
      });
      _startTimers();
      _focus.requestFocus();
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _resending = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _resending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hint = _challenge.emailHint.isEmpty
        ? 'the email address on file'
        : _challenge.emailHint;
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'We emailed a 6-digit code to $hint.',
              style: const TextStyle(fontSize: 13.5),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              focusNode: _focus,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: 10,
              ),
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                counterText: '',
                hintText: '000000',
              ),
              onSubmitted: (_) => _verify(),
            ),
            const SizedBox(height: 10),
            if (_expirySeconds > 0)
              Text(
                'Code expires in ${_expirySeconds ~/ 60}:'
                '${(_expirySeconds % 60).toString().padLeft(2, '0')}',
                style: TextStyle(color: Colors.grey.shade600, fontSize: 12.5),
              )
            else
              const Text(
                'This code has expired. Request a new one.',
                style: TextStyle(color: Colors.red, fontSize: 12.5),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: const TextStyle(color: Colors.red, fontSize: 13),
              ),
            ],
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: (_resendSeconds > 0 || _resending) ? null : _resend,
                child: _resending
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        _resendSeconds > 0
                            ? 'Resend code in ${_resendSeconds}s'
                            : 'Resend code',
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _verifying ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _verifying ? null : _verify,
          child: _verifying
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Verify'),
        ),
      ],
    );
  }
}
