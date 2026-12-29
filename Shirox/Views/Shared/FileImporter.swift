import SwiftUI
import UniformTypeIdentifiers

#if !os(tvOS)
extension View {
    /// Asks for one file. On iPhone and iPad the system hands over a copy of it: a sideloaded
    /// Shirox isn't let at the file itself, so with `fileImporter` picking one did nothing, or the
    /// picker wouldn't even let it be picked (reported). Not called when it's cancelled.
    func importsFile(isPresented: Binding<Bool>, types: [UTType],
                     onPick: @escaping (Result<URL, Error>) -> Void) -> some View {
        modifier(FileImporter(isPresented: isPresented, types: types, onPick: onPick))
    }
}

private struct FileImporter: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let onPick: (Result<URL, Error>) -> Void
    #if os(iOS)
    @State private var picked: URL?
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if ProcessInfo.processInfo.isMacCatalystApp {
            content.fileImporter(isPresented: $isPresented, allowedContentTypes: types, onCompletion: onPick)
        } else {
            // Handed on once the picker is away: what comes next may want to show something too.
            content.sheet(isPresented: $isPresented, onDismiss: deliver) {
                DocumentPicker(types: types) { url in
                    picked = url
                    isPresented = false
                }
                .ignoresSafeArea()
            }
        }
        #else
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: types, onCompletion: onPick)
        #endif
    }

    #if os(iOS)
    private func deliver() {
        guard let url = picked else { return }
        picked = nil
        onPick(.success(url))
    }
    #endif
}

#if os(iOS)
private struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    /// nil when it was cancelled.
    let onEnd: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEnd: onEnd) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onEnd: (URL?) -> Void

        init(onEnd: @escaping (URL?) -> Void) { self.onEnd = onEnd }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onEnd(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onEnd(nil) }
    }
}
#endif
#endif
