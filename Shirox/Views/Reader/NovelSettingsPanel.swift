#if !os(tvOS)
import SwiftUI

// What the novel readers on iOS and the Mac both draw over the text.

extension View {
    /// Liquid Glass on iOS 26, frosted material before it. Unlike the manga reader's glass this
    /// follows `scheme`, so the bars can be light on a light page.
    func novelGlass(_ shape: some Shape, enabled: Bool, scheme: ColorScheme) -> some View {
        glassChrome(shape, enabled: enabled, appearance: scheme, off: .ultraThinMaterial)
    }
}

struct NovelProgressLine: View {
    let progress: CGFloat
    let accent: Color
    let track: Color
    var onPick: (CGFloat) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(accent).frame(width: max(geo.size.width * progress, 6))
            }
            .frame(height: 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                onPick(min(max(value.location.x / geo.size.width, 0), 1))
            })
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityLabel("common.progress")
        .accessibilityValue(Double(progress).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            onPick(min(max(progress + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }
}

// MARK: - Settings panel

enum NovelPanel { case themes, text, font }

struct NovelSettingsPanel: View {
    @Binding var prefs: NovelPrefs
    @Binding var panel: NovelPanel?
    let snapshot: NovelPrefs
    /// Already adjusted for the app's light or dark appearance.
    let accent: Color
    let onAccent: Color
    let glass: Bool
    /// The chapter being read, as its own preview.
    let sample: (title: String, body: [[NovelRun]])

    // Not private: that would make the memberwise initialiser private too.
    @Environment(\.colorScheme) var scheme
    @State var sizeText = ""
    @FocusState var sizeFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            switch panel ?? .themes {
            case .themes: themesPage
            case .text: textPage
            case .font: fontPage
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
        .frame(maxWidth: 520)
        .padding(.horizontal, 8)
        .onAppear { sizeText = "\(prefs.sizePercent)%" }
        .onChangeOf(prefs.sizePercent) { sizeText = "\($0)%" }
        .onChangeOf(sizeFocused) { focused in
            if focused { sizeText = "" } else { commitSize() }
        }
        .onDisappear { commitSize() }
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("common.done") { sizeFocused = false }
            }
        }
        #endif
    }

    private var handle: some View {
        Capsule()
            .fill(Color.secondary)
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 16)
            .contentShape(Rectangle())
            .gesture(DragGesture().onEnded { value in
                withAnimation(.easeInOut(duration: 0.25)) {
                    if value.translation.height < -20 {
                        panel = .text
                    } else if value.translation.height > 40 {
                        panel = panel == .themes ? nil : .themes
                    }
                }
            })
    }

    private func header(_ title: String, back: NovelPanel) -> some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { panel = back }
            } label: {
                IconView("chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .novelGlass(Circle(), enabled: glass, scheme: scheme)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("common.back")
            Spacer()
            Text(title).font(.headline)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
    }

    // MARK: Themes and size

    private var themesPage: some View {
        VStack(spacing: 14) {
            handle
            HStack {
                Button("common.cancel") {
                    sizeText = "\(snapshot.sizePercent)%"
                    prefs = snapshot
                    close()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                Spacer()
                Text("reader.themes_and_text").font(.headline)
                Spacer()
                Button {
                    commitSize()
                    close()
                } label: {
                    Text("common.done")
                        .font(.body.weight(.bold))
                        .foregroundStyle(onAccent)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(NovelTheme.allCases, id: \.self) { theme in
                    themeTile(theme)
                }
            }
            sizeRow
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { panel = .text }
            } label: {
                HStack {
                    Text("reader.customize_text")
                    Spacer()
                    IconView("chevron.right").foregroundStyle(accent)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func themeTile(_ theme: NovelTheme) -> some View {
        Button { prefs.theme = theme } label: {
            VStack(spacing: 2) {
                Text(verbatim: "Aa").font(.system(size: 22, design: .serif))
                Text(theme.name).font(.caption)
            }
            .foregroundStyle(Color(theme.foreground))
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .background(Color(theme.background), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(prefs.theme == theme ? accent : Color.primary.opacity(0.12),
                            lineWidth: prefs.theme == theme ? 3 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(prefs.theme == theme ? .isSelected : [])
    }

    private var sizeRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                sizeButton(points: 15, delta: -10, label: String(localized: "reader.smaller_text"))
                Divider().frame(height: 24)
                sizeButton(points: 26, delta: 10, label: String(localized: "reader.larger_text"))
            }
            .background(Color.primary.opacity(0.1), in: Capsule())

            TextField("100%", text: $sizeText)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .focused($sizeFocused)
                .frame(width: 70, height: 40)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            Button("common.reset") {
                sizeFocused = false
                prefs.sizePercent = 100
                sizeText = "100%"
            }
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(accent)
        }
    }

    private func sizeButton(points: CGFloat, delta: Int, label: String) -> some View {
        Button {
            sizeFocused = false
            prefs.resize(by: delta)
        } label: {
            Text("A")
                .font(.system(size: points))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func commitSize() {
        if let value = Int(sizeText.filter(\.isNumber)) {
            prefs.sizePercent = min(max(value, NovelPrefs.sizeRange.lowerBound), NovelPrefs.sizeRange.upperBound)
        }
        sizeText = "\(prefs.sizePercent)%"
    }

    private func close() {
        sizeFocused = false
        withAnimation(.easeInOut(duration: 0.25)) { panel = nil }
    }

    // MARK: Customize text

    private var sampleText: NSAttributedString {
        NovelTypesetter.document(label: nil, title: sample.title, body: sample.body, prefs: prefs)
    }

    private var textPage: some View {
        VStack(spacing: 10) {
            handle
            header(String(localized: "reader.customize_text"), back: .themes)
            NovelPageText(text: sampleText, insets: EdgeInsets(top: 10, leading: CGFloat(prefs.spacing.margin),
                                                              bottom: 0, trailing: CGFloat(prefs.spacing.margin)))
                .frame(height: 170)
                .clipped()
                .background(Color(prefs.theme.background), in: RoundedRectangle(cornerRadius: 18))

            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { panel = .font }
                    } label: {
                        HStack {
                            Text("settings.subtitle_font")
                            Spacer()
                            Text(NovelFont.named(prefs.font).name).foregroundStyle(accent)
                            IconView("chevron.right").foregroundStyle(accent)
                        }
                        .font(.body.weight(.medium))
                        .padding(.horizontal, 16)
                        .frame(height: 52)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    presets

                    if prefs.isCustom { sliders }

                    Picker("reader.text_alignment", selection: $prefs.alignment) {
                        ForEach(NovelAlignment.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    Toggle("reader.first_line_indent", isOn: $prefs.indent)
                        .tint(accent)
                        .padding(.horizontal, 6)
                }
            }
            .frame(maxHeight: 300)
        }
    }

    private var presets: some View {
        HStack(spacing: 6) {
            presetTile(String(localized: "reader.spacing_compact"), .compact, gap: 4)
            presetTile(String(localized: "reader.spacing_comfortable"), .comfortable, gap: 7)
            presetTile(String(localized: "reader.spacing_airy"), .airy, gap: 11)
            tile(String(localized: "reader.spacing_custom"), selected: prefs.isCustom) {
                prefs.useCustom()
            } icon: {
                IconView("slider.horizontal.3").font(.system(size: 26, weight: .semibold))
            }
        }
    }

    /// The lines in a preset's picture follow the chosen alignment.
    private func presetTile(_ name: String, _ preset: NovelSpacing, gap: CGFloat) -> some View {
        tile(name, selected: !prefs.isCustom && prefs.spacing == preset) {
            prefs.usePreset(preset)
        } icon: {
            VStack(alignment: prefs.alignment.stack, spacing: gap) {
                Capsule().frame(width: 40, height: 3)
                Capsule().frame(width: 40, height: 3)
                Capsule().frame(width: prefs.alignment == .justify ? 40 : 28, height: 3)
            }
        }
    }

    private func tile<Icon: View>(_ name: String, selected: Bool, action: @escaping () -> Void,
                                  @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                icon().frame(height: 34)
                Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 92)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(selected ? accent : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sliders: some View {
        VStack(spacing: 8) {
            slider(String(localized: "reader.line_spacing"), \.line, 1...2.2, 0.05,
                   String(format: "%.2f×", prefs.spacing.line))
            slider(String(localized: "reader.paragraph_spacing"), \.paragraph, 0...2, 0.1,
                   String(format: "%.1f", prefs.spacing.paragraph))
            slider(String(localized: "reader.page_margins"), \.margin, 10...48, 2,
                   String(format: "%.0f", prefs.spacing.margin))
            slider(String(localized: "reader.letter_spacing"), \.letter, 0...0.2, 0.01,
                   String(format: "%.2f", prefs.spacing.letter))
            slider(String(localized: "reader.word_spacing"), \.word, 0...0.5, 0.01,
                   String(format: "%.2f", prefs.spacing.word))
        }
    }

    private func slider(_ name: String, _ path: WritableKeyPath<NovelSpacing, Double>,
                        _ range: ClosedRange<Double>, _ step: Double, _ shown: String) -> some View {
        let standard = NovelSpacing.comfortable[keyPath: path]
        let value = Binding<Double>(get: { prefs.spacing[keyPath: path] },
                                    set: { prefs.spacing[keyPath: path] = ($0 / step).rounded() * step })
        return VStack(spacing: 2) {
            HStack(spacing: 8) {
                Text(name)
                if abs(value.wrappedValue - standard) > 0.001 {
                    Button("common.reset") { value.wrappedValue = standard }
                        .buttonStyle(.plain)
                        .font(.footnote)
                        .foregroundStyle(accent)
                }
                Spacer()
                Text(shown).monospacedDigit()
            }
            .frame(height: 24)
            Slider(value: value, in: range)
                .tint(accent)
                .accessibilityLabel(name)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: Font

    private var fontPage: some View {
        VStack(spacing: 10) {
            handle
            header(String(localized: "settings.subtitle_font"), back: .text)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(NovelFont.installed) { font in
                        Button { prefs.font = font.id } label: {
                            HStack {
                                Text(font.name).font(Font(font.font(size: 17) as CTFont))
                                Spacer()
                                if prefs.font == font.id {
                                    IconView("checkmark").foregroundStyle(accent)
                                }
                            }
                            .padding(.horizontal, 18)
                            .frame(height: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 18)
                    }
                }
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
            }
            .frame(maxHeight: 480)
        }
    }
}
#endif
