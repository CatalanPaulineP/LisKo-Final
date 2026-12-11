import 'package:flutter/material.dart';

import '../widgets/inverted_header_scaffold.dart';
import '../widgets/ui_helpers.dart';

class AuthErrorScreen extends StatelessWidget {
  const AuthErrorScreen({required this.onRetry, super.key});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return InvertedHeaderScaffold(
      headerHeight: 88,
      header: const PageHeader(title: 'LisKo Parent'),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'We couldn’t connect to your account. Please try again.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              AppActionButton(
                label: 'Retry',
                onPressed: onRetry,
                tone: ActionButtonTone.info,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
