import SwiftUI

struct CastOverlayView: View {
    let mediaTitle: String
    let episodeNumber: Int?
    let imageUrl: String?
    let deviceName: String
    /// The session is temporarily on hold (backgrounding, a network blip) and the SDK is
    /// trying to get it back. Shown rather than hidden: the transport controls genuinely
    /// don't work in this state, and silently ignoring taps is what made the old stuck
    /// cast screen feel broken.
    var isReconnecting: Bool = false
    let onDismiss: () -> Void
    /// The full-screen design's bar takes the lower part of a phone on its side.
    var leavesRoomForBar = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var isShort: Bool {
        #if os(iOS)
        leavesRoomForBar && verticalSizeClass == .compact
        #else
        false
        #endif
    }

    private var posterSize: CGSize { isShort ? CGSize(width: 74, height: 110) : CGSize(width: 160, height: 240) }

    @AppStorage("playerLiquidGlass") private var playerLiquidGlass = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Blurred artwork background — fills behind safe area
            Group {
                if let urlStr = imageUrl, let url = URL(string: urlStr) {
                    GeometryReader { geo in
                        AsyncImage(url: url) { phase in
                            if let img = phase.image {
                                img.resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()
                                    .blur(radius: 40, opaque: true)
                            } else {
                                Color.black
                            }
                        }
                    }
                } else {
                    Color.black
                }
            }
            .ignoresSafeArea()

            Color.black.opacity(0.55).ignoresSafeArea()

            // Center content
            VStack(spacing: 16) {
                if let urlStr = imageUrl, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                                .frame(width: posterSize.width, height: posterSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.5), radius: 12)
                        } else {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.white.opacity(0.1))
                                .frame(width: posterSize.width, height: posterSize.height)
                        }
                    }
                }

                VStack(spacing: 4) {
                    Text(mediaTitle)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if let ep = episodeNumber {
                        Text("common.episode \(ep)")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }

                HStack(spacing: 6) {
                    if isReconnecting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                        Text("player.reconnecting_to \(deviceName)")
                            .font(.caption.weight(.semibold))
                    } else {
                        IconView("tv.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("player.playing_on \(deviceName)")
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: .ultraThinMaterial)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)
            .padding(.bottom, isShort ? 130 : 0)

            // // Dismiss button — respects safe area so it sits at the real top
            // Button(action: onDismiss) {
            //     IconView("xmark")
            //         .font(.system(size: 18, weight: .semibold))
            //         .foregroundStyle(.white)
            //         .frame(width: 44, height: 44)
            //         .background(Color.white.opacity(0.25))
            //         .clipShape(Circle())
            //         .shadow(color: .black.opacity(0.3), radius: 6)
            // }
            // .buttonStyle(.plain)
            // .padding(.leading, 20)
            // .padding(.top, 8)
        }
    }
}
