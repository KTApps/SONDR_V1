import ActivityKit
import AppIntents
import Foundation

/// Pause and Resume, as the Lock Screen's own buttons.
///
/// `LiveActivityIntent` rather than a link: a link opens the app, and
/// pausing a timer is not worth unlocking a phone for. The work is the
/// same arithmetic the app does, over the session in the App Group, with
/// no Flutter engine involved — so it does not matter whether the app is
/// running, suspended, or has not been launched since the phone restarted.
///
/// Compiled into the app as well as the extension, because the system
/// decides which process performs the intent and both must be able to
/// name the type.
///
/// **No unlock.** Both say so in as many words: `authenticationPolicy` is
/// `.alwaysAllowed`, so a locked phone performs them without Face ID or a
/// passcode, and `openAppWhenRun` is false, so nothing is brought forward
/// that would need the phone open. They are the defaults; they are
/// written down because "the default" is not a promise, and a test holds
/// them (SessionControlTests). Stop is not one of these: it is a link,
/// because stopping needs the app, and a link needs the phone unlocked.
@available(iOS 17.0, *)
struct PauseSessionIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Pause session"
  static var description = IntentDescription("Pause the running sondr session.")

  /// Not in Shortcuts or Spotlight. It is a button on a card about a
  /// session that is running right now; there is nothing to automate.
  static var isDiscoverable: Bool = false

  /// A locked phone runs this without asking who is holding it. Pausing
  /// a timer gives nothing away and changes nothing that cannot be undone
  /// by the next tap.
  static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  /// In place: the app is not opened, so there is nothing to unlock for.
  static var openAppWhenRun: Bool = false

  init() {}

  func perform() async throws -> some IntentResult {
    await SessionControl.apply(.pause)
    return .result()
  }
}

@available(iOS 17.0, *)
struct ResumeSessionIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Resume session"
  static var description = IntentDescription("Resume the paused sondr session.")
  static var isDiscoverable: Bool = false

  /// As Pause: no unlock.
  static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  static var openAppWhenRun: Bool = false

  init() {}

  func perform() async throws -> some IntentResult {
    await SessionControl.apply(.resume)
    return .result()
  }
}

/// Changing the session and telling the card about it.
@available(iOS 17.0, *)
enum SessionControl {
  enum Change {
    case pause
    case resume
  }

  /// Read, transform, write, then redraw the card.
  ///
  /// The write comes before the update so the app and the card can never
  /// disagree: whatever is on screen has already been written down, and
  /// the app reads the same bytes the next time it looks.
  ///
  /// Does nothing at all when there is nothing to do — no session, or a
  /// session already in the state being asked for. The card is redrawn
  /// only when something actually changed.
  ///
  /// **Stop wins.** The app writes down the session Stop took away
  /// (`sondr.session.ended`, see PrefsSessionStore.clear) before it
  /// clears it. A tap that read the session a moment before that and
  /// would write it back a moment after is refused here, at the write —
  /// and a session already written back by an older build's tap is never
  /// changed again. The app clears whatever is left the next time it
  /// reads; this keeps it from being there at all.
  static func apply(
    _ change: Change,
    now: Date = Date(),
    defaults: UserDefaults? = SessionBox.sharedDefaults
  ) async {
    guard
      let current = SessionBox.read(from: defaults),
      !SessionBox.wasEnded(current, in: defaults)
    else { return }
    let changed = switch change {
    case .pause: SessionMutation.pause(current, at: now)
    case .resume: SessionMutation.resume(current, at: now)
    }
    guard
      let changed,
      // Once more, as late as it can be asked: Stop may have landed
      // while the transform ran.
      !SessionBox.wasEnded(changed, in: defaults),
      SessionBox.write(changed, to: defaults),
      let session = SessionSnapshot.from(changed)
    else { return }

    // Never a staleDate — see SessionActivityChannel.content(of:). The
    // card is redrawn from the session at this push and holds until the
    // next one.
    let content = ActivityContent(
      state: SondrActivityAttributes.ContentState(session),
      staleDate: nil
    )
    for activity in Activity<SondrActivityAttributes>.activities {
      await activity.update(content)
    }
  }
}
