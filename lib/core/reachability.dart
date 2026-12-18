import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// How long the look may take before it is taken as "no".
const Duration kReachableWait = Duration(seconds: 2);

/// Whether the phone can reach anything at all, asked the cheapest way
/// there is: a name lookup. With no network it fails at once, which is the
/// point — it is asked before something that would otherwise wait for a
/// connection without ever saying so.
///
/// "Yes" is not a promise the next request lands; "no" is reliable.
Future<bool> looksOnline() async {
  // A widget test's clock is fake and real sockets never answer on it.
  if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
  try {
    final found = await InternetAddress.lookup('firestore.googleapis.com')
        .timeout(kReachableWait);
    return found.isNotEmpty;
  } catch (_) {
    return false;
  }
}

/// [looksOnline], behind a seam so a test can be offline.
final reachableProvider = Provider<Future<bool> Function()>((ref) => looksOnline);
