#if os(iOS)
import XCTest
import UIKit
@testable import Shirox

/// The ASS overlay over AVPlayer's picture: it draws the script as the picture plays, where the
/// script puts it within the picture, in Fit and in Fill.
@MainActor
final class PlayerAssOverlayTests: XCTestCase {

    /// One bottom-centred line for the first ten seconds, laid out on the clip's own 320×180.
    private let script = """
    [Script Info]
    ScriptType: v4.00+
    PlayResX: 320
    PlayResY: 180

    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Default,Helvetica,16,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: 0,0:00:00.00,0:00:10.00,Default,,0,0,0,,Hello there
    """

    private var engine: AVPlayerEngine!
    private var window: UIWindow!
    private var files: [URL] = []

    override func setUp() async throws {
        engine = AVPlayerEngine()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        window.isHidden = false
    }

    override func tearDown() async throws {
        engine.stop()
        engine = nil
        window.isHidden = true
        window = nil
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    private func waitUntil(_ seconds: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    private func playingOverlay(fit: PictureFit) async throws -> AssOverlayView {
        let video = try await TestVideo.make(seconds: 10)
        files.append(video)
        let ready = expectation(description: "ready")
        ready.assertForOverFulfill = false
        engine.events.itemReady = { ready.fulfill() }
        engine.load(PlaybackSource(url: video))
        engine.play()
        await fulfillment(of: [ready], timeout: 10)

        let overlay = AssOverlayView(frame: window.bounds)
        window.addSubview(overlay)
        overlay.driver.update(script: script, engine: engine, fit: fit, visible: true, delay: 0, fontScale: 1)
        let drawn = await waitUntil { overlay.driver.layer.contents != nil }
        XCTAssertTrue(drawn, "the overlay never drew the line")
        return overlay
    }

    /// Fit: the 16:9 picture sits 400×225 in the middle of 400×300, and the line at its bottom.
    func testTheLineSitsAtTheBottomOfThePicture() async throws {
        let overlay = try await playingOverlay(fit: .fit)
        let picture = VideoFrame.rect(videoSize: engine.presentationSize, in: overlay.bounds, fit: .fit)
        let line = overlay.driver.layer.frame
        XCTAssertTrue(picture.contains(line), "\(line) isn't inside the picture \(picture)")
        XCTAssertGreaterThan(line.midY, picture.midY)
        XCTAssertEqual(line.midX, picture.midX, accuracy: 20)
        overlay.stop()
    }

    /// Fill crops the picture's top and bottom off screen; the line moves down with it.
    func testFillMovesTheLineWithThePicture() async throws {
        let overlay = try await playingOverlay(fit: .fit)
        let fitted = overlay.driver.layer.frame
        overlay.driver.update(script: script, engine: engine, fit: .fill, visible: true, delay: 0, fontScale: 1)
        let moved = await waitUntil { overlay.driver.layer.frame.maxY > fitted.maxY + 10 }
        XCTAssertTrue(moved, "still at \(overlay.driver.layer.frame) after filling")
        overlay.stop()
    }

    func testTurningSubtitlesOffHidesTheLine() async throws {
        let overlay = try await playingOverlay(fit: .fit)
        overlay.driver.update(script: script, engine: engine, fit: .fit, visible: false, delay: 0, fontScale: 1)
        XCTAssertTrue(overlay.driver.layer.isHidden)
        overlay.stop()
    }

    /// Plain cues reach Picture in Picture as a script libass draws, at their own times.
    func testCuesBecomeAScriptForPictureInPicture() throws {
        let cues = [SubtitleCue(start: 1, end: 2.5, text: "One {line}\nand another"),
                    SubtitleCue(start: 3_723.45, end: 3_725, text: "Later")]
        let script = PictureInPictureSubtitles.script(cues: cues)
        XCTAssertTrue(script.contains("Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,One (line)\\Nand another"))
        XCTAssertTrue(script.contains("Dialogue: 0,1:02:03.45,1:02:05.00,"))
        let renderer = try XCTUnwrap(AssRenderer(script: script))
        let size = CGSize(width: 960, height: 540)
        guard case .frame(let shown?) = renderer.render(at: 1.5, frameSize: size) else { return XCTFail("nothing drawn") }
        XCTAssertGreaterThan(shown.rect.minY, 270)
        XCTAssertLessThanOrEqual(shown.rect.maxY, 540)
        guard case .frame(nil) = renderer.render(at: 2.8, frameSize: size) else { return XCTFail("still drawn") }
    }
}
#endif
