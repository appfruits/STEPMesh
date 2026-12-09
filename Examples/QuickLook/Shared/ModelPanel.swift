import STEPMesh
import SwiftUI

/// Reads a STEP file and shows it in 3D, with its size underneath.
struct ModelPanel: View {
    let url: URL

    @State private var state: LoadState

    /// - Parameter loaded: The file, already read; if nil, the panel reads it.
    init(url: URL, loaded: LoadState? = nil) {
        self.url = url
        _state = State(initialValue: loaded ?? .reading)
    }

    enum LoadState: Sendable {
        case reading
        case ready(ModelScene)
        case failed(String)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            switch state {
            case .reading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let scene):
                ModelView(scene: scene)
                Caption(scene: scene)
            case .failed(let message):
                Text(message).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            if case .reading = state { state = await Self.load(url) }
        }
    }

    /// Reads the file away from the main thread.
    static func load(_ url: URL) async -> LoadState {
        await Task.detached(priority: .userInitiated) {
            do {
                return .ready(try ModelScene(contentsOf: url, options: ModelScene.previewOptions))
            } catch STEPMeshError.notAStepFile {
                return .failed("This is not a STEP file.")
            } catch STEPMeshError.noShapes {
                return .failed("This STEP file holds no solids.")
            } catch {
                return .failed("This STEP file could not be read.")
            }
        }.value
    }
}

/// The model's size, and a note when parts of it could not be read.
private struct Caption: View {
    let scene: ModelScene

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(scene.sizeDescription)
            if !scene.report.isComplete {
                Text("\(scene.report.faces - scene.report.meshedFaces) of \(scene.report.faces) faces could not be read")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(12)
        .allowsHitTesting(false)
    }
}
