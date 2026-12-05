import AppKit
import SceneKit
import SwiftUI

struct NadeauFoldView: View {
    private static let startingZoom = 1.35
    private let project: VectorProject
    private let map: NadeauFoldMap?
    @State private var progress = 1.0
    @State private var zoom = Self.startingZoom
    @State private var reset = UUID()

    init(project: VectorProject) {
        self.project = project
        map = NadeauFoldMap.infer(in: project)
    }

    var body: some View {
        if let map {
            VStack(alignment: .leading, spacing: 10) {
                FoldScene(project: project, map: map, progress: progress, zoom: zoom, reset: reset)
                    .frame(minHeight: 320)
                    .clipShape(.rect(cornerRadius: 8))
                    .accessibilityLabel("Interactive carton. Drag to orbit.")
                HStack {
                    Button {
                        progress = progress > 0.5 ? 0 : 1
                    } label: {
                        Label(progress > 0.5 ? "Unfold box" : "Fold box", systemImage: "cube")
                    }.controlSize(.large)
                    Divider().frame(height: 18)
                    Slider(value: $progress, in: 0...1) { Text("Fold") }
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                    Slider(value: $zoom, in: 0.6...2.5) { Text("Zoom") }
                    Button("Reset View") { reset = UUID(); zoom = Self.startingZoom }
                }
                Text("Drag the box to turn it. Check fit and closure on a physical sample.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ContentUnavailableView("This box can’t be folded on screen", systemImage: "shippingbox",
                                   description: Text("You can still save the flat design. Folding currently supports four-panel straight-tuck boxes with marked cut, fold, and glue lines."))
                .frame(minHeight: 320)
        }
    }
}

private struct FoldScene: NSViewRepresentable {
    let project: VectorProject
    let map: NadeauFoldMap
    let progress: Double
    let zoom: Double
    let reset: UUID

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = NSColor(calibratedWhite: 0.19, alpha: 1)
        view.defaultCameraController.interactionMode = .orbitTurntable
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let renderer = context.coordinator
        if renderer.project != project {
            renderer.install(project, map: map)
        }
        if renderer.reset != reset {
            renderer.reset = reset
            renderer.zoom = nil
            renderer.resetCamera()
            view.defaultCameraController.target = SCNVector3Zero
        }
        renderer.fold(progress, map: map)
        if renderer.zoom != zoom || renderer.magnificationProgress != progress {
            renderer.zoom = zoom
            renderer.magnificationProgress = progress
            renderer.camera.camera?.orthographicScale = renderer.magnification(for: progress, zoom: zoom)
        }
    }

    final class Coordinator {
        private enum HingeAxis { case x, y }
        let scene = SCNScene()
        let camera = SCNNode()
        let carton = SCNNode()
        var project: VectorProject?
        var reset: UUID?
        var zoom: Double?
        var magnificationProgress: Double?
        private var walls: [SCNNode] = []
        private var hinges: [(node: SCNNode, axis: HingeAxis, angle: Double)] = []
        private var scale = 1.0

        init() {
            let optics = SCNCamera()
            optics.usesOrthographicProjection = true
            optics.orthographicScale = 0.55
            optics.zNear = 0.01; optics.zFar = 50
            camera.camera = optics
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(carton)
            resetCamera()
        }

        func resetCamera() {
            camera.position = SCNVector3(1.6, 1.1, 2.6)
            camera.look(at: SCNVector3Zero)
        }

        func magnification(for progress: Double, zoom: Double) -> Double {
            // The projected silhouette gets smaller as the flat strip wraps into a box.
            (0.82 - 0.27 * progress) / zoom
        }

        func install(_ project: VectorProject, map: NadeauFoldMap) {
            self.project = project
            carton.childNodes.forEach { $0.removeFromParentNode() }
            walls = []; hinges = []
            scale = 1 / max(map.outline.width, map.outline.height)
            let outside = SCNMaterial()
            outside.diffuse.contents = atlas(project, rect: map.outline) ?? NSColor.white
            outside.lightingModel = .lambert
            let inside = SCNMaterial()
            inside.diffuse.contents = NSColor(white: 0.85, alpha: 1)
            inside.lightingModel = .lambert

            for i in map.faces.indices {
                let node = SCNNode()
                if i == 0 {
                    carton.addChildNode(node)
                } else {
                    let parent = walls[i - 1]
                    node.position.x = CGFloat(map.faces[i - 1].width * scale)
                    parent.addChildNode(node)
                    hinges.append((node, .y, .pi / 2))
                }
                node.name = "Body panel \(i + 1)"
                walls.append(node)
            }

            var flaps: [Int: SCNNode] = [:]
            for piece in map.pieces {
                let face = map.faces[piece.wall]
                let wall = walls[piece.wall]
                let pivot: SCNNode
                switch piece.kind {
                case .wall:
                    pivot = wall
                case .glue:
                    pivot = SCNNode()
                    pivot.position.x = 0.0005
                    pivot.position.z = -0.0004
                    wall.addChildNode(pivot)
                    hinges.append((pivot, .y, -.pi / 2))
                case .flap(let top):
                    pivot = SCNNode()
                    pivot.position.y = CGFloat((face.minY - piece.hinge.y) * scale)
                    wall.addChildNode(pivot)
                    let down = top ? -1.0 : 1.0
                    // Tuck closures pass over dust flaps with a small visual separation.
                    let target = piece.wall == 2 ? Double.pi / 2 : Double.pi * 0.52
                    hinges.append((pivot, .x, down * target))
                    flaps[piece.wall * 2 + (top ? 0 : 1)] = pivot
                case .lip(let top):
                    guard let flap = flaps[piece.wall * 2 + (top ? 0 : 1)] else { continue }
                    pivot = SCNNode()
                    let y = top ? face.minY : face.maxY
                    // Keep the inside of the closed tuck from sharing the front wall's rendered plane.
                    let clearance = top ? -0.001 : 0.001
                    pivot.position.y = CGFloat((y - piece.hinge.y) * scale + clearance)
                    flap.addChildNode(pivot)
                    hinges.append((pivot, .x, (top ? -1 : 1) * .pi / 2))
                }
                if let mesh = mesh(piece, bounds: map.outline, materials: [outside, inside]) {
                    pivot.addChildNode(SCNNode(geometry: mesh))
                }
            }
        }

        func fold(_ fraction: Double, map: NadeauFoldMap) {
            for hinge in hinges {
                let angle = CGFloat(fraction * hinge.angle)
                switch hinge.axis {
                case .x: hinge.node.eulerAngles.x = angle
                case .y: hinge.node.eulerAngles.y = angle
                }
            }

            var x = 0.0, z = 0.0
            var minX = -map.faces[0].minX + map.outline.minX, maxX = 0.0
            var minZ = 0.0, maxZ = 0.0
            let angle = fraction * .pi / 2
            for (i, face) in map.faces.enumerated() {
                x += face.width * cos(Double(i) * angle)
                z -= face.width * sin(Double(i) * angle)
                minX = min(minX, x); maxX = max(maxX, x)
                minZ = min(minZ, z); maxZ = max(maxZ, z)
            }
            carton.position = SCNVector3(-(minX + maxX) * scale / 2,
                                         map.faces[0].height * scale / 2,
                                         -(minZ + maxZ) * scale / 2)
        }

        private func mesh(_ piece: NadeauFoldMap.Piece, bounds: CGRect, materials: [SCNMaterial]) -> SCNGeometry? {
            let triangles = NadeauFoldMap.triangulate(piece.outline)
            guard !triangles.isEmpty else { return nil }
            let vertices = piece.outline.map { point in
                SCNVector3((point.x - piece.hinge.x) * scale, (piece.hinge.y - point.y) * scale, 0)
            }
            let uv = piece.outline.map { point in
                CGPoint(x: (point.x - bounds.minX) / bounds.width, y: (point.y - bounds.minY) / bounds.height)
            }
            let coordinates = SCNGeometrySource(vertices: vertices + vertices)
            let normals = SCNGeometrySource(normals:
                Array(repeating: SCNVector3(0, 0, 1), count: vertices.count)
                + Array(repeating: SCNVector3(0, 0, -1), count: vertices.count))
            let texcoords = SCNGeometrySource(textureCoordinates: uv + uv)
            let outside = SCNGeometryElement(indices: triangles, primitiveType: .triangles)
            let inside = SCNGeometryElement(indices: triangles.reversed().map { $0 + Int32(vertices.count) },
                                            primitiveType: .triangles)
            let geometry = SCNGeometry(sources: [coordinates, normals, texcoords], elements: [outside, inside])
            geometry.materials = materials
            return geometry
        }

        private func atlas(_ project: VectorProject, rect: CGRect) -> NSImage? {
            let scale = 2048 / max(rect.width, rect.height)
            let width = max(1, Int(ceil(rect.width * scale)))
            let height = max(1, Int(ceil(rect.height * scale)))
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: colorSpace,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            bitmap.setFillColor(NSColor.white.cgColor)
            bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let sx = Double(width) / rect.width, sy = Double(height) / rect.height
            bitmap.translateBy(x: 0, y: CGFloat(height)); bitmap.scaleBy(x: sx, y: -sy)
            bitmap.translateBy(x: -rect.minX, y: -rect.minY)
            let index = project.hierarchyIndex
            for shape in project.shapes where !index.hidden.contains(shape.id) {
                let role = index.productionRoles[shape.id]
                if role == nil || role == .artwork || role == .barcode {
                    VectorRenderer.draw(shape, in: bitmap)
                }
            }
            return bitmap.makeImage().map { NSImage(cgImage: $0, size: rect.size) }
        }
    }
}
