import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'screens/auth_error_screen.dart';
import 'screens/auth_loading_screen.dart';
import 'screens/parent_home_screen.dart';
import 'screens/parent_onboarding_flow.dart';
import 'services/firebase_app_check_config.dart';
import 'services/firebase_emulator_config.dart';
import 'services/parent_auth_service.dart';
import 'services/parent_fcm_service.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
  await FirebaseEmulatorConfig.configureIfEnabled();
  await FirebaseAppCheckConfig.activateForStartupSafely();

  runApp(const LisKoParentApp());
}

class LisKoParentApp extends StatefulWidget {
  const LisKoParentApp({super.key});

  @override
  State<LisKoParentApp> createState() => _LisKoParentAppState();
}

class _LisKoParentAppState extends State<LisKoParentApp> {
  final ParentAuthService _authService = ParentAuthService();
  late Future<User> _authentication;

  @override
  void initState() {
    super.initState();
    _authentication = _authService.signInAnonymouslyIfNeeded();
  }

  void _retryAuthentication() {
    setState(() {
      _authentication = _authService.signInAnonymouslyIfNeeded();
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LisKo Parent',
      debugShowCheckedModeBanner: false,
      theme: buildLisKoTheme(),
      home: FutureBuilder<User>(
        future: _authentication,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const AuthLoadingScreen();
          }

          final user = snapshot.data;
          if (snapshot.hasError || user == null) {
            return AuthErrorScreen(onRetry: _retryAuthentication);
          }

          // Initialize FCM safely once authenticated
          ParentFcmService().initializeSafely();

          return ParentLaunchGate(uid: user.uid);
        },
      ),
    );
  }
}

class ParentLaunchGate extends StatefulWidget {
  const ParentLaunchGate({
    required this.uid,
    super.key,
  });

  final String uid;

  @override
  State<ParentLaunchGate> createState() => _ParentLaunchGateState();
}

class _ParentLaunchGateState extends State<ParentLaunchGate> {
  late final Future<bool> _setupCompletedFuture;

  @override
  void initState() {
    super.initState();
    _setupCompletedFuture = _checkSetupCompleted();
  }

  Future<bool> _checkSetupCompleted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kParentSetupCompletedKey) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _setupCompletedFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const AuthLoadingScreen();
        }

        final setupCompleted = snapshot.data ?? false;
        if (setupCompleted) {
          return ParentHomeScreen(uid: widget.uid);
        }

        return ParentOnboardingFlow(uid: widget.uid);
      },
    );
  }
}
