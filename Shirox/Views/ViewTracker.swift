//
//  ViewTracker.swift
//  Shirox
//
//  Created by 686udjie on 05/03/2026.
//

import SwiftUI
#if os(iOS)
import UIKit

struct ViewTracker: UIViewRepresentable {
    let onView: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            onView(uiView)
        }
    }
}

extension View {
    func captureView(onView: @escaping (UIView) -> Void) -> some View {
        self.background(ViewTracker(onView: onView))
    }
}
#endif

// MARK: - Press Style

/// How everything tappable gives under a finger: it sinks at once and springs back. With Reduce
/// Motion on it only dims.
struct PressStyle: ButtonStyle {
    /// Smaller things move more: a row 0.97, a card 0.94, a button 0.9.
    var scale: CGFloat = 0.94
    /// What the plain style does by itself; off where a button already shows it's disabled.
    var dimsWhenDisabled = false

    func makeBody(configuration: Configuration) -> some View {
        Pressed(configuration: configuration, scale: scale, dimsWhenDisabled: dimsWhenDisabled)
    }

    private struct Pressed: View {
        let configuration: Configuration
        let scale: CGFloat
        let dimsWhenDisabled: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        /// Held a moment past the touch: in a scrolling page a quick tap is pressed and let go
        /// within a frame or two, too short for anyone to see.
        @State private var isDown = false

        var body: some View {
            configuration.label
                .scaleEffect(isDown && !reduceMotion ? scale : 1)
                .opacity(isDown ? 0.85 : dimsWhenDisabled && !isEnabled ? 0.5 : 1)
                .animation(isDown ? .easeOut(duration: 0.08) : .spring(response: 0.35, dampingFraction: 0.5), value: isDown)
                .onChangeOf(configuration.isPressed) { if $0 { isDown = true } }
                .task(id: configuration.isPressed) {
                    guard !configuration.isPressed, isDown else { return }
                    try? await Task.sleep(nanoseconds: 110_000_000)
                    if !Task.isCancelled { isDown = false }
                }
        }
    }
}

/// A poster that opens its page: the page grows out of it, and shrinks back into it, from iOS 18.
struct CardLink<Destination: View, Card: View>: View {
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let card: () -> Card
    // One each: the same show can be in several rows of a page.
    @Namespace private var zoom
    @Environment(\.usesFullScreenGrid) private var isCompact

    var body: some View {
        NavigationLink {
            destination().zoomingOut(of: "card", in: zoom)
        } label: {
            card()
        }
        .buttonStyle(PressStyle())
        // The rounding cuts the whole card: a compact one's title sits in its bottom corner and lost
        // part of its first letter. Its poster is rounded already.
        .zoomSource("card", in: zoom, cornerRadius: isCompact ? 0 : 12)
    }
}

extension View {
    /// The press style for a button that was plain. A TV keeps the plain one, which shows the focus.
    func pressable(scale: CGFloat = 0.9) -> some View {
        #if os(tvOS)
        buttonStyle(.plain)
        #else
        buttonStyle(PressStyle(scale: scale, dimsWhenDisabled: true))
        #endif
    }
}
