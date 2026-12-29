import AVFoundation
import QuartzCore
import SwiftUI

/// How the player's picture takes the screen. Its button goes from one to the next.
enum PictureFit: CaseIterable {
    /// The whole picture, with bars where the screen has another shape.
    case fit
    /// Covers the screen, cutting off what overhangs.
    case fill
    /// The whole picture pulled to the screen's shape.
    case stretch

    var next: PictureFit {
        switch self {
        case .fit: return .fill
        case .fill: return .stretch
        case .stretch: return .fit
        }
    }

    var title: String {
        switch self {
        case .fit: return String(localized: "player.fit_picture")
        case .fill: return String(localized: "player.fill_picture")
        case .stretch: return String(localized: "player.stretch_picture")
        }
    }

    /// The button that changes to it.
    var icon: String {
        switch self {
        case .fit: return "arrow.down.right.and.arrow.up.left"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        case .stretch: return "arrow.left.arrow.right"
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }
}

/// Where a picture sits in a view.
enum VideoFrame {
    /// The rect a picture of `videoSize` takes in `bounds`: whole (fit), covering it and
    /// overhanging (fill), or exactly it (stretch). The whole of `bounds` while the size isn't known.
    static func rect(videoSize: CGSize, in bounds: CGRect, fit: PictureFit) -> CGRect {
        guard fit != .stretch, videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let widthRatio = bounds.width / videoSize.width, heightRatio = bounds.height / videoSize.height
        let scale = fit == .fill ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

#if os(iOS) || os(macOS)
/// Draws an ASS script over AVPlayer's picture as it plays, lined up with the picture
/// in Fit, Fill and Stretch. It doesn't rise with the controls: signs belong where the script put them.
/// The platform views own the display link and call `tick`.
@MainActor
final class AssOverlayDriver {
    /// How often the display link asks for a frame. Subtitles move with the picture, which runs
    /// at 24–30 frames a second; left at the screen's rate the link rendered two to five times
    /// that, and on a 120 Hz screen kept the panel at 120 Hz for the whole episode.
    static let frameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)

    let layer = CALayer()
    private var renderer: AssRenderer?
    private var script: String?
    private weak var engine: AVPlayerEngine?
    private var fit = PictureFit.fit
    private var visible = true
    private var delay = 0.0
    private var fontScale = 1.0
    private var needsRedraw = true
    private var rendering = false
    private let work = DispatchQueue(label: "shirox.ass-overlay", qos: .userInitiated)

    init() {
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    func update(script: String, engine: AVPlayerEngine, fit: PictureFit, visible: Bool,
                delay: Double, fontScale: Double) {
        if script != self.script {
            self.script = script
            renderer = nil
            layer.contents = nil
            // A script with embedded fonts can be megabytes: read it off the main thread.
            work.async { [weak self] in
                let renderer = AssRenderer(script: script)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.script == script else { return }
                        self.renderer = renderer
                        self.needsRedraw = true
                    }
                }
            }
        }
        self.engine = engine
        if fit != self.fit || visible != self.visible || fontScale != self.fontScale {
            needsRedraw = true
        }
        self.fit = fit
        self.visible = visible
        self.delay = delay
        self.fontScale = fontScale
        layer.isHidden = !visible
    }

    /// One display-link frame: draws the script at the picture's time, once the last frame's done.
    func tick(bounds: CGRect, scale: CGFloat) {
        guard visible, !rendering, let renderer, let engine, scale > 0 else { return }
        let video = VideoFrame.rect(videoSize: engine.presentationSize, in: bounds, fit: fit)
        let pixels = CGSize(width: (video.width * scale).rounded(), height: (video.height * scale).rounded())
        let time = engine.currentTime + delay
        let storage = engine.presentationSize
        let fontScale = fontScale
        let force = needsRedraw
        needsRedraw = false
        rendering = true
        work.async { [weak self] in
            let rendered = renderer.render(at: time, frameSize: pixels, storageSize: storage,
                                           fontScale: fontScale, force: force)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.rendering = false
                    guard case .frame(let frame) = rendered else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    if let frame {
                        self.layer.contents = frame.image
                        self.layer.frame = CGRect(x: video.minX + frame.rect.minX / scale,
                                                  y: video.minY + frame.rect.minY / scale,
                                                  width: frame.rect.width / scale,
                                                  height: frame.rect.height / scale)
                    } else {
                        self.layer.contents = nil
                    }
                    CATransaction.commit()
                }
            }
        }
    }

    /// The layout moved under the last frame: draw again even if the script didn't change.
    func invalidate() { needsRedraw = true }
}
#endif

#if os(iOS)
import UIKit

struct PlayerAssOverlay: UIViewRepresentable {
    let script: String
    let engine: AVPlayerEngine
    var fit: PictureFit
    var visible: Bool
    var delay: Double
    var fontScale: Double

    func makeUIView(context: Context) -> AssOverlayView { AssOverlayView() }

    func updateUIView(_ view: AssOverlayView, context: Context) {
        view.driver.update(script: script, engine: engine, fit: fit, visible: visible,
                           delay: delay, fontScale: fontScale)
    }

    static func dismantleUIView(_ view: AssOverlayView, coordinator: ()) { view.stop() }
}

final class AssOverlayView: UIView {
    let driver = AssOverlayDriver()
    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.addSublayer(driver.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The link runs only while the overlay is on screen, as on macOS. It used to start in
    /// `init` and stop only when SwiftUI dismantled the view, so an overlay taken out of the
    /// window any other way kept a 30 Hz link firing after the player had gone.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else { return }
        let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fire))
        link.preferredFrameRateRange = AssOverlayDriver.frameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        driver.invalidate()
    }

    fileprivate func tick() {
        guard let window else { return }
        driver.tick(bounds: bounds, scale: window.screen.scale)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    deinit { displayLink?.invalidate() }

    /// A display link holds its target strongly; this holds the view weakly.
    private final class DisplayLinkTarget {
        weak var view: AssOverlayView?
        init(_ view: AssOverlayView) { self.view = view }
        @objc func fire() { view?.tick() }
    }
}

#elseif os(macOS)
import AppKit

struct PlayerAssOverlay: NSViewRepresentable {
    let script: String
    let engine: AVPlayerEngine
    var fit: PictureFit
    var visible: Bool
    var delay: Double
    var fontScale: Double

    func makeNSView(context: Context) -> AssOverlayView { AssOverlayView() }

    func updateNSView(_ view: AssOverlayView, context: Context) {
        view.driver.update(script: script, engine: engine, fit: fit, visible: visible,
                           delay: delay, fontScale: fontScale)
    }

    static func dismantleNSView(_ view: AssOverlayView, coordinator: ()) { view.stop() }
}

final class AssOverlayView: NSView {
    let driver = AssOverlayDriver()
    private var link: CADisplayLink?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        // Top-left origin, as libass lays out.
        layer?.isGeometryFlipped = true
        layer?.addSublayer(driver.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let link = displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fire))
        link.preferredFrameRateRange = AssOverlayDriver.frameRateRange
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    override func layout() {
        super.layout()
        driver.invalidate()
    }

    fileprivate func tick() {
        guard let window else { return }
        driver.tick(bounds: bounds, scale: window.backingScaleFactor)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private final class DisplayLinkTarget {
        weak var view: AssOverlayView?
        init(_ view: AssOverlayView) { self.view = view }
        @objc func fire() { view?.tick() }
    }
}
#endif
