import SwiftUI

/// The ways to add a module: a link, or its files. A sheet, so it's as near with a hundred modules
/// installed as with none.
struct AddModuleView: View {
    /// A link opened from a web page: filled in, for the user to add. Any page can open one, so it
    /// isn't installed unasked.
    var openedLink: String?
    /// Something was installed. The sheet closes by itself after it.
    let onAdded: () -> Void

    @EnvironmentObject private var moduleManager: ModuleManager
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var isAdding = false
    @State private var error: String?
    @State private var showsImport = false
    /// The last module installed when the import page opened: another one after it is new.
    @State private var lastAddedBefore: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    IconView("link")
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    TextField("modules.module_json_url", text: $link)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        #endif
                        .disabled(isAdding)
                        .onSubmit(add)
                    if isAdding {
                        ProgressView().controlSize(.small)
                    } else if !link.isEmpty {
                        Button("modules.add", action: add)
                            .font(.body.weight(.semibold))
                            .buttonStyle(.borderless)
                    } else {
                        Button {
                            if let text = Clipboard.string?.trimmingCharacters(in: .whitespacesAndNewlines) { link = text }
                        } label: {
                            IconView("doc.on.clipboard")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("modules.paste_link")
                    }
                }
                #if !os(tvOS)
                Button {
                    lastAddedBefore = moduleManager.lastAddedModuleID
                    showsImport = true
                } label: {
                    Label {
                        Text("modules.import_from_files").foregroundStyle(Color.primary)
                    } icon: {
                        IconView("doc.badge.plus").foregroundStyle(.secondary)
                    }
                }
                #endif
            } footer: {
                Text("modules.paste_a_modules_json_link")
            }
            if let error {
                Section { ModuleErrorBanner(message: error) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        .softScrollEdges()
        .navigationTitle("modules.add_module")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
        }
        .onAppear { if let openedLink, link.isEmpty { link = openedLink } }
        .onChangeOf(link) { _ in error = nil }
        #if !os(tvOS)
        .sheet(isPresented: $showsImport, onDismiss: {
            if moduleManager.lastAddedModuleID != lastAddedBefore { finish() }
        }, content: {
            NavigationStack {
                ModuleImportView()
            }
            .environmentObject(moduleManager)
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 640)
            #endif
        })
        #endif
        .sheet(item: $moduleManager.pendingRepo, onDismiss: { dismiss() }, content: { repo in
            ExtensionRepoSheet(repo: repo)
                .environmentObject(moduleManager)
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 560)
                #endif
        })
    }

    private func finish() {
        onAdded()
        dismiss()
    }

    private func add() {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            fail(String(localized: "modules.invalid_url"))
            return
        }
        error = nil
        isAdding = true
        Task {
            await moduleManager.addModule(from: url)
            isAdding = false
            if let message = moduleManager.errorMessage {
                // Said here, so not again on the page behind.
                moduleManager.errorMessage = nil
                fail(message)
            } else if moduleManager.pendingRepo == nil {
                #if os(iOS)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                #endif
                finish()
            }
        }
    }

    private func fail(_ message: String) {
        withAnimation { error = message }
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}

/// Why a module couldn't be added or updated.
struct ModuleErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            IconView("xmark.circle.fill")
            Text(message)
                .font(.subheadline)
            Spacer()
        }
        .foregroundStyle(Color.red)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        #if os(iOS)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        #elseif os(macOS)
        .background(Color(.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        #endif
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
