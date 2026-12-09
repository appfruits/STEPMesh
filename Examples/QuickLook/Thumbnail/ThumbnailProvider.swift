import AppKit
import QuickLookThumbnailing

/// Finder's icons for STEP files: the model itself, seen from the front, a little from the right
/// and above.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        let url = request.fileURL
        let side = min(request.maximumSize.width, request.maximumSize.height)
        let pixels = Int((side * request.scale).rounded(.up))
        let reply = ReplyOnce(handler)

        Task.detached(priority: .userInitiated) {
            do {
                let scene = try ModelScene(contentsOf: url, options: ModelScene.thumbnailOptions)
                let image = try await Snapshot.picture(of: scene, size: pixels)
                let thumbnail = QLThumbnailReply(contextSize: CGSize(width: side, height: side)) { () -> Bool in
                    guard let context = NSGraphicsContext.current?.cgContext else { return false }
                    context.interpolationQuality = .high
                    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
                    return true
                }
                thumbnail.extensionBadge = "STEP"
                reply.send(thumbnail, nil)
            } catch {
                reply.send(nil, error)
            }
        }
    }
}

/// Hands Quick Look's callback across to the task that renders.
private final class ReplyOnce: @unchecked Sendable {
    private let handler: (QLThumbnailReply?, (any Error)?) -> Void

    init(_ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void) {
        self.handler = handler
    }

    func send(_ reply: QLThumbnailReply?, _ error: (any Error)?) {
        handler(reply, error)
    }
}
