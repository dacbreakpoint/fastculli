import UIKit
import XCTest

/// The identifiers these tests use are set in the views under App/. A test reaches every screen the way a thumb does: the ribbon and the panel on
/// Home, the gear for Settings, the month start card before a Session.
extension XCTestCase {
    /// Keep a picture of the screen in the result bundle, so a failure can be looked at.
    func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Poll until `condition` holds. Labels change in place, which `waitForExistence` cannot see.
    @discardableResult
    func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition()
    }

    /// Scroll until the element is on screen. Home, Settings and the month start card are all
    /// ScrollViews, and a row below the fold is not there until it is scrolled to.
    @discardableResult
    func reveal(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 8) -> Bool {
        var count = 0
        while !(element.exists && element.isHittable), count < swipes {
            app.swipeUp()
            count += 1
        }
        return element.exists
    }

    /// The month the fake server seeds, as the ribbon and the storage rows name it.
    var currentMonthString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: Date())
    }

    /// Download the month the fake server holds. Counting happens on appear, so the panel's
    /// primary already reads "Download 12 photos" once the count is in.
    func fillTheDevice(_ app: XCUIApplication) {
        let primary = app.buttons["home.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 30) { primary.label == "Download 12 photos" },
            "counting on appear should end with a download offer, got \(primary.label)"
        )
        reveal(primary, in: app)
        primary.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["home.status"].waitForExistence(timeout: 30),
            "the run should report what came down"
        )
        let sentence = app.descendants(matching: .any)["home.panel.sentence"]
        XCTAssertTrue(
            waitUntil(timeout: 30) { sentence.label.contains("12") && primary.label == "Start culling" },
            "12 previews on this phone and culling on offer, got '\(sentence.label)' and '\(primary.label)'"
        )
    }

    /// The panel's primary pushes the month start card once the month is on the device.
    func openMonthCard(_ app: XCUIApplication) {
        let primary = app.buttons["home.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 20) { primary.label == "Start culling" || primary.label.hasPrefix("Continue") },
            "the month should offer culling, got \(primary.label)"
        )
        reveal(primary, in: app)
        primary.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cullMonth"].waitForExistence(timeout: 20))
    }

    /// A tap on the Grid only opens a photo to look at, so a culling Session is started the way
    /// the app intends: the panel's primary, then the month start card's Start.
    ///
    /// `startAt` picks a photo out of the pile instead of resuming.
    func startCulling(_ app: XCUIApplication, startAt: String? = nil, dismissGuide: Bool = true) {
        openMonthCard(app)

        if let startAt {
            let cell = app.descendants(matching: .any)["cullMonth.cell.\(startAt)"]
            XCTAssertTrue(reveal(cell, in: app), "the photo is in the pile")
            cell.tap()
        } else {
            let resume = app.buttons["cullMonth.resume"]
            XCTAssertTrue(resume.waitForExistence(timeout: 20))
            resume.tap()
        }

        let photo = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'cull.photo.'")
        ).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 25))

        if dismissGuide { dismissTheGuide(app) }
    }

    /// Walk the whole month with the Next zone, hearting the first photo on the way, and stop on
    /// the end card. Twelve photos come down from the fake server, so the month is fully looked
    /// at when this returns.
    func cullTheWholeMonth(_ app: XCUIApplication) {
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 20))

        any["cull.zone.toggle"].tap()
        XCTAssertTrue(
            any["badge.pending.ui-00"].waitForExistence(timeout: 15),
            "one heart, so the push after the Session has something to carry"
        )

        for index in 1...11 {
            any["cull.zone.next"].tap()
            let next = String(format: "cull.photo.ui-%02d", index)
            XCTAssertTrue(any[next].waitForExistence(timeout: 15), "the Session walks on to \(next)")
        }
        any["cull.zone.next"].tap()
        XCTAssertTrue(
            any["cull.endCard"].waitForExistence(timeout: 15),
            "passing the last photo ends the Session"
        )
    }

    /// The guide takes the first tap itself and only puts itself away.
    func dismissTheGuide(_ app: XCUIApplication) {
        let coach = app.descendants(matching: .any)["cull.coach"]
        guard coach.waitForExistence(timeout: 5) else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        var waited = 0.0
        while coach.exists, waited < 6 {
            Thread.sleep(forTimeInterval: 0.25)
            waited += 0.25
        }
        XCTAssertFalse(coach.exists, "the first tap puts the guide away")
    }

    /// The HUD's Done closes the viewer and lands back on the month start card.
    func leaveTheViewer(_ app: XCUIApplication) {
        let done = app.buttons["cull.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cullMonth"].waitForExistence(timeout: 15))
    }

    /// Pop the pushed screen. Home hides its own bar, so the only navigation bar on screen belongs
    /// to the pushed screen and its first button is the way back.
    func backToHome(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["home.primary"].waitForExistence(timeout: 15))
    }

    /// The panel's Grid button on a phone. On a regular width the Grid is the detail column and
    /// the button is not drawn.
    func openGrid(_ app: XCUIApplication) {
        let grid = app.buttons["home.grid"]
        if grid.waitForExistence(timeout: 5) {
            reveal(grid, in: app)
            grid.tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["grid"].waitForExistence(timeout: 20))
    }

    func openSettings(_ app: XCUIApplication) {
        let gear = app.buttons["home.settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 30))
        gear.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings"].waitForExistence(timeout: 10))
    }

    func closeSettings(_ app: XCUIApplication) {
        let done = app.buttons["settings.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 10))
    }

    /// Storage lives behind the gear.
    func openStorage(_ app: XCUIApplication) {
        openSettings(app)
        let openStorage = app.descendants(matching: .any)["settings.openStorage"]
        XCTAssertTrue(reveal(openStorage, in: app))
        openStorage.tap()
    }
}

/// The app launched for real, against the in-process fake Immich server.
final class LaunchSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()
        return app
    }

    /// A server nobody can reach while the phone has a network: the chip says "Server away" in
    /// one calm word, its sheet says what to do and offers to try again, and the red error strip
    /// does not say any of it a second time.
    func testAServerThatDoesNotAnswerIsOneWordInTheChipAndItsSheet() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliServerDown"]
        app.launch()

        let chip = app.buttons["home.connection"]
        XCTAssertTrue(chip.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 30) { chip.label == "Connection: Server away" },
            "counting on appear cannot connect, so the chip says so, got \(chip.label)"
        )
        XCTAssertFalse(app.descendants(matching: .any)["home.queue"].exists, "nothing waits to be pushed")

        let status = app.descendants(matching: .any)["home.status"]
        if status.exists {
            XCTAssertFalse(
                status.staticTexts.allElementsBoundByIndex.contains { $0.label.contains("Could not reach the server") },
                "the strip must not repeat the chip"
            )
        }

        chip.tap()
        let heading = app.staticTexts["onThisPhone.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), "the chip opens On this phone")
        XCTAssertEqual(heading.label, "Your server is away")
        XCTAssertTrue(app.buttons["home.connection.retry"].exists, "and offers to try again")
        attach(app.screenshot(), named: "on-this-phone-server-away")
    }

    /// Offline, a month that is not here is queued, not refused: the verb says "when online",
    /// and once tapped the panel says it starts on its own instead of offering a button.
    func testOfflineAMonthIsQueuedForWhenTheNetworkIsBack() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliOfflineAfter", "6"]
        app.launch()

        let chip = app.buttons["home.connection"]
        XCTAssertTrue(chip.waitForExistence(timeout: 30))
        let primary = app.buttons["home.primary"]
        XCTAssertTrue(
            waitUntil(timeout: 40) { primary.exists && primary.label == "Download 12 photos when online" },
            "counted while online, then the tunnel: got \(primary.label)"
        )
        XCTAssertEqual(chip.label, "Connection: Offline")
        reveal(primary, in: app)
        primary.tap()

        let waiting = app.descendants(matching: .any)["home.primary.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 15), "no dead button: the sentence says it waits")
        XCTAssertTrue(waiting.label.contains("Starts on its own when the network is back"), waiting.label)
        let sentence = app.descendants(matching: .any)["home.panel.sentence"]
        XCTAssertTrue(sentence.label.contains("waiting for network"), sentence.label)
        attach(app.screenshot(), named: "home-queued-offline")
    }
    /// Five years of months arrive after the first appearance, and the ribbon must still open
    /// on today rather than on the oldest year.
    func testTheRibbonOpensOnTodayHoweverManyMonthsThereAre() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliManyMonths"]
        app.launch()

        let eyebrow = app.staticTexts["home.eyebrow"]
        XCTAssertTrue(eyebrow.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 60) { eyebrow.label.contains("33 photos") },
            "twenty-one old months and this one are counted, got \(eyebrow.label)"
        )

        let today = app.buttons["home.ribbon.month.\(currentMonthString)"]
        XCTAssertTrue(waitUntil(timeout: 10) { today.exists && today.isHittable }, "today is on screen")
        // The column is the chart's full 170 pt plus the glyph row; anything shorter means the
        // ribbon is drawing at a height other than the one Home framed it for.
        XCTAssertGreaterThan(today.frame.height, 180, "the column is the chart's full height, got \(today.frame.height)")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        let fiveYearsAgo = formatter.string(from: Calendar.current.date(byAdding: .month, value: -60, to: Date())!)
        let oldest = app.buttons["home.ribbon.month.\(fiveYearsAgo)"]
        // The rows are lazy, so a column far to the left may not be built at all yet.
        XCTAssertTrue(!oldest.exists || oldest.frame.maxX < 0, "the oldest month is off to the left, not where the ribbon opened")

        // Months 11 to 49 back hold nothing: one gap marker stands where thirty-nine columns would.
        let gapStart = formatter.string(from: Calendar.current.date(byAdding: .month, value: -49, to: Date())!)
        let gap = app.descendants(matching: .any)["home.ribbon.gap.\(gapStart)"]
        app.descendants(matching: .any)["home.ribbon"].swipeRight()
        XCTAssertTrue(waitUntil(timeout: 10) { gap.exists }, "the empty stretch is folded into one marker")
        XCTAssertTrue(gap.label.hasPrefix("3 years with no photos"), gap.label)
        attach(app.screenshot(), named: "ribbon-opens-on-today")
    }

    func testRunsInPortraitAndLandscape() {
        let app = launch()
        let home = app.descendants(matching: .any)["home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(home.waitForExistence(timeout: 10), "Home survives landscape")
        XCTAssertTrue(app.buttons["home.settings"].exists)

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(home.waitForExistence(timeout: 10), "Home survives back to portrait")
    }

    func testSettingsTestsTheConnection() {
        let app = launch()
        XCTAssertTrue(app.descendants(matching: .any)["home"].waitForExistence(timeout: 30))

        openSettings(app)
        let test = app.buttons["settings.testConnection"]
        XCTAssertTrue(test.waitForExistence(timeout: 10))
        test.tap()

        let success = app.descendants(matching: .any)["settings.testResult.success"]
        XCTAssertTrue(success.waitForExistence(timeout: 15), "connection test against the fake server should succeed")
        attach(app.screenshot(), named: "settings")
    }
}

/// The months as the shelf: the eyebrow says how far the library goes back, the ribbon draws
/// every month to today, and the panel says what this one month asks for.
final class MonthsAndEstimateSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testTheMonthsAreCountedAndTheOneOnOfferCanBeDownloaded() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        // Counting happens on appear; the fake seeds twelve stills in the current month.
        let any = app.descendants(matching: .any)
        let eyebrow = any["home.eyebrow"]
        XCTAssertTrue(eyebrow.waitForExistence(timeout: 30), "the eyebrow says how far back the library goes")

        let primary = app.buttons["home.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 30) { primary.label == "Download 12 photos" },
            "twelve photos counted, none downloaded yet, got \(primary.label)"
        )
        XCTAssertTrue(
            waitUntil(timeout: 10) { eyebrow.label.contains("12 photos") },
            "and how big it is, got \(eyebrow.label)"
        )

        XCTAssertTrue(any["home.ribbon"].exists, "the months are drawn as a ribbon")
        XCTAssertTrue(any["home.ribbon.month.\(currentMonthString)"].exists, "with a column for this month")
        XCTAssertTrue(any["home.panel.title"].exists)

        let hint = any["home.hint"]
        XCTAssertTrue(hint.exists, "an empty phone says what to do first")
        XCTAssertTrue(hint.label.hasPrefix("Nothing is on this phone yet."), "got \(hint.label)")

        let sentence = any["home.panel.sentence"]
        XCTAssertTrue(sentence.exists)
        XCTAssertTrue(sentence.label.contains("12 photos on the server"), "the count is in the sentence: \(sentence.label)")
        XCTAssertTrue(sentence.label.contains("about"), "and so is the estimate: \(sentence.label)")
        XCTAssertTrue(any["home.storageLine"].exists)
        attach(app.screenshot(), named: "home-empty")

        // The default flow, end to end: one tap brings the month down and the verb changes.
        reveal(primary, in: app)
        primary.tap()
        XCTAssertTrue(any["home.status"].waitForExistence(timeout: 30), "the run says what it did")
        XCTAssertTrue(
            waitUntil(timeout: 30) { sentence.label.contains("12 on this phone") },
            "the previews landed, got \(sentence.label)"
        )
        XCTAssertTrue(
            waitUntil(timeout: 10) { primary.label == "Start culling" },
            "and the month now asks to be culled, got \(primary.label)"
        )
        XCTAssertFalse(any["home.hint"].exists, "with something on the phone the hint has nothing to say")
        attach(app.screenshot(), named: "home-downloaded")
    }
}

/// Picking months on Home: a long press starts a pick, a tap drops it again, and the panel
/// belongs to the pick for as long as one is being put together.
final class PickingSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testALongPressPicksAMonthAndTheClearButtonPutsItBack() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        let any = app.descendants(matching: .any)
        let primary = app.buttons["home.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(
            waitUntil(timeout: 30) { primary.label == "Download 12 photos" },
            "counted and not on this phone, got \(primary.label)"
        )

        let column = any["home.ribbon.month.\(currentMonthString)"]
        XCTAssertTrue(column.waitForExistence(timeout: 10))
        column.press(forDuration: 1.0)

        XCTAssertTrue(
            waitUntil(timeout: 10) { primary.label == "Download 1 month" },
            "the panel belongs to the pick now, got \(primary.label)"
        )
        XCTAssertTrue(
            any["home.panel.title"].label.hasPrefix("1 month"),
            "the panel is headed by the pick, got \(any["home.panel.title"].label)"
        )
        XCTAssertTrue(app.buttons["home.clear"].exists, "and the secondary clears the pick")
        XCTAssertEqual(
            any["home.hint"].label,
            "Tap more months to add them, tap again to drop one."
        )
        attach(app.screenshot(), named: "home-picking")

        app.buttons["home.clear"].tap()
        XCTAssertTrue(
            waitUntil(timeout: 10) { primary.label == "Download 12 photos" },
            "clearing gives the panel back to the month, got \(primary.label)"
        )
        XCTAssertFalse(app.buttons["home.clear"].exists)

        // Pick it again and let the pick do the downloading.
        column.press(forDuration: 1.0)
        XCTAssertTrue(waitUntil(timeout: 10) { primary.label == "Download 1 month" })
        reveal(primary, in: app)
        primary.tap()

        let sentence = any["home.panel.sentence"]
        XCTAssertTrue(
            waitUntil(timeout: 40) { sentence.label.contains("12 on this phone") },
            "a picked month downloads like any other, got \(sentence.label)"
        )
    }
}

/// Ticket 03: download a month through the real app and watch the counts move.
final class DownloadSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testDownloadingTheMonthFillsTheOnDeviceCountAndWritesALogSummary() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        fillTheDevice(app)

        let sentence = app.descendants(matching: .any)["home.panel.sentence"]
        XCTAssertTrue(sentence.label.contains("12 on this phone"), "everything local, got \(sentence.label)")
        XCTAssertFalse(app.descendants(matching: .any)["home.log.0"].exists, "the log is not on Home")
        attach(app.screenshot(), named: "home-after-download")

        // The log lives in Settings.
        openSettings(app)
        let openLog = app.descendants(matching: .any)["settings.openLog"]
        XCTAssertTrue(reveal(openLog, in: app))
        openLog.tap()
        XCTAssertTrue(app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS 'Download run'")
        ).firstMatch.waitForExistence(timeout: 10))
        attach(app.screenshot(), named: "log")
    }
}

/// A month on its way can be culled as it arrives, and Pause stops the run where it stands.
final class ArrivingMonthSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testADownloadingMonthOffersWhatHasArrivedAndPausesInsteadOfStopping() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliSlowPreviews"]
        app.launch()

        let primary = app.buttons["home.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(waitUntil(timeout: 30) { primary.label == "Download 12 photos" }, primary.label)
        reveal(primary, in: app)
        primary.tap()

        XCTAssertTrue(
            waitUntil(timeout: 40) { primary.label.hasPrefix("Cull the ") && primary.label.hasSuffix(" here") },
            "what has arrived can be culled while the rest comes down, got \(primary.label)"
        )
        let sentence = app.descendants(matching: .any)["home.panel.sentence"]
        XCTAssertTrue(sentence.label.contains("of 12 here · continues in background"), sentence.label)
        let pause = app.buttons["home.stop"]
        XCTAssertTrue(pause.exists)
        XCTAssertEqual(pause.label, "Pause")
        attach(app.screenshot(), named: "home-downloading")

        pause.tap()
        XCTAssertTrue(
            waitUntil(timeout: 30) { primary.label.hasPrefix("Download ") && primary.label.hasSuffix(" more") },
            "paused, the rest is still queued and offered, got \(primary.label)"
        )
    }
}

/// Ticket 04: the Grid against real downloaded thumbnails from the fake server.
final class GridSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testGridShowsDownloadedThumbnailsAndOpensTheViewer() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        fillTheDevice(app)
        openGrid(app)

        let any = app.descendants(matching: .any)
        let firstCell = any["grid.cell.ui-00"]
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "thumbnails are drawn from the downloaded files")
        XCTAssertTrue(any["badge.server.ui-03"].exists, "server favourites carry a badge")
        XCTAssertTrue(any["grid.mini.month.\(currentMonthString)"].exists, "the mini ribbon names the month")
        XCTAssertTrue(any["grid.filter"].exists)
        XCTAssertTrue(any["grid.layout"].exists)
        attach(app.screenshot(), named: "grid")

        firstCell.tap()
        XCTAssertTrue(
            any["cull.photo.ui-00"].waitForExistence(timeout: 15),
            "tapping a thumbnail opens the viewer at that photo"
        )
        XCTAssertFalse(
            any["cull.zone.toggle"].exists,
            "from the Grid a photo is opened to look at: marking belongs to culling"
        )
        XCTAssertFalse(any["cull.coach"].exists, "and there is no guide over it")
        XCTAssertTrue(any["grid.cullFromHere"].waitForExistence(timeout: 5), "but culling can start from here")
        attach(app.screenshot(), named: "viewer")
    }
}

/// Ticket 05: cull one photo with the Zones method and see the pending badge in the Grid.
final class CullingSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testFavouritingWithTheTopLeftZoneShowsAPendingBadgeInTheGrid() {
        let app = XCUIApplication()
        // The automatic push triggers are off here, so the badge stays pending long enough to see.
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()

        fillTheDevice(app)
        startCulling(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 15))
        XCTAssertTrue(any["cull.hud"].exists, "the HUD shows position and taken-at")

        // Top-left quarter: heart it where it stands.
        any["cull.zone.toggle"].tap()
        XCTAssertTrue(any["badge.pending.ui-00"].waitForExistence(timeout: 10), "the heart goes on without moving")
        XCTAssertTrue(any["cull.photo.ui-00"].exists)
        attach(app.screenshot(), named: "viewer-after-favourite")

        // Right half: next, twice.
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 10))
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-02"].waitForExistence(timeout: 10))

        leaveTheViewer(app)
        backToHome(app)
        openGrid(app)
        XCTAssertTrue(any["badge.pending.ui-00"].waitForExistence(timeout: 20), "the grid shows the new favourite as pending")
        XCTAssertTrue(any["grid.reviewed.ui-00"].exists, "and as reviewed")
        attach(app.screenshot(), named: "grid-after-favourite")
    }

    /// A heart answers at the thumb and on the running tally, and a dot of the trail goes
    /// straight back to it.
    func testTheTallyCountsAHeartAndATrailDotGoesBackToIt() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()

        // The trail is on from a fresh install.
        fillTheDevice(app)
        startCulling(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 15))
        let tally = any["cull.tally"]
        XCTAssertTrue(tally.waitForExistence(timeout: 10))
        XCTAssertEqual(tally.label, "3 hearts in this month", "Immich's own three favourites")

        any["cull.zone.toggle"].tap()
        XCTAssertTrue(
            waitUntil(timeout: 10) { tally.label == "4 hearts in this month" },
            "the tally takes the new heart, got \(tally.label)"
        )
        attach(app.screenshot(), named: "viewer-heart-and-tally")

        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 10))
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-02"].waitForExistence(timeout: 10))

        let dot = any["cull.trail.ui-00"]
        XCTAssertTrue(dot.waitForExistence(timeout: 10), "the photo two back is a dot on the trail")
        attach(app.screenshot(), named: "viewer-trail")
        dot.tap()
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 10), "the dot goes straight back")
        XCTAssertTrue(any["badge.pending.ui-00"].exists, "with its heart showing")
        XCTAssertEqual(tally.label, "4 hearts in this month", "going back decides nothing")
    }
}

/// Ticket 06: a verdict reaches the server, and the badge stops being pending.
///
/// Both tests keep the previews on the phone with `-FastCulliNoAutoDiscard`: they read the Grid
/// after the push, and tidying up is the other half of a push now.
final class PushSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Heart the first photo, move on, and come back to the month start card.
    private func heartOnePhoto(_ app: XCUIApplication) {
        fillTheDevice(app)
        startCulling(app)
        let any = app.descendants(matching: .any)
        any["cull.zone.toggle"].tap()
        XCTAssertTrue(any["badge.pending.ui-00"].waitForExistence(timeout: 10))
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 10))
        leaveTheViewer(app)
    }

    /// The manual push lives on the end card, so the hearted pile is culled through to its end.
    func testTheManualPushTurnsAPendingBadgeIntoAServerOne() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush", "-FastCulliNoAutoDiscard",
        ]
        app.launch()

        heartOnePhoto(app)

        let any = app.descendants(matching: .any)
        let hearted = app.buttons["cullMonth.group.hearted"]
        XCTAssertTrue(hearted.waitForExistence(timeout: 15))
        hearted.tap()
        XCTAssertTrue(any["cullMonth.cell.ui-00"].waitForExistence(timeout: 15), "the new heart is in the pile")
        XCTAssertTrue(any["badge.pending.ui-00"].exists, "and still pending")

        let cullGroup = app.buttons["cullMonth.cullGroup"]
        XCTAssertTrue(reveal(cullGroup, in: app))
        cullGroup.tap()
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 20))
        dismissTheGuide(app)

        // The hearted pile holds only photos that were looked at, so the server's own favourites
        // (ui-03, ui-07, ui-11) are still in "to look at": the pile is the one new heart, and
        // passing it ends the Session.
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.endCard"].waitForExistence(timeout: 10), "the end card closes the Session")

        let push = app.buttons["cull.pushNow"]
        XCTAssertTrue(push.waitForExistence(timeout: 5))
        XCTAssertTrue(push.isEnabled, "one verdict is pending")
        XCTAssertEqual(push.label, "Push 1 change to Immich")
        let state = any["cull.pushState"]
        XCTAssertEqual(state.label, "1 change to push.")
        attach(app.screenshot(), named: "end-card-before-push")
        push.tap()
        // The end card no longer keeps a dead "Nothing to push" button: the sentence says so.
        XCTAssertTrue(waitUntil(timeout: 20) { state.label == "All on Immich." }, "the push emptied the queue, got \(state.label)")
        XCTAssertFalse(push.exists, "and the button that has nothing left to do is gone")
        attach(app.screenshot(), named: "end-card-after-push")

        app.buttons["cull.endDone"].tap()
        XCTAssertTrue(any["cullMonth"].waitForExistence(timeout: 15))
        backToHome(app)
        openGrid(app)
        XCTAssertTrue(
            any["badge.server.ui-00"].waitForExistence(timeout: 20),
            "after the push it reads like any other server favourite"
        )
        XCTAssertFalse(any["badge.pending.ui-00"].exists)
    }

    func testEndingACullingSessionPushesOnItsOwn() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoDiscard"]
        app.launch()

        heartOnePhoto(app)
        backToHome(app)
        openGrid(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(
            any["badge.server.ui-00"].waitForExistence(timeout: 25),
            "leaving the viewer is one of the push triggers"
        )
        XCTAssertFalse(any["badge.pending.ui-00"].exists)
    }
}

/// Ticket 07: the storage screen, and giving a month's space back.
final class StorageSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testStorageListsTheMonthAndDiscardingGivesTheSpaceBack() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        fillTheDevice(app)
        openStorage(app)

        let any = app.descendants(matching: .any)
        let row = any["storage.month.\(currentMonthString)"]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the downloaded month is listed with its size")
        XCTAssertTrue(any["storage.total"].exists)
        attach(app.screenshot(), named: "storage")

        let discard = app.buttons["storage.discard.\(currentMonthString)"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()

        XCTAssertTrue(
            app.staticTexts["Nothing on this phone"].waitForExistence(timeout: 20),
            "the month's previews are gone"
        )
        XCTAssertFalse(row.exists)
        XCTAssertFalse(any["storage.total"].exists, "and there is nothing left to total")
    }
}

/// Tidying up: a month that is fully looked at and pushed gives its previews back on its own,
/// and the hearts it earned stay on Immich.
final class TidyUpSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testAFullyCulledMonthIsPushedAndThenDiscardsItself() {
        let app = XCUIApplication()
        // Everything on: the push after the Session and the tidy up after the push.
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync"]
        app.launch()

        fillTheDevice(app)
        startCulling(app)
        cullTheWholeMonth(app)

        let any = app.descendants(matching: .any)
        app.buttons["cull.endDone"].tap()
        XCTAssertTrue(any["cullMonth"].waitForExistence(timeout: 20))
        backToHome(app)

        let sentence = any["home.panel.sentence"]
        XCTAssertTrue(
            waitUntil(timeout: 45) { sentence.label.contains("not on this phone") },
            "the push carried the verdict and the tidy up took the previews, got \(sentence.label)"
        )
        XCTAssertTrue(
            sentence.label.contains("hearts on Immich"),
            "the hearts stayed behind, got \(sentence.label)"
        )
        XCTAssertEqual(app.buttons["home.primary"].label, "Download again")
        XCTAssertTrue(
            waitUntil(timeout: 15) { any["home.storageLine"].label.hasPrefix("Nothing on this") },
            "and nothing is left on the phone, got \(any["home.storageLine"].label)"
        )
        XCTAssertFalse(app.buttons["home.tidy"].exists, "with nothing done and waiting there is nothing to tidy")
        attach(app.screenshot(), named: "home-after-tidy")

        openStorage(app)
        XCTAssertTrue(
            app.staticTexts["Nothing on this phone"].waitForExistence(timeout: 20),
            "storage holds nothing"
        )
        XCTAssertFalse(any["storage.month.\(currentMonthString)"].exists)
        XCTAssertFalse(any["storage.total"].exists, "so there is no total to show")
        attach(app.screenshot(), named: "storage-after-tidy")
    }
}

/// Ticket 08: the iPad story, Rails in landscape, keyboard shortcuts, the verdict trail.
/// Runs on any destination; the Rails assertions only apply where the size class is regular.
final class IPadSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func openViewer(_ app: XCUIApplication) {
        fillTheDevice(app)
        startCulling(app)
        XCTAssertTrue(app.descendants(matching: .any)["cull.photo.ui-00"].waitForExistence(timeout: 15))
    }

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    /// A SwiftUI Toggle is a switch that may hold a nested switch; tap whichever is there.
    private func flip(_ toggle: XCUIElement) {
        let inner = toggle.switches.firstMatch
        if inner.exists { inner.tap() } else { toggle.tap() }
    }

    func testTheViewerWorksInBothOrientationsAndShowsTheVerdictTrail() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()

        // The trail is on from a fresh install.
        openViewer(app)

        // Pass two photos so the trail has something in it.
        let any = app.descendants(matching: .any)
        if any["cull.zone.toggle"].exists {
            any["cull.zone.toggle"].tap()
            XCTAssertTrue(any["badge.pending.ui-00"].waitForExistence(timeout: 10))
            any["cull.zone.next"].tap()
            XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 10))
            any["cull.zone.next"].tap()
        } else {
            any["cull.rail.favourite"].tap()
            XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 10))
            any["cull.rail.next"].tap()
        }
        XCTAssertTrue(any["cull.photo.ui-02"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["cull.trail"].waitForExistence(timeout: 10), "the verdict trail is on")
        attach(app.screenshot(), named: "viewer-portrait")
    }

    /// Rotating before the viewer opens is the reliable way to get the simulator to actually turn;
    /// once landscape really took, a regular width must default to Rails.
    func testLandscapeOnARegularWidthDefaultsToRails() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()
        XCTAssertTrue(app.buttons["home.primary"].waitForExistence(timeout: 30))

        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.5)
        try XCTSkipUnless(
            app.frame.width > app.frame.height,
            "this simulator did not rotate; the size-class default itself is covered by CullingMethodTests"
        )

        openViewer(app)
        attach(app.screenshot(), named: "viewer-landscape")

        if isPad {
            XCTAssertTrue(
                app.descendants(matching: .any)["cull.rails"].waitForExistence(timeout: 10),
                "a regular width in landscape defaults to Rails"
            )
            app.descendants(matching: .any)["cull.rail.favourite"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cull.photo.ui-01"].waitForExistence(timeout: 10))
        } else {
            XCTAssertTrue(
                app.descendants(matching: .any)["cull.zone.next"].waitForExistence(timeout: 10),
                "a compact width stays on Zones in landscape"
            )
        }
    }

    func testKeyboardShortcutsDriveTheViewer() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()
        openViewer(app)

        let any = app.descendants(matching: .any)
        // A key sent while SwiftUI is still rebuilding the viewer lands nowhere, so let each
        // change settle before the next press.
        func press(_ key: XCUIKeyboardKey) {
            Thread.sleep(forTimeInterval: 1.0)
            app.typeKey(key, modifierFlags: [])
        }
        func press(_ character: String) {
            Thread.sleep(forTimeInterval: 1.0)
            app.typeKey(character, modifierFlags: [])
        }

        // The arrows go first. Once a letter key has fired a hidden shortcut button, iPadOS full
        // keyboard access can take the arrows for focus navigation before the key equivalent
        // sees them, which is a system behaviour and not something the viewer decides.
        press(XCUIKeyboardKey.rightArrow)
        guard any["cull.photo.ui-01"].waitForExistence(timeout: 8) else {
            throw XCTSkip("no hardware keyboard attached to this simulator")
        }

        press(XCUIKeyboardKey.leftArrow)
        if !any["cull.photo.ui-00"].waitForExistence(timeout: 5) {
            // iPadOS keeps the plain left arrow for itself in some hierarchies, which is why
            // stepping back has a letter as well.
            XCTAssertTrue(isPad, "the left arrow steps back wherever the system leaves it alone")
            press("b")
            XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 8), "B steps back")
        }

        press(XCUIKeyboardKey.space)
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 8), "space is next")

        press("f")
        XCTAssertTrue(any["cull.photo.ui-02"].waitForExistence(timeout: 8), "F hearts it and advances")

        // F pushed the heart it set onto the undo stack, so Z clears it and steps back onto it.
        press("z")
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 8), "Z undoes the heart")
        XCTAssertFalse(any["badge.pending.ui-01"].exists, "and the heart it set is gone again")
        attach(app.screenshot(), named: "viewer-after-keyboard")
    }

    func testTheCullingMethodCanBePinnedPerDevice() {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliNoAutoPush"]
        app.launch()

        openSettings(app)
        let method = app.descendants(matching: .any)["settings.cullingMethod"]
        XCTAssertTrue(reveal(method, in: app))
        method.tap()
        attach(app.screenshot(), named: "method-picker")

        let rails = app.buttons["settings.method.rails"]
        XCTAssertTrue(rails.waitForExistence(timeout: 5), "the picker offers Rails")
        rails.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { rails.isSelected }, "Rails is ticked")
        attach(app.screenshot(), named: "method-picked")

        // The picker is pushed inside the sheet, and on a regular width the detail column has a
        // navigation bar of its own, so the back button is asked for by name rather than taken
        // as the first one on screen.
        let back = app.navigationBars.buttons["Settings"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the picker goes back to the sheet's root")
        back.tap()
        closeSettings(app)

        openViewer(app)

        XCTAssertTrue(
            app.descendants(matching: .any)["cull.rails"].waitForExistence(timeout: 10),
            "the pinned method wins over the size-class default, even on an iPhone in portrait"
        )
        attach(app.screenshot(), named: "rails")
        app.descendants(matching: .any)["cull.rail.favourite"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["cull.photo.ui-01"].waitForExistence(timeout: 10))
        app.descendants(matching: .any)["cull.rail.back"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["cull.photo.ui-00"].waitForExistence(timeout: 10))
    }
}

/// The onboarding and self-driving changes: the three-step first run, the automatic look for new
/// photos, the guide, the heart zone, the month start card and the Grid's context menu.
final class OnboardingAndSelfDrivingSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest"] + extra
        app.launch()
        return app
    }

    /// Everything downloaded, without touching a button.
    private func launchAndLetItSyncItself(_ extra: [String] = []) -> XCUIApplication {
        let app = launch(extra)
        let sentence = app.descendants(matching: .any)["home.panel.sentence"]
        XCTAssertTrue(sentence.waitForExistence(timeout: 40))
        XCTAssertTrue(
            waitUntil(timeout: 45) { sentence.label.contains("12 on this phone") },
            "the app counted and downloaded this month on its own, got \(sentence.label)"
        )
        return app
    }

    // MARK: - First run

    func testAFreshInstallWalksThroughServerAndKeyBeforeAnythingElse() {
        let app = launch(["-FastCulliNoAutoSync", "-FastCulliUnconfigured"])

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["onboarding"].waitForExistence(timeout: 30), "a fresh install opens on onboarding")
        let useImmich = app.buttons["welcome.useImmich"]
        XCTAssertTrue(useImmich.waitForExistence(timeout: 10), "welcome offers connecting Immich or staying Local")
        useImmich.tap()
        XCTAssertTrue(any["onboarding.step.1"].waitForExistence(timeout: 10), "and starts Immich setup with the server")

        let field = app.textFields["onboarding.serverURL"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the server field is right there")
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.exists)
        XCTAssertFalse(next.isEnabled, "nothing to continue with until an address parses")
        attach(app.screenshot(), named: "onboarding-server")

        field.tap()
        field.typeText("https://photos.example.com")
        XCTAssertTrue(waitUntil(timeout: 5) { next.isEnabled }, "an address that parses unlocks Continue")
        next.tap()

        XCTAssertTrue(any["onboarding.step.2"].waitForExistence(timeout: 10), "the key comes second")
        XCTAssertTrue(app.secureTextFields["onboarding.apiKey"].exists)
        XCTAssertTrue(app.buttons["onboarding.testConnection"].exists)
        XCTAssertFalse(app.buttons["onboarding.continue"].isEnabled, "the key has to pass a test first")
        attach(app.screenshot(), named: "onboarding-key")

        app.buttons["Back"].tap()
        XCTAssertTrue(any["onboarding.step.1"].waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "https://photos.example.com", "going back forgets nothing")

        app.buttons["onboarding.skip"].tap()
        XCTAssertTrue(
            app.buttons["home.connect"].waitForExistence(timeout: 15),
            "skipping lands on Home, which still leads straight to the connection"
        )
        XCTAssertFalse(any["onboarding"].exists)
    }

    /// Step 3 is the picking ribbon: the current month is already picked because "keep this month
    /// fresh" is on, and Download brings it down as one run.
    ///
    /// `-FastCulliOnboarding` raises the first-run cover over an app that is already pointed at the
    /// fake server, which is the only way a test can get past the key step: the fake's address is
    /// a fresh UUID nobody can type.
    func testStepThreePicksAMonthAndDownloadsIt() {
        let app = launch(["-FastCulliNoAutoSync", "-FastCulliOnboarding"])

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["onboarding.step.1"].waitForExistence(timeout: 30))
        let field = app.textFields["onboarding.serverURL"]
        field.tap()
        field.typeText("https://photos.example.com")
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(waitUntil(timeout: 5) { next.isEnabled })
        next.tap()

        XCTAssertTrue(any["onboarding.step.2"].waitForExistence(timeout: 10))
        let key = app.secureTextFields["onboarding.apiKey"]
        key.tap()
        key.typeText("a-key")
        app.buttons["onboarding.testConnection"].tap()
        XCTAssertTrue(
            any["onboarding.testResult.success"].waitForExistence(timeout: 20),
            "the key is tested against the fake server"
        )
        XCTAssertTrue(waitUntil(timeout: 10) { app.buttons["onboarding.continue"].isEnabled })
        app.buttons["onboarding.continue"].tap()

        XCTAssertTrue(any["onboarding.step.3"].waitForExistence(timeout: 15), "the months come last")
        XCTAssertTrue(any["onboarding.ribbon"].waitForExistence(timeout: 20), "drawn as the same ribbon")
        XCTAssertTrue(
            any["onboarding.ribbon.month.\(currentMonthString)"].waitForExistence(timeout: 20),
            "with a column for this month"
        )
        XCTAssertTrue(any["onboarding.wifiOnly"].exists)
        XCTAssertTrue(app.buttons["onboarding.later"].exists)

        let download = app.buttons["onboarding.download"]
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        XCTAssertTrue(
            waitUntil(timeout: 30) { download.label == "Download 12 photos" },
            "the current month is picked on its own and counted, got \(download.label)"
        )
        attach(app.screenshot(), named: "onboarding-months")

        download.tap()
        let sentence = any["home.panel.sentence"]
        XCTAssertTrue(sentence.waitForExistence(timeout: 30), "Download hands over to Home")
        XCTAssertTrue(
            waitUntil(timeout: 45) { sentence.label.contains("12 on this phone") },
            "and the pick comes down as one run, got \(sentence.label)"
        )
        XCTAssertFalse(any["onboarding"].exists)
    }

    // MARK: - Settings

    func testSettingsSaysWhatComesDownAndWhatGoesOnItsOwn() {
        let app = launch(["-FastCulliNoAutoSync"])
        XCTAssertTrue(app.descendants(matching: .any)["home"].waitForExistence(timeout: 30))
        openSettings(app)

        let keepFresh = app.switches["settings.keepFresh"]
        XCTAssertTrue(reveal(keepFresh, in: app), "Downloads opens with 'Keep this month fresh'")
        XCTAssertTrue(app.switches["settings.autoSync"].exists)
        XCTAssertTrue(app.switches["settings.wifiOnly"].exists)

        let autoDiscard = app.switches["settings.autoDiscard"]
        XCTAssertTrue(reveal(autoDiscard, in: app), "and 'Letting go' offers to tidy up on its own")
        XCTAssertFalse(
            app.descendants(matching: .any)["settings.windowMonths"].exists,
            "the Window is gone: months are picked, not set by a number"
        )
        attach(app.screenshot(), named: "settings-months")
    }

    // MARK: - Self-driving sync

    func testOpeningTheAppCountsAndDownloadsThisMonthWithoutBeingAsked() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        attach(app.screenshot(), named: "auto-sync")
        XCTAssertTrue(app.descendants(matching: .any)["home.status"].exists, "and says what it did")
        XCTAssertEqual(app.buttons["home.primary"].label, "Start culling")
    }

    // MARK: - The guide

    func testTheGuideTakesTheFirstTapAndOnlyPutsItselfAway() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        startCulling(app, dismissGuide: false)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 20))
        XCTAssertTrue(any["cull.coach"].waitForExistence(timeout: 10), "the guide is over the first photo")
        attach(app.screenshot(), named: "zone-guide")

        dismissTheGuide(app)
        XCTAssertTrue(
            any["cull.photo.ui-00"].exists,
            "the first tap decided nothing about a photo you had not properly seen"
        )

        // Only now are the zones live.
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 15))

        // And it can be called back from the controls.
        any["cull.showGuide"].tap()
        XCTAssertTrue(any["cull.coach"].waitForExistence(timeout: 10))
    }

    // MARK: - The heart zone

    func testTheTopLeftZoneTurnsAServerFavouriteOffAndOnWithoutMoving() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        // ui-03 is a favourite on the fake server.
        startCulling(app, startAt: "ui-03")

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-03"].waitForExistence(timeout: 20))
        XCTAssertTrue(any["badge.server.ui-03"].exists, "it starts as the server's own favourite")

        any["cull.zone.toggle"].tap()
        // Immich holds this heart, so the zone asks first, right where the thumb is.
        XCTAssertTrue(any["cull.removeAsk"].waitForExistence(timeout: 10), "taking a server heart away asks first")
        XCTAssertTrue(any["badge.server.ui-03"].exists, "nothing is written until it is answered")
        attach(app.screenshot(), named: "viewer-remove-ask")
        app.buttons["cull.removeAsk.confirm"].tap()
        XCTAssertTrue(
            any["badge.pending.ui-03"].waitForExistence(timeout: 15),
            "the heart comes off without leaving the photo"
        )
        XCTAssertTrue(any["cull.photo.ui-03"].exists, "and the photo has not moved")
        attach(app.screenshot(), named: "viewer-unhearted")

        any["cull.zone.toggle"].tap()
        XCTAssertTrue(
            any["badge.server.ui-03"].waitForExistence(timeout: 15),
            "pressing it again puts it back the way the server has it"
        )
    }

    /// The details sheet, from the info button: the file, the camera and the lens as Immich
    /// wrote them down. A swipe up opens the same sheet.
    func testTheInfoButtonShowsWhatTheCameraWroteDown() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        startCulling(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 20))
        app.buttons["cull.details"].tap()

        let sheet = any["cull.details.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the sheet slides up")
        XCTAssertTrue(
            waitUntil(timeout: 15) { sheet.staticTexts["IMG_8100.JPG"].exists },
            "the file name comes from the server: \(sheet.staticTexts.allElementsBoundByIndex.map { $0.label })"
        )
        XCTAssertTrue(sheet.staticTexts["Apple iPhone 15 Pro"].exists, "make and model, as Immich writes them")
        XCTAssertTrue(sheet.staticTexts["1/121 s · ISO 64"].exists)
        // The numbers follow the device's locale ("ƒ/1,8" on a German phone), so match the shape.
        let lens = sheet.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ƒ/1' AND label ENDSWITH 'mm'")).firstMatch
        XCTAssertTrue(lens.exists, "aperture and focal length: \(sheet.staticTexts.allElementsBoundByIndex.map { $0.label })")
        attach(app.screenshot(), named: "viewer-details")
    }

    func testTheBottomLeftZoneGoesBackSoTwoPhotosCanBeCompared() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        startCulling(app)

        let any = app.descendants(matching: .any)
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 15))

        any["cull.zone.back"].tap()
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 15), "back, deciding nothing")

        any["cull.zone.toggle"].tap()
        XCTAssertTrue(
            any["badge.pending.ui-00"].waitForExistence(timeout: 15),
            "back, look, heart: three taps in three fixed places"
        )
    }

    func testTheGridCanRemoveAFavouriteWithoutOpeningThePhoto() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        openGrid(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["grid.cell.ui-03"].waitForExistence(timeout: 25))
        XCTAssertTrue(any["badge.server.ui-03"].exists)
        any["grid.cell.ui-03"].press(forDuration: 1.2)

        let byIdentifier = app.buttons["grid.toggleFavourite.ui-03"]
        if byIdentifier.waitForExistence(timeout: 8) {
            attach(app.screenshot(), named: "grid-context-menu")
            byIdentifier.tap()
        } else {
            let byLabel = app.buttons["Remove favourite"]
            XCTAssertTrue(byLabel.waitForExistence(timeout: 8), "the context menu offers to remove it")
            byLabel.tap()
        }

        XCTAssertTrue(
            any["badge.pending.ui-03"].waitForExistence(timeout: 20),
            "the heart changed from the grid, with no viewer in between"
        )
    }

    // MARK: - The month start card

    func testPickingAMonthShowsWhatIsLeftBeforeItStartsAnything() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])

        // The ribbon column and the panel agree on the month; the primary opens its start card.
        let column = app.descendants(matching: .any)["home.ribbon.month.\(currentMonthString)"]
        XCTAssertTrue(column.waitForExistence(timeout: 10))
        column.tap()
        openMonthCard(app)

        let any = app.descendants(matching: .any)
        XCTAssertTrue(app.buttons["cullMonth.resume"].waitForExistence(timeout: 20), "a month opens on its own start card")
        XCTAssertEqual(app.buttons["cullMonth.resume"].label, "Start culling")
        XCTAssertTrue(any["cullMonth.counts"].exists, "which says how far through it you are")
        XCTAssertTrue(any["cullMonth.groups"].exists, "and splits the month into piles")
        XCTAssertTrue(any["cullMonth.cell.ui-00"].waitForExistence(timeout: 20), "with the photos of the pile you are looking at")
        XCTAssertFalse(any["cull.photo.ui-00"].exists, "and does not drop you into a Session under your thumb")
        attach(app.screenshot(), named: "cull-month")

        app.buttons["cullMonth.resume"].tap()
        XCTAssertTrue(any["cull.photo.ui-00"].waitForExistence(timeout: 20), "starting is a separate, deliberate tap")
    }

    func testTheStartCardMovesAPhotoIntoTheHeartedPileAfterASession() {
        let app = launchAndLetItSyncItself(["-FastCulliNoAutoPush"])
        startCulling(app)

        let any = app.descendants(matching: .any)
        any["cull.zone.toggle"].tap()
        XCTAssertTrue(any["badge.pending.ui-00"].waitForExistence(timeout: 15))
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.ui-01"].waitForExistence(timeout: 15))
        leaveTheViewer(app)

        let hearted = app.buttons["cullMonth.group.hearted"]
        XCTAssertTrue(hearted.waitForExistence(timeout: 20), "the piles are on the start card")
        hearted.tap()
        XCTAssertTrue(any["cullMonth.cell.ui-00"].waitForExistence(timeout: 20), "the photo you kept is in the hearted pile")
        XCTAssertTrue(
            waitUntil(timeout: 10) { app.buttons["cullMonth.resume"].label.hasPrefix("Continue at photo 2") },
            "and the card offers to continue where the Session stopped"
        )
        attach(app.screenshot(), named: "cull-month-hearted")
    }
}
