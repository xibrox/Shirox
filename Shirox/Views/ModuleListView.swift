import SwiftUI
import UniformTypeIdentifiers

struct ModuleListView: View {
    @EnvironmentObject private var moduleManager: ModuleManager
    @ObservedObject private var providerManager = ProviderManager.shared
    @ObservedObject private var discovery = DiscoverySource.shared
    @ObservedObject private var simklAuth = SimklAuthManager.shared
    @Environment(\.dismiss) private var dismiss
    /// In a sheet, a Done button closes it — a Mac's sheet can't be swiped away.
    var showsDone = false
    @State private var isRefreshing = false
    /// Why one of the app's own modules couldn't be added.
    @State private var addModuleError: String?
    @State private var isAddingLocalModule = false
    @State private var isAddingJellyfinModule = false
    @State private var isCheckingAll = false
    /// Set after Check All finds broken modules, to offer removing them.
    @State private var offerRemovingBroken = false
    /// A module just added whose check failed, to keep or remove.
    @State private var failedNewModule: (module: ModuleDefinition, step: ModuleCheckStep, reason: String)?
    @State private var showsAddModule = false
    /// The add sheet installed something, to check once it's gone.
    @State private var didAddModule = false
    /// One kind of module, or nil for all of them.
    @State private var kind: ModuleKind?
    @State private var query = ""
    /// The module whose script is open in the editor.
    @State private var editingScriptOf: ModuleDefinition?
    #if !os(tvOS)
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// The full-screen design: the source in use large at the top on its own colours, the
    /// others as bare rows. In the system's light or dark, like the rest of Settings.
    private var usesFullScreen: Bool {
        #if !os(tvOS)
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
        #else
        false
        #endif
    }

    private var sideMargin: CGFloat { usesFullScreen ? 24 : 16 }

    private static var localFilesBlurb: String {
        #if os(macOS) || targetEnvironment(macCatalyst)
        String(localized: "modules.watch_video_files_from_your")
        #else
        String(localized: "modules.watch_videos_from_your_devices")
        #endif
    }

    private let localFilesModuleURL = "https://raw.githubusercontent.com/xibrox/local-files-module/refs/heads/main/local.json"
    private let jellyfinModuleURL = "https://raw.githubusercontent.com/xibrox/jellyfin-module/refs/heads/main/jellyfin.json"

    var body: some View {
        List {
            if usesFullScreen {
                Group {
                    inUseHeader
                    errorSections
                    filterSection
                    groupSections
                }
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                .listSectionSeparator(.hidden)
                #endif
            } else {
                errorSections
                filterSection
                groupSections
            }
        }
            .softScrollEdges()
            #if os(iOS)
            .modifier(ModuleListStyle(isPlain: usesFullScreen))
            #elseif !os(tvOS)
            .listStyle(.inset)
            #endif
            .hideScrollContentBackground()
            #if os(iOS)
            .scrollDismissesKeyboardImmediately()
            #endif
            #if os(iOS)
            .background(Color(.systemBackground))
            #elseif os(tvOS)
            // tvOS has no system background color, so the list sits on the system's own backdrop.
            #else
            .background(Color(NSColor.windowBackgroundColor))
            #endif
            .navigationTitle("common.modules")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                // In the bar, so it's a tap away however long the list is.
                ToolbarItem(placement: .automatic) {
                    Button { showsAddModule = true } label: {
                        IconView("plus")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("modules.add_module")
                }
                ToolbarItem(placement: .automatic) {
                    if isRefreshing || isCheckingAll {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        maintenanceMenu
                    }
                }
                #if os(iOS)
                ToolbarItem(placement: .automatic) {
                    EditButton()
                }
                #endif
            }
            .modifier(DoneItem(isShown: showsDone) { dismiss() })
            .confirmationDialog(
                brokenTitle,
                isPresented: $offerRemovingBroken,
                titleVisibility: .visible
            ) {
                Button(moduleManager.brokenModules.count == 1 ? String(localized: "modules.remove_it") : String(localized: "modules.remove_them"), role: .destructive) {
                    moduleManager.brokenModules.forEach(removeModule)
                }
                Button("modules.keep", role: .cancel) {}
            } message: {
                Text(moduleManager.brokenModules.map(\.sourceName).joined(separator: ", "))
            }
            .alert(
                String(localized: "modules.this_module_may_not_work"),
                isPresented: Binding(get: { failedNewModule != nil }, set: { if !$0 { failedNewModule = nil } }),
                presenting: failedNewModule
            ) { failed in
                Button("common.remove", role: .destructive) { removeModule(failed.module) }
                Button("modules.keep", role: .cancel) {}
            } message: { failed in
                Text("modules.was_added_but_a_test \(failed.module.sourceName) \(failed.step.label.lowercased()) \(failed.reason)")
            }
        #if !os(tvOS)
        .sheet(item: Binding(get: { editingScriptOf.map(EditingScript.init) },
                             set: { editingScriptOf = $0?.module })) { editing in
            NavigationStack {
                ModuleScriptEditorView(moduleID: editing.module.id)
            }
            .environmentObject(moduleManager)
            #if os(macOS)
            .frame(minWidth: 640, minHeight: 520)
            #endif
        }
        #endif
        .sheet(isPresented: $showsAddModule, onDismiss: {
            if didAddModule { checkNewModule() }
            didAddModule = false
        }, content: {
            NavigationStack {
                AddModuleView { didAddModule = true }
            }
            .environmentObject(moduleManager)
            .appTint()
            .macSheetFrame()
        })
        // The add sheet shows the repo of a link pasted there itself.
        .sheet(item: Binding(get: { showsAddModule ? nil : moduleManager.pendingRepo },
                             set: { if !showsAddModule { moduleManager.pendingRepo = $0 } })) { repo in
            ExtensionRepoSheet(repo: repo)
                .environmentObject(moduleManager)
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 560)
                #endif
        }
    }

    @ViewBuilder private var errorSections: some View {
        if let error = addModuleError {
            Section {
                ModuleErrorBanner(message: error)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            #if !os(tvOS)
            .listRowSeparator(.hidden)
            #endif
        }

        // A failed add copies its message into `addModuleError` too — shown once, above.
        if let error = moduleManager.errorMessage, error != addModuleError {
            Section {
                ModuleErrorBanner(message: error)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            #if !os(tvOS)
            .listRowSeparator(.hidden)
            #endif
        }
    }

    /// Runs over every module: updates, and a search, episodes and a stream from each.
    private var maintenanceMenu: some View {
        Menu {
            Button {
                Task {
                    isRefreshing = true
                    await moduleManager.checkForUpdates()
                    isRefreshing = false
                }
            } label: {
                Label("settings.check_for_updates", icon: "arrow.clockwise")
            }
            Button {
                Task {
                    isCheckingAll = true
                    await moduleManager.checkAll()
                    isCheckingAll = false
                    offerRemovingBroken = !moduleManager.brokenModules.isEmpty
                }
            } label: {
                Label("modules.check_all_modules", icon: "checkmark.shield")
            }
        } label: {
            IconView("ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
        }
        .disabled(moduleManager.modules.isEmpty)
    }

    // MARK: - Groups

    /// Novels only once there are some: most people have none, and the picker is narrow.
    private var shownKinds: [ModuleKind] {
        ModuleKind.allCases.filter { kind in kind != .novel || moduleManager.modules.contains { $0.kind == .novel } }
    }

    /// One kind at a time, and a name to look for once the list is long.
    @ViewBuilder private var filterSection: some View {
        if !moduleManager.modules.isEmpty {
            Section {
                VStack(spacing: 12) {
                    Picker("common.modules", selection: $kind.animation(.easeInOut(duration: 0.2))) {
                        Text("common.all").tag(ModuleKind?.none)
                        ForEach(shownKinds) { Text($0.title).tag(Optional($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if moduleManager.modules.count > 8 {
                        ModuleFindField(query: $query)
                    }
                }
                .padding(.horizontal, sideMargin)
                .padding(.top, usesFullScreen ? 20 : 8)
                .padding(.bottom, 8)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            #if !os(tvOS)
            .listRowSeparator(.hidden)
            #endif
        }
    }

    @ViewBuilder private var groupSections: some View {
        let groups = ModuleGrouping.groups(moduleManager.modules, pinned: moduleManager.pinned, kind: kind, query: query)
        if let pinned = groups.first(where: { $0.kind == nil }) {
            section(pinned, title: String(localized: "modules.pinned"))
        }
        if kind == nil || kind == .shirox {
            shiroxSection(groups.first { $0.kind == .shirox })
        }
        ForEach(groups.filter { $0.kind != nil && $0.kind != .shirox }) { group in
            section(group, title: group.kind?.title ?? "")
        }
        if kind != .shirox, moduleManager.modules.allSatisfy({ $0.kind == .shirox }) {
            Section {
                emptyModulesView
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        } else if groups.isEmpty, kind != nil && kind != .shirox || !query.isEmpty {
            Text("common.no_results")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .listRowBackground(Color.clear)
        }
    }

    private func section(_ group: ModuleGroup, title: String) -> some View {
        Section {
            rows(group)
        } header: {
            sectionTitle(title)
        }
    }

    /// What comes with the app: the built-in sources, videos on the device and Jellyfin.
    private func shiroxSection(_ group: ModuleGroup?) -> some View {
        Section {
            // Home and Search from Simkl are offered while signed in, as its search needs the account.
            ForEach((ProviderType.userProviders + [.simkl])
                .filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }, id: \.self) { type in
                builtInProviderRow(type)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if let group { rows(group) }
            if query.isEmpty {
                Group {
                    if !moduleManager.modules.contains(where: \.isLocalPlayback) {
                        promoRow(icon: "folder.badge.plus", title: "modules.play_local_files", blurb: Text(Self.localFilesBlurb),
                                 isAdding: isAddingLocalModule, link: localFilesModuleURL) {
                            addOwnModule(localFilesModuleURL, isAdding: $isAddingLocalModule)
                        }
                    }
                    if !moduleManager.modules.contains(where: \.isJellyfin) {
                        promoRow(icon: "server.rack", title: "modules.connect_jellyfin", blurb: Text("modules.stream_your_own_jellyfin_server"),
                                 isAdding: isAddingJellyfinModule, link: jellyfinModuleURL) {
                            addOwnModule(jellyfinModuleURL, isAdding: $isAddingJellyfinModule)
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        } header: {
            sectionTitle(ModuleKind.shirox.title)
        }
    }

    private func rows(_ group: ModuleGroup) -> some View {
        ForEach(group.modules) { module in
            moduleRow(module)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .contextMenu {
                    pinButton(module)
                    seanimeDubAction(module)
                    shareModuleActions(module)
                    #if !os(tvOS)
                    Button {
                        editingScriptOf = module
                    } label: {
                        Label("modules.edit_script", icon: "chevron.left.forwardslash.chevron.right")
                    }
                    if #available(iOS 16.0, macOS 13.0, *), let files = ModuleShareFiles.urls(for: module) {
                        ShareLink(items: files) {
                            Label("modules.share_as_files", icon: "doc.on.doc")
                        }
                    }
                    #endif
                    Button {
                        Task { await moduleManager.check(module) }
                    } label: {
                        Label("modules.check_again", icon: "checkmark.shield")
                    }
                    .disabled(moduleManager.checking.contains(module.id))
                    Button(role: .destructive) {
                        removeModule(module)
                    } label: {
                        Label("common.remove", icon: "trash")
                    }
                }
                #if !os(tvOS)
                .swipeActions(edge: .leading) { pinButton(module) }
                #endif
        }
        .onMove { moduleManager.moveModules(in: group.modules, from: $0, to: $1) }
    }

    private func pinButton(_ module: ModuleDefinition) -> some View {
        let isPinned = moduleManager.pinned.contains(module.id)
        return Button {
            withAnimation { moduleManager.togglePin(module) }
        } label: {
            Label(isPinned ? LocalizedStringKey("modules.unpin") : LocalizedStringKey("modules.pin"),
                  icon: isPinned ? "bookmark.slash" : "bookmark")
        }
    }

    /// The source in use, as large as a show's title.
    private var inUseHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            inUseIcon
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(moduleManager.activeModule?.sourceName ?? chosenProvider.displayName)
                    .font(.system(size: 38, weight: .heavy))
                    .tracking(-1.1)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                if let module = moduleManager.activeModule {
                    moduleFacts(module)
                    checkStatus(module)
                } else {
                    Text(Self.blurb(of: chosenProvider))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        // Up under the clock and gone by the rows below.
        .background(alignment: .top) {
            inUseIcon
                .frame(width: 420, height: 420)
                .blur(radius: 70)
                .opacity(0.45)
                .mask(LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .center, endPoint: .bottom))
                .offset(y: -230)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: sideMargin, bottom: 0, trailing: sideMargin))
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
        .animation(.easeInOut(duration: 0.3), value: moduleManager.activeModule?.id)
    }

    @ViewBuilder private var inUseIcon: some View {
        if let module = moduleManager.activeModule {
            CachedAsyncImage(urlString: module.iconUrl ?? "", base64String: module.iconData)
        } else {
            CachedAsyncImage(urlString: chosenProvider.iconURL)
                .background(chosenProvider == .simkl ? Color.white : Color.clear)
        }
    }

    /// The built-in source Home and Search use without a module.
    private var chosenProvider: ProviderType {
        discovery.usesSimkl ? .simkl : providerManager.orderedProviders.first?.providerType ?? .anilist
    }

    private static func blurb(of type: ProviderType) -> String {
        type == .simkl ? String(localized: "modules.built_in_anime_shows_and") : String(localized: "modules.built_in_anime_metadata")
    }

    @ViewBuilder
    private func sectionTitle(_ title: String) -> some View {
        if usesFullScreen {
            Text(title)
                .font(.system(size: 22, weight: .heavy))
                .tracking(-0.4)
                .foregroundStyle(Color.primary)
                .textCase(nil)
                .padding(.leading, sideMargin - 20)
                .padding(.top, 10)
        } else {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
        }
    }

    private struct EditingScript: Identifiable {
        let module: ModuleDefinition
        var id: String { module.id }
    }

    private var brokenTitle: String {
        let count = moduleManager.brokenModules.count
        return count == 1 ? "1 module didn't work" : "\(count) modules didn't work"
    }

    /// The module's last check, under its name.
    @ViewBuilder
    private func checkStatus(_ module: ModuleDefinition) -> some View {
        if moduleManager.checking.contains(module.id) {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("modules.checking")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            switch moduleManager.checkResults[module.id] {
            case .passed:
                Label("modules.works", icon: "checkmark.seal.fill")
                    .labelStyle(CloseLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.green)
            case .failed(let step, let reason):
                Label("modules.failed \(step.label) \(reason)", icon: "exclamationmark.triangle.fill")
                    .labelStyle(CloseLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            case .needsVerification:
                Label("modules.asks_for_a_cloudflare_check", icon: "shield.lefthalf.filled")
                    .labelStyle(CloseLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .skipped, .none:
                EmptyView()
            }
        }
    }

    // MARK: - Promos
    /// A module of the app's own that isn't installed yet.
    private func promoRow(icon: String, title: LocalizedStringKey, blurb: Text, isAdding: Bool,
                          link: String, add: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            IconView(icon)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                blurb
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: add) {
                Group {
                    if isAdding { ProgressView() } else { Text("modules.add").font(.system(size: 15, weight: .bold)) }
                }
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(Color.primary.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isAdding)
        }
        .padding(.horizontal, sideMargin)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button { Clipboard.copy(link) } label: { Label("modules.copy_link", icon: "link") }
        }
    }

    // MARK: - Built-in Provider Row
    private func builtInProviderRow(_ type: ProviderType) -> some View {
        // Simkl is the Home and Search source beside the AniList/MAL chain, not a link in it.
        let isChosen = type == .simkl
            ? discovery.usesSimkl
            : !discovery.usesSimkl && providerManager.orderedProviders.first?.providerType == type
        let isSelected = moduleManager.activeModule == nil
        let isDown = isChosen && type != .simkl && providerManager.fallbackActive

        return Button {
            if moduleManager.activeModule != nil {
                moduleManager.deselectModule()
            }
            if type == .simkl {
                discovery.chooseSimkl()
            } else {
                discovery.chooseProvider(type)
            }
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
        } label: {
            HStack(spacing: 14) {
                AsyncImage(url: URL(string: type.iconURL)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                    case .failure, .empty:
                        IconView("list.bullet")
                            .font(.title2)
                            .foregroundStyle(Color.primary)
                    @unknown default:
                        IconView("list.bullet")
                            .font(.title2)
                            .foregroundStyle(Color.primary)
                    }
                }
                .frame(width: 44, height: 44)
                // Simkl's icon is a dark tile with a see-through "S": on white, as elsewhere.
                .background(type == .simkl ? Color.white : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(type.displayName).font(.headline)
                    HStack(spacing: 6) {
                        Text(Self.blurb(of: type))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if isDown {
                            Text("modules.unavailable")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.red.opacity(0.12), in: Capsule())
                        }
                    }
                }
                Spacer()
                if isSelected && isChosen && !isDown {
                    IconView("checkmark.circle.fill")
                        .foregroundStyle(Color.primary)
                        .font(.title3)
                }
            }
            .padding(.horizontal, sideMargin)
            .padding(.vertical, usesFullScreen ? 9 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                (isSelected && isChosen && !usesFullScreen) ? Color.primary.opacity(0.08) : Color.black.opacity(0.001),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .opacity(isDown ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: isSelected)
        .animation(.easeOut(duration: 0.2), value: providerManager.fallbackActive)
    }

    // MARK: - Module Row
    /// Its version, author and where it came from.
    private func moduleFacts(_ module: ModuleDefinition) -> some View {
        HStack(spacing: 6) {
            Text("v\(module.version)").font(.caption).foregroundStyle(.secondary)
            if let author = module.author, !author.name.isEmpty {
                Text("·").font(.caption).foregroundStyle(.secondary)
                Text(author.name).font(.caption).foregroundStyle(.secondary)
            }
            if module.isFromFile || module.isScriptEdited {
                Text(module.isFromFile ? String(localized: "modules.file") : String(localized: "modules.edited"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
            if let badge = module.seanime != nil ? "Seanime" : module.ext?.kind.badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
        }
    }

    private func moduleRow(_ module: ModuleDefinition) -> some View {
        let isActive = moduleManager.activeModule?.id == module.id
        return Button {
            if !isActive {
                moduleManager.selectModule(module)
                #if os(iOS)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
            }
        } label: {
            HStack(spacing: 14) {
                Group {
                    CachedAsyncImage(urlString: module.iconUrl ?? "", base64String: module.iconData)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(module.sourceName).font(.headline)
                    moduleFacts(module)
                    checkStatus(module)
                }
                Spacer()
                if isActive {
                    IconView("checkmark.circle.fill")
                        .foregroundStyle(Color.primary)
                        .font(.title3)
                }
            }
            .padding(.horizontal, sideMargin)
            .padding(.vertical, usesFullScreen ? 9 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isActive && !usesFullScreen ? Color.primary.opacity(0.08) : Color.black.opacity(0.001), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: isActive)
    }

    // MARK: - Empty State
    private var emptyModulesView: some View {
        VStack(spacing: 12) {
            IconView("puzzlepiece.extension")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("modules.no_modules_installed")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("modules.paste_a_modules_json_link")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Button { showsAddModule = true } label: {
                Text("modules.add_module")
                    .font(.system(size: 15, weight: .bold))
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(Color.primary.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(Color.clear)
    }

    // MARK: - Actions

    /// A Seanime streaming provider that dubs: Sub or Dub for its searches. Reloads it when active.
    @ViewBuilder
    private func seanimeDubAction(_ module: ModuleDefinition) -> some View {
        if let info = module.seanime, info.kind == .anime, info.supportsDub {
            let dub = SeanimeProviderSettings.dub(for: module.id)
            Button {
                SeanimeProviderSettings.setDub(!dub, for: module.id)
                if moduleManager.activeModule?.id == module.id { moduleManager.selectModule(module) }
            } label: {
                if dub { Label("modules.dub", icon: "checkmark") } else { Text("modules.dub") }
            }
        }
    }

    /// Copy / share actions for an installed module, so a source can be passed to someone else
    /// without them hunting down the original link.
    ///
    /// Shares `jsonUrl` — the manifest URL `ModuleManager.addModule(from:)` records at install
    /// time, and the one the recipient can paste straight back into "Add from URL". `scriptUrl`
    /// is the raw JS and is not installable, so it is deliberately not offered.
    @ViewBuilder
    private func shareModuleActions(_ module: ModuleDefinition) -> some View {
        #if os(tvOS)
        EmptyView()
        #else
        if let link = module.jsonUrl, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                Clipboard.copy(link)
                #if os(iOS)
                ToastManager.shared.show(message: String(localized: "modules.module_link_copied"), type: .info)
                #endif
            } label: {
                Label("modules.copy_link", icon: "link")
            }
            if #available(iOS 16.0, macOS 13.0, *), let url = URL(string: link) {
                ShareLink(item: url) {
                    Label("modules.share_module", icon: "square.and.arrow.up")
                }
            }
        }
        #endif
    }

    /// Tests a module just added, and warns when it doesn't get as far as a stream.
    private func checkNewModule() {
        guard let id = moduleManager.lastAddedModuleID,
              let module = moduleManager.modules.first(where: { $0.id == id }) else { return }
        Task {
            if case .failed(let step, let reason) = await moduleManager.check(module),
               moduleManager.modules.contains(where: { $0.id == id }) {
                failedNewModule = (module, step, reason)
            }
        }
    }

    /// Installs one of the app's own modules.
    private func addOwnModule(_ link: String, isAdding: Binding<Bool>) {
        guard let url = URL(string: link) else { return }
        withAnimation {
            addModuleError = nil
            isAdding.wrappedValue = true
        }
        Task {
            await moduleManager.addModule(from: url)
            withAnimation {
                isAdding.wrappedValue = false
                addModuleError = moduleManager.errorMessage
            }
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(addModuleError == nil ? .success : .error)
            #endif
        }
    }

    private func removeModule(_ module: ModuleDefinition) {
        moduleManager.removeModule(module)
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }
}

/// A list row's own label style sets the icon apart, wide enough for the largest icon in a list.
private struct CloseLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

#if os(iOS)
private struct ModuleListStyle: ViewModifier {
    let isPlain: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if !isPlain {
            content.listStyle(.insetGrouped)
        } else if #available(iOS 17, *) {
            content.listStyle(.grouped).listSectionSpacing(0)
        } else {
            content.listStyle(.grouped)
        }
    }
}
#endif

/// The Done button of a sheet, left out rather than left empty elsewhere: from iOS 26 an
/// empty item still draws its glass.
private struct DoneItem: ViewModifier {
    let isShown: Bool
    let done: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.toolbar {
                if isShown {
                    ToolbarItem(placement: .confirmationAction) { Button("common.done", action: done) }
                }
            }
        } else {
            // A bare `if` in a toolbar builder needs iOS 16; before it, the condition lives
            // inside the item.
            content.toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if isShown { Button("common.done", action: done) }
                }
            }
        }
    }
}

#if !os(tvOS)
/// A module's .json and .js, written once per version of it, for Share as Files.
@MainActor
enum ModuleShareFiles {
    private static var made: [String: [URL]] = [:]

    static func urls(for module: ModuleDefinition) -> [URL]? {
        let key = "\(module.id)|\(module.version)|\(module.scriptContent?.hashValue ?? 0)"
        if let urls = made[key], urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { return urls }
        guard module.scriptContent != nil, let urls = try? ModuleFileImport.exportFiles(for: module) else { return nil }
        made[key] = urls
        return urls
    }
}
#endif

/// The search field over the modules. It keeps what is typed to itself until typing pauses: the page
/// draws every module again for a new search, which a slow phone can't do for each letter.
private struct ModuleFindField: View {
    @Binding var query: String
    @State private var text = ""

    var body: some View {
        HStack(spacing: 8) {
            IconView("magnifyingglass").foregroundStyle(.secondary)
            TextField("modules.find_a_module", text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                    query = ""
                } label: {
                    IconView("xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("common.reset")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .onAppear { text = query }
        .task(id: text) {
            guard text != query, (try? await Task.sleep(nanoseconds: 300_000_000)) != nil else { return }
            query = text
        }
    }
}
