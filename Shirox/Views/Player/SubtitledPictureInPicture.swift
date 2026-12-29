#if os(iOS)
import AVFoundation
import AVKit
import CoreMedia
import UIKit

/// The subtitles Picture in Picture draws, and the viewer's settings for them.
struct PictureInPictureSubtitles: Sendable {
    enum Source: Sendable {
        case ass(String)
        case cues([SubtitleCue])
    }

    let source: Source
    let delay: Double
    let fontScale: Double

    /// What libass reads.
    var script: String {
        switch source {
        case .ass(let script): return script
        case .cues(let cues): return Self.script(cues: cues)
        }
    }

    /// Plain cues as an ASS script: white, outlined, at the bottom.
    static func script(cues: [SubtitleCue]) -> String {
        func time(_ seconds: Double) -> String {
            let hundredths = Int((max(seconds, 0) * 100).rounded())
            return String(format: "%d:%02d:%02d.%02d", hundredths / 360_000, hundredths / 6_000 % 60,
                          hundredths / 100 % 60, hundredths % 100)
        }
        let lines = cues.map { cue in
            // Braces open an override in ASS.
            let text = cue.text.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
                .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "\\N")
            return "Dialogue: 0,\(time(cue.start)),\(time(cue.end)),Default,,0,0,0,,\(text)" // i18n-ignore: ASS format
        }
        return """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 640
        PlayResY: 360
        WrapStyle: 0
        ScaledBorderAndShadow: yes

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Helvetica Neue,24,&H00FFFFFF,&H00FFFFFF,&H00000000,&H80000000,-1,0,0,0,100,100,0,0,1,1.5,0,2,20,20,16,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """ + lines.joined(separator: "\n") + "\n"
    }

    /// Whether it's the same track as `other`, told without comparing every line.
    func isSameTrack(as other: PictureInPictureSubtitles) -> Bool {
        switch (source, other.source) {
        case (.ass(let one), .ass(let two)): return one == two
        case (.cues(let one), .cues(let two)): return one.count == two.count && one.first?.id == two.first?.id
        default: return false
        }
    }
}

/// Puts the subtitles into Picture in Picture over AVPlayer. iOS shows the player's bare picture there,
/// without what the app draws over it, and starts it by itself when the app is left, when there's
/// no time to move to another engine. So once it runs, its content becomes a layer fed with
/// AVPlayer's own frames, the subtitles drawn into them.
@MainActor
final class SubtitledPictureInPicture: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    private let layer = AVSampleBufferDisplayLayer()
    private weak var controller: AVPictureInPictureController?
    private weak var player: AVPlayer?
    private weak var playerLayer: AVPlayerLayer?
    private let subtitles: () -> PictureInPictureSubtitles?
    private var shown: PictureInPictureSubtitles?
    private var item: AVPlayerItem?
    private var frames: SubtitledFrames?
    private var timebase: CMTimebase?
    private var syncTimer: Timer?
    private var rate: Float = 1

    /// nil when there's nothing to draw: the player's own picture does then.
    init?(controller: AVPictureInPictureController, playerLayer: AVPlayerLayer,
          subtitles: @escaping () -> PictureInPictureSubtitles?) {
        guard let player = playerLayer.player, player.currentItem != nil, subtitles() != nil else { return nil }
        self.controller = controller
        self.player = player
        self.playerLayer = playerLayer
        self.subtitles = subtitles
        super.init()
        if player.rate > 0 { rate = player.rate }
        var created: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &created)
        timebase = created
        layer.controlTimebase = created
        layer.videoGravity = .resizeAspect
        layer.frame = playerLayer.bounds
        playerLayer.addSublayer(layer)
        sync()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    /// Picture in Picture is over: AVPlayer's own picture again.
    func stop() {
        syncTimer?.invalidate()
        syncTimer = nil
        frames?.stop()
        frames = nil
        layer.removeFromSuperlayer()
        if let playerLayer { controller?.contentSource = .init(playerLayer: playerLayer) }
    }

    /// The clock and the button follow the player, and a new episode or track is picked up.
    private func sync() {
        guard let player else { return }
        if player.rate > 0 { rate = player.rate }
        if let timebase {
            CMTimebaseSetTime(timebase, time: player.currentTime())
            CMTimebaseSetRate(timebase, rate: Double(player.rate))
        }
        controller?.invalidatePlaybackState()
        let wanted = subtitles()
        let isSameTrack = wanted.map { new in shown.map { $0.isSameTrack(as: new) } ?? false } ?? (shown == nil)
        guard let item = player.currentItem, item !== self.item || !isSameTrack else { return }
        self.item = item
        shown = wanted
        frames?.stop()
        let layer = layer, timebase = timebase
        frames = SubtitledFrames(item: item, subtitles: wanted) { [weak self] buffer, isFirst in
            MPVPictureInPicture.enqueue(buffer, on: layer, timebase: timebase)
            guard isFirst else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.takeOver() } }
        }
    }

    /// The window moves to the layer once that has a picture: given an empty one, it would close.
    private func takeOver() {
        guard frames != nil, let controller, controller.contentSource?.sampleBufferDisplayLayer !== layer else { return }
        controller.contentSource = .init(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        Logger.shared.log("[PiP] Drawing the subtitles into the picture", type: "Player")
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            if playing { player?.rate = rate } else { player?.pause() }
            sync()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            guard let duration = player?.currentItem?.duration, duration.isNumeric else {
                return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
            }
            return CMTimeRange(start: .zero, duration: duration)
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { player?.timeControlStatus == .paused }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            guard let player else { return completionHandler() }
            player.seek(to: player.currentTime() + skipInterval)
            sync()
            completionHandler()
        }
    }
}

/// AVPlayer's frames with the subtitles drawn into them, on a queue of its own. On the CPU, which
/// keeps working in the background, and no wider than the window ever is.
private final class SubtitledFrames: @unchecked Sendable {
    private static let maxWidth: CGFloat = 960

    private let queue = DispatchQueue(label: "shirox.pip.subtitles", qos: .userInteractive)
    private let item: AVPlayerItem
    private let output: AVPlayerItemVideoOutput
    private let onFrame: (CVPixelBuffer, _ isFirst: Bool) -> Void
    private let delay: Double
    private let fontScale: Double
    private let storageSize: CGSize
    private let timer: DispatchSourceTimer
    /// Made and used on `queue`.
    private var renderer: AssRenderer?
    private var drawn: AssFrame?
    private var isFirst = true

    @MainActor
    init(item: AVPlayerItem, subtitles: PictureInPictureSubtitles?, onFrame: @escaping (CVPixelBuffer, _ isFirst: Bool) -> Void) {
        self.item = item
        self.onFrame = onFrame
        delay = subtitles?.delay ?? 0
        fontScale = subtitles?.fontScale ?? 1
        storageSize = item.presentationSize
        let video = storageSize.width > 0 && storageSize.height > 0 ? storageSize : CGSize(width: 1_920, height: 1_080)
        let width = min(video.width, Self.maxWidth)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(width / 2) * 2,
            kCVPixelBufferHeightKey as String: Int(width * video.height / video.width / 2) * 2,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
        ])
        item.add(output)
        timer = DispatchSource.makeTimerSource(queue: queue)
        queue.async { [weak self] in self?.renderer = subtitles.flatMap { AssRenderer(script: $0.script) } }
        timer.schedule(deadline: .now(), repeating: 1.0 / 60)
        timer.setEventHandler { [weak self] in self?.draw() }
        timer.resume()
    }

    @MainActor
    func stop() {
        timer.cancel()
        item.remove(output)
    }

    private func draw() {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        if case .frame(let frame)? = renderer?.render(at: time.seconds + delay, frameSize: CGSize(width: width, height: height),
                                                      storageSize: storageSize, fontScale: fontScale) {
            drawn = frame
        }
        if let drawn {
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            // Core Graphics counts from the bottom.
            context?.draw(drawn.image, in: CGRect(x: drawn.rect.minX, y: CGFloat(height) - drawn.rect.maxY,
                                                  width: drawn.rect.width, height: drawn.rect.height))
            CVPixelBufferUnlockBaseAddress(buffer, [])
        }
        onFrame(buffer, isFirst)
        isFirst = false
    }
}
#endif
