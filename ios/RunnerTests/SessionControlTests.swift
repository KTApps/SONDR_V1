import XCTest

/// What a button on the card actually does, end to end, minus the drawing.
///
/// `SessionControl.apply` is the whole of an intent's work: read the
/// session out of shared storage, transform it, write it back, then tell
/// the card. These cover everything but the last step, which needs a live
/// activity to talk to.
@available(iOS 17.0, *)
final class SessionControlTests: XCTestCase {
  private let suite = "group.sondr.control.tests"
  private var defaults: UserDefaults!
  private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

  override func setUp() {
    super.setUp()
    defaults = UserDefaults(suiteName: suite)
    defaults.removeObject(forKey: SessionSnapshot.key)
    defaults.removeObject(forKey: SessionBox.endedKey)
  }

  override func tearDown() {
    defaults.removeObject(forKey: SessionSnapshot.key)
    defaults.removeObject(forKey: SessionBox.endedKey)
    super.tearDown()
  }

  private func put(_ session: [String: Any]) {
    XCTAssertTrue(SessionBox.write(session, to: defaults))
  }

  private func stored() -> [String: Any]? { SessionBox.read(from: defaults) }

  private func ms(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }

  private func running() -> [String: Any] {
    [
      "startedAt": 1_760_000_000_000, "pausedMs": 0,
      "taskId": "task-7", "taskName": "Learn piano",
      "taskSecondsBefore": 57_600, "confirmedMs": 10_800_000,
    ]
  }

  func testPauseWritesTheMomentAndKeepsEverythingElse() async {
    put(running())

    await SessionControl.apply(
      .pause, now: t0.addingTimeInterval(3600), defaults: defaults
    )

    let after = stored()
    XCTAssertEqual(ms(after?["pausedAt"]), 1_760_003_600_000)
    XCTAssertEqual(after?["taskName"] as? String, "Learn piano")
    XCTAssertEqual(ms(after?["confirmedMs"]), 10_800_000)
    XCTAssertEqual(ms(after?["taskSecondsBefore"]), 57_600)
  }

  func testResumeFoldsThePauseIn() async {
    var session = running()
    session["pausedAt"] = 1_760_001_800_000  // paused at +30m
    put(session)

    await SessionControl.apply(
      .resume, now: t0.addingTimeInterval(50 * 60), defaults: defaults
    )

    let after = stored()
    XCTAssertEqual(ms(after?["pausedMs"]), 20 * 60 * 1000)
    XCTAssertNil(after?["pausedAt"])
  }

  func testPausingATwiceTappedButtonChangesNothing() async {
    put(running())
    await SessionControl.apply(
      .pause, now: t0.addingTimeInterval(3600), defaults: defaults
    )
    let once = stored()

    await SessionControl.apply(
      .pause, now: t0.addingTimeInterval(7200), defaults: defaults
    )

    XCTAssertEqual(
      ms(stored()?["pausedAt"]), ms(once?["pausedAt"]),
      "the second tap moved the moment the session stopped"
    )
  }

  func testResumingARunningSessionChangesNothing() async {
    put(running())

    await SessionControl.apply(
      .resume, now: t0.addingTimeInterval(3600), defaults: defaults
    )

    XCTAssertEqual(ms(stored()?["pausedMs"]), 0, "a pause that never happened")
    XCTAssertNil(stored()?["pausedAt"])
  }

  func testNoSessionMeansNothingIsWritten() async {
    await SessionControl.apply(.pause, now: t0, defaults: defaults)

    XCTAssertNil(stored(), "a card with no session behind it invented one")
  }

  func testAFullCycleLeavesTheElapsedTimeRight() async {
    put(running())

    await SessionControl.apply(
      .pause, now: t0.addingTimeInterval(3600), defaults: defaults
    )
    await SessionControl.apply(
      .resume, now: t0.addingTimeInterval(3 * 3600), defaults: defaults
    )

    let session = SessionSnapshot.from(stored()!)!
    XCTAssertFalse(session.isPaused)
    XCTAssertEqual(
      session.elapsed(at: t0.addingTimeInterval(3 * 3600)),
      3600,
      "two hours paused should not count as work"
    )
  }

  // MARK: - No unlock

  /// The Lock Screen's Pause and Resume run on a locked phone. These are
  /// the two things that would make the system ask for Face ID first.
  func testPauseAndResumeNeedNoUnlock() {
    XCTAssertEqual(PauseSessionIntent.authenticationPolicy, .alwaysAllowed)
    XCTAssertEqual(ResumeSessionIntent.authenticationPolicy, .alwaysAllowed)
    XCTAssertFalse(PauseSessionIntent.openAppWhenRun)
    XCTAssertFalse(ResumeSessionIntent.openAppWhenRun)
  }

  // MARK: - With the app not running

  /// Nothing here needs the app: several taps in a row, each reading
  /// what the last one wrote, leave a session whose time is the time
  /// actually worked — and every field the buttons do not know about,
  /// `credited` included, exactly as it was.
  func testPausedAndResumedTwiceWithNoAppEveryMinuteOnce() async {
    var session = running()
    session["credited"] = [1_760_000_600_000]
    session["aFieldFromALaterBuild"] = "kept"
    put(session)

    // 09:00 start. Pause 10:00–10:30, pause 11:00–13:00, read at 14:00.
    await SessionControl.apply(.pause, now: t0.addingTimeInterval(3600), defaults: defaults)
    await SessionControl.apply(.resume, now: t0.addingTimeInterval(5400), defaults: defaults)
    await SessionControl.apply(.pause, now: t0.addingTimeInterval(7200), defaults: defaults)
    await SessionControl.apply(.resume, now: t0.addingTimeInterval(14400), defaults: defaults)

    let after = stored()!
    let read = SessionSnapshot.from(after)!
    XCTAssertFalse(read.isPaused)
    XCTAssertEqual(
      read.elapsed(at: t0.addingTimeInterval(18000)), 18000 - 1800 - 7200,
      accuracy: 0.001
    )
    XCTAssertEqual(ms(after["pausedMs"]), 9_000_000)
    let spans = (after["pauses"] as? [[NSNumber]])?.map { $0.map(\.int64Value) }
    XCTAssertEqual(
      spans,
      [
        [1_760_003_600_000, 1_760_005_400_000],
        [1_760_007_200_000, 1_760_014_400_000],
      ],
      "when each pause was, for Set end time and for the day it is credited to"
    )
    XCTAssertEqual((after["credited"] as? [NSNumber])?.map(\.int64Value), [1_760_000_600_000])
    XCTAssertEqual(after["aFieldFromALaterBuild"] as? String, "kept")
    XCTAssertEqual(ms(after["startedAt"]), 1_760_000_000_000, "still the one session")
  }

  // MARK: - Stop wins

  /// Stop wrote the session's start down and cleared it; a tap that had
  /// already read it must not put it back.
  func testATapOnASessionStopTookAwayWritesNothing() async {
    var session = running()
    session["pausedAt"] = 1_760_001_800_000
    put(session)
    defaults.set("1760000000000", forKey: SessionBox.endedKey)
    let before = defaults.string(forKey: SessionSnapshot.key)

    await SessionControl.apply(.resume, now: t0.addingTimeInterval(3600), defaults: defaults)
    XCTAssertEqual(
      defaults.string(forKey: SessionSnapshot.key), before,
      "a stopped session was started again from the Lock Screen"
    )
    await SessionControl.apply(.pause, now: t0.addingTimeInterval(3600), defaults: defaults)
    XCTAssertEqual(defaults.string(forKey: SessionSnapshot.key), before)
  }

  /// The mark names one session. The next one has a new start and is an
  /// ordinary session.
  func testTheSessionAfterAStoppedOneIsNotRefused() async {
    defaults.set("1759990000000", forKey: SessionBox.endedKey)
    put(running())

    await SessionControl.apply(.pause, now: t0.addingTimeInterval(3600), defaults: defaults)

    XCTAssertEqual(ms(stored()?["pausedAt"]), 1_760_003_600_000)
  }
}
