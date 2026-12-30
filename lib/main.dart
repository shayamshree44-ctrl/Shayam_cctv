
import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'app_error_handler.dart';
import 'camera_mode_screen.dart';
import 'playback_screen.dart';
import 'viewer_pair_screen.dart';

List<dynamic> cameras = [];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  AppErrorHandler.install();

  runZonedGuarded(() async {
    String? firebaseError;

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
    } catch (e, stack) {
      firebaseError = e.toString();

      AppErrorHandler.report(
        'FIREBASE_INIT_FAILED',
        'Firebase शुरू नहीं हुआ: $e',
        stack.toString(),
      );

      debugPrint('FIREBASE INITIALIZATION ERROR: $e');
    }

    runApp(ShyamCCTVApp(firebaseError: firebaseError));
  }, (error, stack) {
    AppErrorHandler.report(
      'UNHANDLED_APP_ERROR',
      error.toString(),
      stack.toString(),
    );
  });
}

class ShyamCCTVApp extends StatelessWidget {
  final String? firebaseError;

  const ShyamCCTVApp({super.key, this.firebaseError});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SHYAM CCTV',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      builder: (context, child) {
        return AppErrorOverlay(
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: firebaseError != null
          ? FirebaseErrorScreen(error: firebaseError!)
          : const HomeScreen(),
    );
  }
}

class FirebaseErrorScreen extends StatelessWidget {
  final String error;

  const FirebaseErrorScreen({super.key, required this.error});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Firebase Error')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: SelectableText(
            'Firebase शुरू नहीं हुआ।\n\n$error',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('SHYAM CCTV')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const CameraModeScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.videocam),
              label: const Text('Camera Mode'),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const ViewerPairScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Live Pair (QR Scan)'),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const PlaybackListScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.video_library),
              label: const Text('Playback Recordings'),
            ),
          ],
        ),
      ),
    );
  }
}
