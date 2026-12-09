import RealityKit
import SwiftUI

/// Shows a model in 3D. Drag to turn it, pinch or scroll to come closer, double-click to start over.
struct ModelView: View {
    let scene: ModelScene

    @State private var yaw = Look.startYaw
    @State private var pitch = Look.startPitch
    @State private var zoom: Float = 1
    @State private var dragStart: SIMD2<Float>?
    @State private var zoomStart: Float?
    @State private var camera = PerspectiveCamera()

    var body: some View {
        RealityView { content in
            content.camera = .virtual
            content.add(makeStage())
            camera.camera.fieldOfViewInDegrees = Look.fieldOfView
            camera.camera.near = 0.01
            camera.camera.far = 100
            camera.transform = Look.cameraTransform(yaw: yaw, pitch: pitch, distance: scene.startDistance / zoom)
            content.add(camera)
        } update: { _ in
            camera.transform = Look.cameraTransform(yaw: yaw, pitch: pitch, distance: scene.startDistance / zoom)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .gesture(turn)
        .simultaneousGesture(magnify)
        .onScrollWheel { delta in
            zoom = clampZoom(zoom * exp(Float(delta) * 0.01))
        }
        .onTapGesture(count: 2) {
            yaw = Look.startYaw
            pitch = Look.startPitch
            zoom = 1
        }
    }

    /// The model with its light.
    private func makeStage() -> Entity {
        let stage = Entity()
        guard let model = try? scene.makeEntity() else { return stage }
        if let environment = try? Look.environment() {
            let light = Entity()
            light.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: 0.4))
            stage.addChild(light)
            for child in model.children {
                child.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light))
            }
        }
        stage.addChild(model)
        stage.addChild(Look.keyLight())
        return stage
    }

    private var turn: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = dragStart ?? SIMD2(yaw, pitch)
                dragStart = start
                yaw = start.x - Float(value.translation.width) * 0.01
                pitch = min(1.45, max(-1.45, start.y + Float(value.translation.height) * 0.01))
            }
            .onEnded { _ in dragStart = nil }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomStart ?? zoom
                zoomStart = start
                zoom = clampZoom(start * Float(value.magnification))
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func clampZoom(_ value: Float) -> Float { min(12, max(0.4, value)) }
}

// MARK: - Scroll wheel

private extension View {
    /// Calls the action with the vertical scroll distance while the pointer is over the view.
    func onScrollWheel(_ action: @escaping (CGFloat) -> Void) -> some View {
        overlay(ScrollWheelCatcher(action: action))
    }
}

/// A transparent view that takes scroll wheel events and lets everything else through.
private struct ScrollWheelCatcher: NSViewRepresentable {
    let action: (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: ((CGFloat) -> Void)?

        override func scrollWheel(with event: NSEvent) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            action?(delta)
        }

        // Clicks and drags go to the views below.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApplication.shared.currentEvent, event.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }
    }
}
