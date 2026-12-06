import XCTest

/// End-to-end UI tests for the Local Apple Photos tab: permission flow, culling with hearts and
/// deletion flagging (trash button + swipe down), batch-saving hearts, and previewing + deleting
/// flagged photos in the Delete Review screen.
final class LocalModeSmokeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchLocal(_ extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliLocalTab"] + extraArgs
        app.launch()
        return app
    }

    func testLocalCullFlagForDeletionReviewAndBatchDelete() {
        let app = launchLocal()
        let any = app.descendants(matching: .any)

        // 1. Local Home loads directly from Apple Photos with zero downloading.
        XCTAssertTrue(any["localHome"].waitForExistence(timeout: 25))
        let primary = app.buttons["local.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 20))
        XCTAssertEqual(primary.label, "Start culling")
        attach(app.screenshot(), named: "local-home-initial")

        // 2. Open the month card and start culling.
        primary.tap()
        XCTAssertTrue(any["cullMonth"].waitForExistence(timeout: 20))
        let resume = app.buttons["cullMonth.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()

        XCTAssertTrue(any["cull.photo.local-cur-00"].waitForExistence(timeout: 20))
        dismissTheGuide(app)

        // 3. Heart photo 0, advance to photo 1, mark photo 1 for deletion via trash pill button.
        any["cull.zone.toggle"].tap()
        XCTAssertTrue(any["badge.pending.local-cur-00"].waitForExistence(timeout: 10))
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.local-cur-01"].waitForExistence(timeout: 10))

        let trashButton = app.buttons["cull.toggleDelete"]
        XCTAssertTrue(trashButton.waitForExistence(timeout: 10))
        trashButton.tap()
        XCTAssertTrue(any["badge.delete.local-cur-01"].waitForExistence(timeout: 10))
        attach(app.screenshot(), named: "local-cull-flagged-deletion")

        // 4. Advance to photo 2 and swipe down to mark photo 2 for deletion & auto-advance to photo 3.
        any["cull.zone.next"].tap()
        XCTAssertTrue(any["cull.photo.local-cur-02"].waitForExistence(timeout: 10))
        app.swipeDown()
        XCTAssertTrue(
            any["cull.photo.local-cur-03"].waitForExistence(timeout: 15),
            "swiping down in Local culling marks the photo for deletion and advances"
        )

        // 5. Return to Local Home and check both pending strips.
        leaveTheViewer(app)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(any["local.deleteStrip"].waitForExistence(timeout: 15))
        XCTAssertTrue(any["local.heartsStrip"].waitForExistence(timeout: 15))
        attach(app.screenshot(), named: "local-home-pending-strips")

        // 6. Save pending hearts in one batch.
        app.buttons["local.applyHearts"].tap()
        XCTAssertTrue(
            waitUntil(timeout: 15) { !any["local.heartsStrip"].exists },
            "applying hearts clears the pending hearts strip"
        )

        // 7. Open Review & delete preview grid, rescue photo 1, and batch-delete photo 2.
        app.buttons["local.reviewDelete"].tap()
        XCTAssertTrue(any["local.deleteReview"].waitForExistence(timeout: 15))
        XCTAssertTrue(any["local.deleteReview.cell.local-cur-01"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["local.deleteReview.cell.local-cur-02"].waitForExistence(timeout: 10))
        attach(app.screenshot(), named: "local-delete-review")

        // Keep local-cur-01 right from the preview card.
        app.buttons["local.deleteReview.keep.local-cur-01"].tap()
        XCTAssertTrue(
            waitUntil(timeout: 10) { !any["local.deleteReview.cell.local-cur-01"].exists },
            "tapping Keep removes the photo from the deletion queue"
        )

        // Delete the remaining photo.
        let confirm = app.buttons["local.deleteReview.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()

        XCTAssertTrue(
            any["local.deleteReview.empty"].waitForExistence(timeout: 15),
            "confirming deletion moves the batch to Recently Deleted and shows confirmation"
        )
        attach(app.screenshot(), named: "local-delete-review-done")

        // 8. Return to Local Home and verify switching to the Immich tab works too.
        app.buttons["local.deleteReview.done"].tap()
        XCTAssertTrue(any["localHome"].waitForExistence(timeout: 15))
        XCTAssertFalse(any["local.deleteStrip"].exists)

        let immichTab = app.buttons["Immich"]
        XCTAssertTrue(immichTab.waitForExistence(timeout: 10))
        immichTab.tap()
        XCTAssertTrue(any["home"].waitForExistence(timeout: 15))
    }

    func testPermissionRequestAndOnboardingUseLocalFlow() {
        // 1. Permission prompt when launched straight on Local tab with undetermined permission.
        let app = launchLocal(["-FastCulliLocalNotDetermined"])
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["local.permissionCard"].waitForExistence(timeout: 20))
        attach(app.screenshot(), named: "local-permission-prompt")

        app.buttons["local.requestAccess"].tap()
        XCTAssertTrue(app.buttons["local.primary"].waitForExistence(timeout: 20))

        // 2. Fresh install without Immich: Welcome Guide -> Local Setup -> pure Local-only mode (no Immich tab).
        let fresh = XCUIApplication()
        fresh.launchArguments += ["-FastCulliUITest", "-FastCulliNoAutoSync", "-FastCulliUnconfigured", "-FastCulliLocalNotDetermined"]
        fresh.launch()
        let freshAny = fresh.descendants(matching: .any)
        XCTAssertTrue(freshAny["onboarding.welcome"].waitForExistence(timeout: 25))
        attach(fresh.screenshot(), named: "welcome-guide")

        fresh.buttons["welcome.useLocal"].tap()
        XCTAssertTrue(freshAny["onboarding.localSetup"].waitForExistence(timeout: 15))
        attach(fresh.screenshot(), named: "welcome-local-setup")

        fresh.buttons["onboarding.localAllow"].tap()
        XCTAssertTrue(freshAny["localHome"].waitForExistence(timeout: 20))
        XCTAssertTrue(fresh.buttons["local.primary"].waitForExistence(timeout: 15))
        XCTAssertFalse(fresh.buttons["Immich"].exists, "Local-only mode hides the unused Immich tab")
        attach(fresh.screenshot(), named: "local-only-home")

        // 3. Settings in Local-only mode stays clean and offers optional Immich setup + Welcome guide.
        fresh.buttons["local.settings"].tap()
        XCTAssertTrue(freshAny["settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(freshAny["settings.setupImmich"].waitForExistence(timeout: 10))
        XCTAssertFalse(freshAny["settings.serverURL"].exists, "Local-only Settings hides Immich server fields")
        attach(fresh.screenshot(), named: "local-only-settings")
    }
}
