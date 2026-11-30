import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/providers.dart';

class PublicTrackPage extends ConsumerStatefulWidget {
  const PublicTrackPage({super.key});

  @override
  ConsumerState<PublicTrackPage> createState() => _PublicTrackPageState();
}

class _PublicTrackPageState extends ConsumerState<PublicTrackPage> {
  final _reference = TextEditingController();
  bool _loading = false;

  @override
  void dispose() {
    _reference.dispose();
    super.dispose();
  }

  Future<void> _track() async {
    final reference = _reference.text.trim();
    if (reference.isEmpty) {
      showInfoSnack(context, 'Enter your reservation reference.', error: true);
      return;
    }
    setState(() => _loading = true);
    try {
      await ref.read(publicRepositoryProvider).track(reference);
      if (!mounted) return;
      context.push('/track/${Uri.encodeComponent(reference)}');
    } on ApiException catch (error) {
      if (mounted) {
        showInfoSnack(
          context,
          error.isNotFound
              ? 'No reservation was found for that reference.'
              : error.message,
          error: true,
        );
      }
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Track reservation')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.receipt_long_outlined, size: 54),
              const SizedBox(height: 12),
              const Text(
                'Check your reservation status',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              Text(
                'Enter the reference number from your booking confirmation. '
                'Guest reservations can be edited while pending and can request '
                'a new schedule after approval using a code sent by email.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade700, height: 1.4),
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _reference,
                textCapitalization: TextCapitalization.characters,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Reservation reference',
                  hintText: 'e.g. GSO-2026-000123',
                  prefixIcon: Icon(Icons.tag),
                ),
                onSubmitted: (_) => _track(),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _loading ? null : _track,
                child: _loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Track reservation'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
