import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// STEP files (ISO 10303-21), as this app declares them in its Info.plist.
    static let step = UTType(importedAs: "org.iso.step")
}

@main
struct STEPQuickLookApp: App {
    var body: some Scene {
        Window("STEP Quick Look", id: "welcome") {
            WelcomeView()
        }
        .windowResizability(.contentSize)

        DocumentGroup(viewing: STEPDocument.self) { file in
            if let url = file.fileURL {
                ModelPanel(url: url).frame(minWidth: 480, minHeight: 360)
            }
        }
    }
}

/// The app only carries the Quick Look extensions; this says so, and offers to open a file.
struct WelcomeView: View {
    @Environment(\.openDocument) private var openDocument
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("STEP Quick Look").font(.title.bold())
            Text("Finder now shows STEP files (.step, .stp) as what they are: select one and press Space to turn it around in 3D, and see the models themselves as icons.")
            Text("If Finder still shows plain icons, quit and reopen Finder, or check System Settings › General › Login Items & Extensions › Quick Look.")
                .foregroundStyle(.secondary)
            Text("Made with STEPMesh, a STEP reader in pure Swift: github.com/appfruits/STEPMesh")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Open a STEP File…") { choosing = true }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.step]) { result in
            guard case .success(let url) = result else { return }
            Task { try? await openDocument(at: url) }
        }
    }
}

/// A STEP file, opened for viewing only. The view reads it from its URL.
struct STEPDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.step]

    init(configuration: ReadConfiguration) throws {}

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.featureUnsupported)
    }
}
