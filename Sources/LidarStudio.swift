import SwiftUI
import ARKit
import SceneKit
import UIKit
import AVFoundation
import simd

@main struct LidarStudioApp: App {
    var body: some Scene { WindowGroup { RootView().preferredColorScheme(.dark) } }
}

enum ScanMode: String, CaseIterable, Identifiable {
    case room = "空间扫描", object = "物体扫描"
    var id: String { rawValue }
    var icon: String { self == .room ? "cube.transparent" : "shippingbox" }
}
struct MeshData: Codable {
    var points: [Float] = []
    var faces: [UInt32] = []
    var count: Int { points.count / 3 }
    var triangles: Int { faces.count / 3 }
    func point(_ i: Int) -> SIMD3<Float> {
        SIMD3(points[3*i], points[3*i+1], points[3*i+2])
    }
    func geometry(wire: Bool = false) -> SCNGeometry {
        let v = (0..<count).map { i in SCNVector3(points[3*i], points[3*i+1], points[3*i+2]) }
        let data = faces.withUnsafeBufferPointer { Data(buffer: $0) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)],
            elements: [SCNGeometryElement(data: data, primitiveType: .triangles,
            primitiveCount: triangles, bytesPerIndex: 4)])
        let material = SCNMaterial()
        material.diffuse.contents = wire ? UIColor.systemTeal : UIColor(red: 0.42, green: 0.76, blue: 0.79, alpha: 1)
        material.isDoubleSided = true
        material.lightingModel = wire ? .constant : .lambert
        material.fillMode = wire ? .lines : .fill
        material.transparency = wire ? 0.72 : 1
        g.materials = [material]
        return g
    }
    var dimensions: SIMD3<Float> {
        guard count > 0 else { return .zero }
        var lo = point(0), hi = lo
        for i in 1..<count { lo = simd_min(lo, point(i)); hi = simd_max(hi, point(i)) }
        return hi - lo
    }
    static func read(_ anchor: ARMeshAnchor) -> MeshData {
        let geom = anchor.geometry
        let v = geom.vertices
        let f = geom.faces
        var result = MeshData()
        result.points.reserveCapacity(v.count * 3)
        result.faces.reserveCapacity(f.count * 3)
        for i in 0..<v.count {
            let p = v.buffer.contents().advanced(by: v.offset + i * v.stride)
            let x = p.loadUnaligned(as: Float.self)
            let y = p.advanced(by: 4).loadUnaligned(as: Float.self)
            let z = p.advanced(by: 8).loadUnaligned(as: Float.self)
            let q = anchor.transform * SIMD4<Float>(x, y, z, 1)
            result.points.append(contentsOf: [q.x, q.y, q.z])
        }
        guard f.indexCountPerPrimitive == 3 else { return result }
        for i in 0..<(f.count * 3) {
            let p = f.buffer.contents().advanced(by: i * f.bytesPerIndex)
            let idx = f.bytesPerIndex == 2 ? UInt32(p.loadUnaligned(as: UInt16.self)) : p.loadUnaligned(as: UInt32.self)
            result.faces.append(idx)
        }
        return result
    }
    mutating func append(_ other: MeshData, center: SIMD3<Float>?, radius: Float) {
        guard let center else {
            let base = UInt32(count)
            points += other.points
            faces += other.faces.map { $0 + base }
            return
        }
        var remap: [UInt32: UInt32] = [:]
        for i in stride(from: 0, to: other.faces.count, by: 3) {
            let ids = [other.faces[i], other.faces[i+1], other.faces[i+2]]
            guard ids.allSatisfy({ Int($0) < other.count && simd_distance(other.point(Int($0)), center) <= radius }) else { continue }
            for old in ids {
                if let n = remap[old] { faces.append(n) }
                else {
                    let n = UInt32(count), p = other.point(Int(old))
                    remap[old] = n
                    points += [p.x, p.y, p.z]
                    faces.append(n)
                }
            }
        }
    }
}
struct ScanRecord: Codable, Identifiable {
    let id: UUID
    var name: String
    let date: Date
    let mode: ScanModeRaw
    let vertices: Int
    let triangles: Int
    var folder: URL { ScanStore.base.appendingPathComponent(id.uuidString, isDirectory: true) }
}
enum ScanModeRaw: String, Codable { case room, object }
enum ScanStore {
    static var base: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Scans", isDirectory: true)
    }
    static func records() -> [ScanRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("record.json")) else { return nil }
            return try? JSONDecoder().decode(ScanRecord.self, from: data)
        }.sorted { $0.date > $1.date }
    }
    static func save(_ mesh: MeshData, mode: ScanMode) throws -> ScanRecord {
        let record = ScanRecord(id: UUID(), name: (mode == .room ? "空间" : "物体") + " · " + Date().formatted(date: .abbreviated, time: .shortened), date: Date(), mode: mode == .room ? .room : .object, vertices: mesh.count, triangles: mesh.triangles)
        let fm = FileManager.default
        try fm.createDirectory(at: record.folder, withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(mesh).write(to: record.folder.appendingPathComponent("mesh.json"), options: .atomic)
            var obj = "# LidarStudio / meters\n"
            var ply = "ply\nformat ascii 1.0\ncomment units meters\nelement vertex \(mesh.count)\nproperty float x\nproperty float y\nproperty float z\nelement face \(mesh.triangles)\nproperty list uchar int vertex_indices\nend_header\n"
            for i in 0..<mesh.count {
                let p = mesh.point(i)
                let line = "\(p.x) \(p.y) \(p.z)\n"
                obj += "v " + line; ply += line
            }
            for i in stride(from: 0, to: mesh.faces.count, by: 3) {
                let a = mesh.faces[i], b = mesh.faces[i+1], c = mesh.faces[i+2]
                obj += "f \(a+1) \(b+1) \(c+1)\n"
                ply += "3 \(a) \(b) \(c)\n"
            }
            try obj.write(to: record.folder.appendingPathComponent("model.obj"), atomically: true, encoding: .utf8)
            try ply.write(to: record.folder.appendingPathComponent("model.ply"), atomically: true, encoding: .utf8)
            try JSONEncoder().encode(record).write(to: record.folder.appendingPathComponent("record.json"), options: .atomic)
            return record
        } catch { try? fm.removeItem(at: record.folder); throw error }
    }
}

final class Scanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published var running = false
    @Published var saving = false
    @Published var mode: ScanMode = .room
    @Published var radius: Float = 0.75
    @Published var hasTarget = false
    @Published var measuring = false
    @Published var measurement = ""
    @Published var vertices = 0
    @Published var triangles = 0
    @Published var status = "准备扫描"
    @Published var error: String?
    @Published var records = ScanStore.records()
    let view = ARSCNView(frame: .zero)
    private var meshes: [UUID: MeshData] = [:]
    private var nodes: [UUID: SCNNode] = [:]
    private var target: SIMD3<Float>?
    private var markers: [SCNNode] = []
    private var measureStart: SIMD3<Float>?
    private var lastStats = Date.distantPast
    override init() {
        super.init()
        view.scene = SCNScene()
        view.session.delegate = self
        view.session.delegateQueue = .main
        view.automaticallyUpdatesLighting = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }
    func start() {
        guard !running, !saving else { return }
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { error = "当前设备不支持 LiDAR 三维重建。"; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
            error = "请在设置中允许摄像头权限。"; return
        }
        nodes.values.forEach { $0.removeFromParentNode() }
        markers.forEach { $0.removeFromParentNode() }
        nodes.removeAll(); meshes.removeAll(); markers.removeAll()
        target = nil; hasTarget = false; measuring = false; measureStart = nil; measurement = ""
        vertices = 0; triangles = 0
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        config.planeDetection = [.horizontal, .vertical]
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        running = true
        status = mode == .room ? "缓慢移动手机，覆盖墙面与地面" : "点击待扫描物体，设定裁剪中心"
    }
    func stop() {
        view.session.pause()
        running = false
    }
    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { ingest(anchors) }
    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { ingest(anchors) }
    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        guard running else { return }
        for a in anchors { meshes.removeValue(forKey: a.identifier); nodes.removeValue(forKey: a.identifier)?.removeFromParentNode() }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        stop(); self.error = error.localizedDescription
    }
    func sessionWasInterrupted(_ session: ARSession) { stop(); status = "扫描中断，请重新开始" }
    private func ingest(_ anchors: [ARAnchor]) {
        guard running else { return }
        for a in anchors {
            guard let mesh = a as? ARMeshAnchor else { continue }
            let data = MeshData.read(mesh)
            guard data.triangles > 0 else { continue }
            meshes[a.identifier] = data
            let node = nodes[a.identifier] ?? SCNNode()
            node.geometry = data.geometry(wire: true)
            if nodes[a.identifier] == nil {
                view.scene.rootNode.addChildNode(node); nodes[a.identifier] = node
            }
        }
        if Date().timeIntervalSince(lastStats) > 0.35 {
            lastStats = Date()
            vertices = meshes.values.reduce(0) { $0 + $1.count }
            triangles = meshes.values.reduce(0) { $0 + $1.triangles }
        }
    }
    private func worldPoint(_ p: CGPoint) -> SIMD3<Float>? {
        if let hit = view.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).first {
            return SIMD3(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z)
        }
        guard let query = view.raycastQuery(from: p, allowing: .estimatedPlane, alignment: .any),
              let hit = view.session.raycast(query).first else { return nil }
        let t = hit.worldTransform.columns.3
        return SIMD3(t.x, t.y, t.z)
    }
    private func marker(_ p: SIMD3<Float>, color: UIColor) {
        let g = SCNSphere(radius: 0.015); g.firstMaterial?.diffuse.contents = color
        let n = SCNNode(geometry: g); n.simdPosition = p
        view.scene.rootNode.addChildNode(n); markers.append(n)
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard running, let p = worldPoint(gesture.location(in: view)) else { return }
        if measuring {
            if let a = measureStart {
                marker(p, color: .systemYellow)
                measurement = String(format: "%.2f m", simd_distance(a, p)); measureStart = nil
                status = "测量完成；点击可重新测量"
            } else {
                markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
                measureStart = p; marker(p, color: .systemYellow)
                measurement = ""; status = "点击第二个测量点"
            }
        } else if mode == .object {
            target = p; hasTarget = true
            markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
            marker(p, color: .systemTeal)
            status = "围绕物体缓慢移动，保存时按半径裁剪"
        }
    }
    func save() {
        guard running, !saving else { return }
        if mode == .object && target == nil { error = "先点击物体表面确定裁剪中心。"; return }
        guard !meshes.isEmpty else { error = "尚未采集到网格，请继续移动手机。"; return }
        let chunks = Array(meshes.values), center = mode == .object ? target : nil, r = radius, m = mode
        stop(); saving = true; status = "正在保存模型…"
        DispatchQueue.global(qos: .userInitiated).async {
            var all = MeshData()
            for chunk in chunks { all.append(chunk, center: center, radius: r) }
            do {
                guard all.triangles > 0 else { throw NSError(domain: "LidarStudio", code: 1, userInfo: [NSLocalizedDescriptionKey:"裁剪范围内没有网格，请扩大半径后重新扫描。"]) }
                _ = try ScanStore.save(all, mode: m)
                DispatchQueue.main.async {
                    self.records = ScanStore.records(); self.saving = false; self.status = "保存成功，可在模型库查看"
                }
            } catch {
                DispatchQueue.main.async { self.saving = false; self.error = error.localizedDescription; self.status = "保存失败" }
            }
        }
    }
}

struct CameraView: UIViewRepresentable {
    let scanner: Scanner
    func makeUIView(context: Context) -> ARSCNView { scanner.view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
struct Preview3D: UIViewRepresentable {
    let mesh: MeshData
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero)
        let s = SCNScene(), node = SCNNode(geometry: mesh.geometry())
        s.rootNode.addChildNode(node)
        let (lo, hi) = node.boundingBox
        let center = SIMD3<Float>((lo.x+hi.x)/2, (lo.y+hi.y)/2, (lo.z+hi.z)/2)
        let d = max(0.2, max(hi.x-lo.x, max(hi.y-lo.y, hi.z-lo.z)))
        let camera = SCNNode(); camera.camera = SCNCamera(); camera.camera?.zFar = Double(max(100, d*10))
        camera.simdPosition = center + SIMD3<Float>(d*0.9, d*0.65, d*1.5)
        camera.look(at: SCNVector3(center.x, center.y, center.z))
        s.rootNode.addChildNode(camera)
        v.scene = s; v.pointOfView = camera; v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true; v.backgroundColor = UIColor(red: 0.05, green: 0.08, blue: 0.11, alpha: 1)
        v.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}
struct RootView: View {
    @StateObject private var scanner = Scanner()
    var body: some View {
        TabView {
            ScanPage(scanner: scanner).tabItem { Label("扫描", systemImage: "viewfinder") }
            LibraryPage(scanner: scanner).tabItem { Label("模型库", systemImage: "square.stack.3d.up") }
        }.tint(.mint)
        .alert("空间扫描", isPresented: Binding(get: { scanner.error != nil }, set: { if !$0 { scanner.error = nil } })) {
            Button("知道了", role: .cancel) { scanner.error = nil }
        } message: { Text(scanner.error ?? "") }
    }
}
struct ScanPage: View {
    @ObservedObject var scanner: Scanner
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("空间扫描").font(.system(size: 30, weight: .bold))
                    Text("LIDAR STUDIO  /  3D CAPTURE").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.mint)
                }
                Spacer()
                Image(systemName: "sensor").font(.title).foregroundStyle(.mint)
            }.padding(.horizontal, 18)
            Picker("扫描模式", selection: $scanner.mode) {
                ForEach(ScanMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.pickerStyle(.segmented).disabled(scanner.running || scanner.saving).padding(.horizontal, 18)
            ZStack {
                CameraView(scanner: scanner)
                if !scanner.running {
                    Rectangle().fill(.black.opacity(0.68))
                    VStack(spacing: 12) {
                        Image(systemName: scanner.mode.icon).font(.system(size: 64, weight: .ultraLight)).foregroundStyle(.mint)
                        Text(scanner.mode.rawValue).font(.title2.bold())
                        Text(scanner.mode == .room ? "采集房间及建筑的三维网格" : "点击物体后围绕目标扫描").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                VStack {
                    HStack {
                        Label(scanner.running ? "采集中" : "待机", systemImage: "circle.fill").foregroundStyle(scanner.running ? .mint : .secondary)
                        Spacer(); Text("LiDAR").foregroundStyle(.mint)
                    }.font(.caption.monospaced()).padding(12)
                    Spacer()
                    if !scanner.measurement.isEmpty { Text(scanner.measurement).font(.title.bold()).padding(12).background(.ultraThinMaterial, in: Capsule()) }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12))).padding(.horizontal, 14)
            if scanner.mode == .object {
                HStack { Text("裁剪半径").font(.caption); Slider(value: $scanner.radius, in: 0.15...2.0); Text(String(format: "%.2f m", scanner.radius)).font(.caption.monospaced()) }.padding(.horizontal, 18)
            }
            HStack {
                VStack(alignment: .leading) { Text("顶点").font(.caption).foregroundStyle(.secondary); Text(scanner.vertices.formatted()).font(.headline.monospacedDigit()) }
                Spacer()
                VStack(alignment: .leading) { Text("三角面").font(.caption).foregroundStyle(.secondary); Text(scanner.triangles.formatted()).font(.headline.monospacedDigit()) }
                Spacer()
                if scanner.running {
                    Button { scanner.measuring.toggle() } label: { Label(scanner.measuring ? "测量中" : "测距", systemImage: "ruler") }.buttonStyle(.bordered).tint(scanner.measuring ? .yellow : .mint)
                }
            }.padding(.horizontal, 22)
            Text(scanner.status).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).lineLimit(2).padding(.horizontal)
            HStack(spacing: 12) {
                if scanner.running {
                    Button("取消") { scanner.stop(); scanner.status = "已停止扫描" }.buttonStyle(.bordered).tint(.secondary)
                    Button { scanner.save() } label: { Label("完成并保存", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.mint)
                } else {
                    Button { scanner.start() } label: {
                        HStack { if scanner.saving { ProgressView() }; Label(scanner.saving ? "保存中" : "开始扫描", systemImage: "viewfinder") }.frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(.mint).disabled(scanner.saving)
                }
            }.controlSize(.large).padding(.horizontal, 18).padding(.bottom, 8)
        }.padding(.top, 10).background(Color(red: 0.045, green: 0.065, blue: 0.09))
        .onDisappear { if scanner.running { scanner.stop(); scanner.status = "切换页面，扫描已停止" } }
    }
}
struct LibraryPage: View {
    @ObservedObject var scanner: Scanner
    var body: some View {
        NavigationStack {
            List {
                if scanner.records.isEmpty {
                    ContentUnavailableView("暂无模型", systemImage: "cube.transparent", description: Text("完成一次扫描后，模型将保存在本机。"))
                }
                ForEach(scanner.records) { r in
                    NavigationLink { ModelPage(record: r) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: r.mode == .room ? "cube.transparent" : "shippingbox").font(.title2).foregroundStyle(.mint).frame(width: 44)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(r.name).font(.headline)
                                Text("\(r.vertices.formatted()) 顶点 · \(r.triangles.formatted()) 面").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 8)
                    }
                }.onDelete { indices in
                    for i in indices { try? FileManager.default.removeItem(at: scanner.records[i].folder) }
                    scanner.records = ScanStore.records()
                }
            }.navigationTitle("模型库").onAppear { scanner.records = ScanStore.records() }
        }
    }
}
struct ModelPage: View {
    let record: ScanRecord
    @State private var mesh: MeshData?
    @State private var failed = false
    var body: some View {
        VStack(spacing: 16) {
            if let mesh {
                Preview3D(mesh: mesh).clipShape(RoundedRectangle(cornerRadius: 16))
                Text("拖动旋转 · 双指缩放和平移").font(.caption).foregroundStyle(.secondary)
                let d = mesh.dimensions
                Text(String(format: "包围盒  %.2f × %.2f × %.2f m", d.x, d.y, d.z)).font(.subheadline.monospacedDigit())
                HStack {
                    ShareLink(item: record.folder.appendingPathComponent("model.obj")) { Label("OBJ 导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    ShareLink(item: record.folder.appendingPathComponent("model.ply")) { Label("PLY 导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                }.buttonStyle(.borderedProminent).tint(.mint)
            } else if failed { ContentUnavailableView("模型读取失败", systemImage: "exclamationmark.triangle") }
            else { ProgressView("加载模型…").frame(maxHeight: .infinity) }
        }.padding(16).navigationTitle(record.name).navigationBarTitleDisplayMode(.inline)
        .task {
            let url = record.folder.appendingPathComponent("mesh.json")
            let data = await Task.detached(priority: .userInitiated) { () -> MeshData? in
                guard let bytes = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(MeshData.self, from: bytes)
            }.value
            mesh = data; failed = data == nil
        }
    }
}
