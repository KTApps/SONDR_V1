import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'debug_flags.dart';

/// Crash reporting: Firebase Crashlytics.
///
/// **What goes:** a crash's stack and the phone's model, OS and app
/// version, and one key of ours, `build_type`. **Never** the user id,
/// handle, email or anything else about the person — nothing here sets
/// one, so a report is not linked to an account (see PrivacyInfo.xcprivacy
/// and the App Privacy answers).
///
/// **When:** in a release build — the App Store's and TestFlight's, DEBUG
/// TOOLS or not. Off when the app runs from Xcode or `flutter run` (debug
/// mode), so a developer's own crashes never reach the dashboard.

/// Whether reports are collected: never in debug mode.
bool crashCollectionEnabled({bool debugMode = kDebugMode}) => !debugMode;

/// The `build_type` key: which kind of build a crash came from, so a
/// TestFlight crash can be told from a store one.
String crashBuildType({bool debugTools = kDebugTools}) =>
    debugTools ? 'debug_tools' : 'store';

/// Turn it on and route every uncaught error to it: Flutter's own (a
/// build, layout or paint failure) and the rest (an async error nobody
/// awaited). Called once Firebase is up; a failure here costs crash
/// reports, never the launch.
Future<void> startCrashReporting() async {
  try {
    final crashlytics = FirebaseCrashlytics.instance;
    await crashlytics.setCrashlyticsCollectionEnabled(crashCollectionEnabled());
    await crashlytics.setCustomKey('build_type', crashBuildType());
    FlutterError.onError = (details) {
      // Still printed, as Flutter does by default.
      FlutterError.presentError(details);
      crashlytics.recordFlutterFatalError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      crashlytics.recordError(error, stack, fatal: true);
      return true;
    };
  } catch (e) {
    debugPrint('SONDR crash reporting unavailable: $e');
  }
}

/// A real native crash, for the debug panel's "Send a test crash": the app
/// closes at once, and the report goes up on the next launch. A seam, so
/// the panel's test can press the button without closing the test.
final testCrashProvider = Provider<void Function()>(
  (ref) => () => FirebaseCrashlytics.instance.crash(),
);
