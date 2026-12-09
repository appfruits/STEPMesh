import AppKit
import QuickLookUI
import SwiftUI

/// Quick Look's preview of a STEP file: press space on one in Finder.
final class PreviewViewController: NSViewController, @preconcurrency QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        // Read before showing anything, so that Quick Look shows its own message for files
        // that cannot be read.
        let state = await ModelPanel.load(url)
        if case .failed = state { throw CocoaError(.fileReadCorruptFile) }

        let host = NSHostingView(rootView: ModelPanel(url: url, loaded: state))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        preferredContentSize = NSSize(width: 800, height: 600)
    }
}
