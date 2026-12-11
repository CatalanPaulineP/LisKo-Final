import 'package:flutter/material.dart';

import '../widgets/inverted_header_scaffold.dart';

class AuthLoadingScreen extends StatelessWidget {
  const AuthLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const InvertedHeaderScaffold(
      headerHeight: 88,
      header: PageHeader(title: 'LisKo Parent'),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Preparing your account...'),
          ],
        ),
      ),
    );
  }
}
