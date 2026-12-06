import XCTest

/// UI tests verifying the PlayerBar does not expose the removed PiP video button.
@MainActor
final class VideoUITests: KasetUITestCase {
    func testVideoButtonRemovedFromPlayerBar() {
        launchWithMockPlayerWithVideo(isPlaying: true)

        navigateToHome()

        let miniPlayerButton = app.buttons[TestAccessibilityID.PlayerBar.miniPlayerButton]
        XCTAssertTrue(waitForElement(miniPlayerButton, timeout: 10), "PlayerBar should be visible")

        let videoButton = app.buttons["playerBar.video"]
        XCTAssertFalse(videoButton.exists, "Picture-in-Picture video button should not exist in PlayerBar")
    }
}
