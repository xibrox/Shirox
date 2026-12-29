import SwiftUI

// iOS 15/16 backport — shadows SwiftUI.ContentUnavailableView which requires iOS 17+
struct ContentUnavailableView: View {
    @Environment(\.usesFullScreenStates) private var isFullScreen
    private let labelContent: AnyView
    private let descriptionContent: AnyView?
    private let actionsContent: AnyView?

    init<L: View, D: View, A: View>(
        @ViewBuilder label: () -> L,
        @ViewBuilder description: () -> D,
        @ViewBuilder actions: () -> A
    ) {
        labelContent = AnyView(label())
        descriptionContent = AnyView(description())
        actionsContent = AnyView(actions())
    }

    init<L: View, D: View>(
        @ViewBuilder label: () -> L,
        @ViewBuilder description: () -> D
    ) {
        labelContent = AnyView(label())
        descriptionContent = AnyView(description())
        actionsContent = nil
    }

    init(_ title: LocalizedStringKey, systemImage name: String, description: Text? = nil) {
        labelContent = AnyView(Label { Text(title) } icon: { IconView(name) }.labelStyle(StackedLabelStyle()))
        descriptionContent = description.map { AnyView($0) }
        actionsContent = nil
    }

    static func search(text: String) -> ContentUnavailableView {
        ContentUnavailableView(
            "shared.no_results_for \(text)",
            systemImage: "magnifyingglass"
        )
    }

    var body: some View {
        if isFullScreen { fullScreen } else { centered }
    }

    private var centered: some View {
        VStack(spacing: 16) {
            labelContent
            if let desc = descriptionContent {
                desc.font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
            }
            if let act = actionsContent {
                act
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The full-screen pages' look: a title as large as a show's at the bottom left, under its icon
    /// drawn over most of the screen.
    private var fullScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            labelContent
                .environment(\.stackedLabelPart, .title)
                .labelStyle(.titleOnly)
                .font(.system(size: 38, weight: .heavy))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let desc = descriptionContent {
                desc
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let act = actionsContent {
                act.buttonStyle(FullScreenStateButtonStyle()).padding(.top, 8)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background(alignment: .center) {
            labelContent
                .environment(\.stackedLabelPart, .icon)
                .labelStyle(.iconOnly)
                .font(.system(size: 230, weight: .semibold))
                .foregroundColor(.white.opacity(0.1))
                .offset(y: -60)
                .accessibilityHidden(true)
        }
    }
}

private enum StackedLabelPart { case both, icon, title }

private struct StackedLabelPartKey: EnvironmentKey {
    static let defaultValue = StackedLabelPart.both
}

private struct UsesFullScreenStatesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set on the full-screen pages: their empty and error states take the same look.
    var usesFullScreenStates: Bool {
        get { self[UsesFullScreenStatesKey.self] }
        set { self[UsesFullScreenStatesKey.self] = newValue }
    }

    fileprivate var stackedLabelPart: StackedLabelPart {
        get { self[StackedLabelPartKey.self] }
        set { self[StackedLabelPartKey.self] = newValue }
    }
}

/// The icon over the title, or only one of them for the full-screen look, which places them apart.
private struct StackedLabelStyle: LabelStyle {
    @Environment(\.stackedLabelPart) private var part

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        switch part {
        case .both:
            VStack(spacing: 8) {
                configuration.icon.font(.system(size: 52, weight: .medium))
                configuration.title.font(.title2.weight(.semibold))
            }
            .foregroundColor(.secondary)
        case .icon: configuration.icon
        case .title: configuration.title
        }
    }
}

private struct FullScreenStateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .bold))
            .foregroundColor(.black)
            .padding(.horizontal, 28)
            .frame(height: 50)
            .background(Color.white.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

extension View {
    /// A page's loading, empty or error state in place of the page: dark like the page itself where
    /// the full-screen design is on, unchanged everywhere else. `isHome` for Home, which keeps its own
    /// look on an iPad and a Mac until the design is switched on there.
    func fullScreenState(isHome: Bool = false) -> some View {
        #if !os(tvOS)
        modifier(FullScreenState(isHome: isHome))
        #else
        self
        #endif
    }
}

#if !os(tvOS)
private struct FullScreenState: ViewModifier {
    let isHome: Bool
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var isEnabled = true
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var isWideEnabled = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isOn: Bool {
        DetailLayoutSetting.usesFullScreen(enabled: isEnabled, wide: isWideEnabled || !isHome, horizontalSizeClass: horizontalSizeClass)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .environment(\.colorScheme, .dark)
                .environment(\.usesFullScreenStates, true)
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
        } else {
            content
        }
    }
}
#endif
