import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/backend.dart';
import 'core/crash_reporting.dart';
import 'features/first_run/first_run.dart';
import 'features/photos/work_links.dart';
import 'features/presence/presence_writer.dart';
import 'features/push/push_settings.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Portrait-only — the layouts are designed for portrait (the iOS
  // UISupportedInterfaceOrientations enforces it at the OS level too).
  await SystemChrome.setPreferredOrientations(
    const [DeviceOrientation.portraitUp],
  );

  // Bring up Firebase and ensure there's always a user: a guest (anonymous)
  // session if no one is signed in, so data always has a home and can later be
  // upgraded in place to a permanent account. On any failure we fall through to
  // the local backend so the app still runs; tests never initialise Firebase.
  var initialized = false;
  // An account already here before this launch signs anyone in: someone
  // who has opened Sondr before, not a fresh install. Onboarding is for the
  // second; "What's new" for the first.
  var accountBeforeLaunch = false;
  if (kUseFirebase) {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      // First, so anything that fails from here on is reported.
      await startCrashReporting();
      accountBeforeLaunch = FirebaseAuth.instance.currentUser != null;
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously();
      }
      initialized = true;
    } catch (e) {
      debugPrint('Firebase unavailable, using local backend: $e');
    }
  }

  final container = ProviderContainer(
    overrides: [
      if (initialized) firebaseInitializedProvider.overrideWithValue(true),
      accountBeforeLaunchProvider.overrideWithValue(accountBeforeLaunch),
    ],
  );
  // "In a session", for friends, kept in step for the app's whole life.
  // Held here rather than by a widget: a widget's providers pause while a
  // route covers it, and Stop deletes the record under the camera.
  container.listen(presenceWriterProvider, (_, _) {});
  // Older shares linked to their posts, once, behind everything.
  container.listen(workLinksProvider, (_, _) {});
  // This phone's push token kept on the account while iOS allows it.
  container.listen(pushRegistrarProvider, (_, _) {});
  runApp(
    UncontrolledProviderScope(container: container, child: const SondrApp()),
  );
}
