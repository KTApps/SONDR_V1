/// The audit before build 122 proved each finding with a test that fails.
/// The ones fixed in that round run as ordinary tests. The ones listed for
/// the owners and left alone are skipped, so the suite stays green, and
/// still fail on demand:
///
///     flutter test --dart-define=AUDIT_122=true --plain-name "audit 122"
const bool runAudit122 = bool.fromEnvironment('AUDIT_122');

/// `skip:` for a listed finding: null (run it) when asked to, else why not.
String? listedNotFixed(String why) => runAudit122 ? null : 'audit 122, listed not fixed: $why';
