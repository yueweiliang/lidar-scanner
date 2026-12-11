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
    var colors: [UInt8]? = nil
    func color(at i: Int) -> [UInt8] {
        guard let colors, i >= 0, i < count, colors.count == count*4 else { return MeshColor.missing }
        return Array(colors[(i*4)..<(i*4+4)])
    }
    var colorCoverage: Double {
        guard let colors, count > 0, colors.count == count*4 else { return 0 }
        return Double(stride(from: 3, to: colors.count, by: 4).reduce(0) { $0 + (colors[$1] > 0 ? 1 : 0) }) / Double(count)
    }
    mutating func appendColor(_ color: [UInt8], previousCount: Int) {
        if colors == nil { colors = Array(repeating: MeshColor.missing, count: previousCount).flatMap { $0 } }
        colors?.append(contentsOf: color)
    }
    var count: Int { points.count / 3 }
    var triangles: Int { faces.count / 3 }
    var isValid: Bool {
        count > 0 && points.count % 3 == 0 && faces.count % 3 == 0 &&
        triangles > 0 && points.allSatisfy { $0.isFinite } &&
        faces.allSatisfy { Int($0) < count } && (colors == nil || colors?.count == count*4)
    }
    var surfaceArea: Double {
        var sum = 0.0
        for i in stride(from: 0, to: faces.count - faces.count % 3, by: 3) {
            let a = Int(faces[i]), b = Int(faces[i+1]), c = Int(faces[i+2])
            guard a < count, b < count, c < count else { continue }
            sum += Double(simd_length(simd_cross(point(b)-point(a), point(c)-point(a)))) * 0.5
        }
        return sum
    }
    static func polygonArea(_ vertices: [SIMD3<Float>]) -> Float {
        guard vertices.count >= 3 else { return 0 }
        let origin = vertices[0]
        var normal = SIMD3<Float>.zero
        for i in 1..<(vertices.count-1) {
            normal += simd_cross(vertices[i]-origin, vertices[i+1]-origin)
        }
        return simd_length(normal) * 0.5
    }
    func point(_ i: Int) -> SIMD3<Float> {
        SIMD3(points[3*i], points[3*i+1], points[3*i+2])
    }
    func geometry(wire: Bool = false) -> SCNGeometry {
        let v = (0..<count).map { i in SCNVector3(points[3*i], points[3*i+1], points[3*i+2]) }
        let data = faces.withUnsafeBufferPointer { Data(buffer: $0) }
        var sources = [SCNGeometrySource(vertices: v)]
        if !wire {
            var normals = Array(repeating: SIMD3<Float>.zero, count: count)
            for i in stride(from: 0, to: triangles*3, by: 3) {
                let a = Int(faces[i]), b = Int(faces[i+1]), c = Int(faces[i+2])
                guard a < count, b < count, c < count else { continue }
                let n = simd_cross(point(b)-point(a), point(c)-point(a))
                normals[a] += n; normals[b] += n; normals[c] += n
            }
            let vectors = normals.map { n -> SCNVector3 in
                let u = simd_length(n) > 0.000001 ? simd_normalize(n) : SIMD3<Float>(0,1,0)
                return SCNVector3(u.x,u.y,u.z)
            }
            sources.append(SCNGeometrySource(normals: vectors))
        }
        if !wire, let colors, colors.count == count*4 {
            var rgba = colors
            for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 255 }
            var floats = rgba.map { Float($0)/255 }
            let bytes = floats.withUnsafeBytes { Data($0) }
            sources.append(SCNGeometrySource(data: bytes, semantic: .color, vectorCount: count,
                                             usesFloatComponents: true, componentsPerVector: 4,
                                             bytesPerComponent: 4, dataOffset: 0, dataStride: 16))
        }
        let g = SCNGeometry(sources: sources,
            elements: [SCNGeometryElement(data: data, primitiveType: .triangles,
            primitiveCount: triangles, bytesPerIndex: 4)])
        let material = SCNMaterial()
        material.diffuse.contents = wire ? UIColor.systemTeal : (colors != nil ? UIColor.white : UIColor(red: 0.42, green: 0.76, blue: 0.79, alpha: 1))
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
        guard f.indexCountPerPrimitive == 3, f.bytesPerIndex == 2 || f.bytesPerIndex == 4 else { return result }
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
            if colors != nil || other.colors != nil {
                for i in 0..<other.count { appendColor(other.color(at:i), previousCount:Int(base)) }
            }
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
                    if colors != nil || other.colors != nil { appendColor(other.color(at:Int(old)), previousCount:count) }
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
        let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("record.json")) else { return nil }
            return try? JSONDecoder().decode(ScanRecord.self, from: data)
        }.sorted { $0.date > $1.date }
    }
    static func rename(_ record: ScanRecord, to name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw NSError(domain: "LidarStudio", code: 3, userInfo: [NSLocalizedDescriptionKey:"名称不能为空。"]) }
        var changed = record
        changed.name = String(title.prefix(80))
        try JSONEncoder().encode(changed).write(to: changed.folder.appendingPathComponent("record.json"), options: .atomic)
    }
    static func save(_ mesh: MeshData, mode: ScanMode, name: String? = nil) throws -> ScanRecord {
        guard mesh.isValid else { throw NSError(domain: "LidarStudio", code: 2, userInfo: [NSLocalizedDescriptionKey:"模型数据无效，无法保存。"]) }
        let record = ScanRecord(id: UUID(), name: name ?? ((mode == .room ? "空间" : "物体") + " · " + Date().formatted(date: .abbreviated, time: .shortened)), date: Date(), mode: mode == .room ? .room : .object, vertices: mesh.count, triangles: mesh.triangles)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let staging = base.appendingPathComponent(".staging-" + record.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try MeshArchive.encode(mesh).write(to: staging.appendingPathComponent("mesh.ldm"), options: .atomic)
            try MeshExporter.write(mesh, to: staging)
            try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("record.json"), options: .atomic)
            try fm.moveItem(at: staging, to: record.folder)
            return record
        } catch { try? fm.removeItem(at: staging); throw error }
    }
}

final class Scanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published var running = false
    @Published private(set) var canResume = false
    @Published var saving = false
    @Published var mode: ScanMode = .room
    @Published var radius: Float = 0.75
    @Published var hasTarget = false
    @Published var measuring = false
    @Published var areaMeasuring = false
    @Published var areaPointCount = 0
    @Published var tracking = "准备就绪"
    @Published var showMesh = true
    @Published var hasDraft = false
    private var areaPoints: [SIMD3<Float>] = []
    private var lastMeshUpdate: [UUID: Date] = [:]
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
    private let meshQueue = DispatchQueue(label: "studio.mesh.processing", qos: .userInitiated)
    private var processing = false
    private var captureGeneration = UUID()
    private var removedDuringProcessing = Set<UUID>()
    override init() {
        super.init()
        view.scene = SCNScene()
        view.session.delegate = self
        view.session.delegateQueue = .main
        view.automaticallyUpdatesLighting = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }
    func start() {
        guard !running, !saving, !hasDraft else { return }
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { error = "当前设备不支持 LiDAR 三维重建。"; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
            error = "请在设置中允许摄像头权限。"; return
        }
        nodes.values.forEach { $0.removeFromParentNode() }
        markers.forEach { $0.removeFromParentNode() }
        nodes.removeAll(); meshes.removeAll(); markers.removeAll()
        target = nil; hasTarget = false; measuring = false; measureStart = nil; measurement = ""
        vertices = 0; triangles = 0
        areaPoints.removeAll(); areaPointCount = 0; areaMeasuring = false
        lastMeshUpdate.removeAll(); hasDraft = false; canResume = false; tracking = "初始化追踪"
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
        config.planeDetection = [.horizontal, .vertical]
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        running = true
        hasDraft = true
        status = mode == .room ? "缓慢移动手机，覆盖墙面与地面" : "点击待扫描物体，设定裁剪中心"
    }
    func stop() {
        captureGeneration = UUID()
        view.session.pause()
        running = false
        canResume = false
    }
    func pause() {
        guard running, hasDraft, !saving else { return }
        stop()
        canResume = true
        status = "已手动暂停；可继续扫描或保存"
    }
    func resume() {
        guard canResume, hasDraft, !running, !saving else { return }
        guard let config = view.session.configuration else {
            canResume = false; status = "无法恢复定位；请保存已有网格"; return
        }
        canResume = false
        tracking = "正在恢复追踪"
        running = true
        view.session.run(config, options: [])
        status = "保持在原扫描区域，等待追踪恢复"
    }
    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        switch camera.trackingState {
        case .normal: tracking = "追踪正常"
        case .notAvailable: tracking = "追踪不可用"
        case .limited(let reason):
            switch reason {
            case .initializing: tracking = "初始化中"
            case .excessiveMotion: tracking = "移动过快，请放慢"
            case .insufficientFeatures: tracking = "特征不足，移动至明亮区域"
            case .relocalizing: tracking = "正在恢复定位"
            @unknown default: tracking = "追踪受限"
            }
        }
    }
    func toggleMesh() {
        showMesh.toggle()
        nodes.values.forEach { $0.isHidden = !showMesh }
    }
    func setMeasurement(area: Bool) {
        measuring = true; areaMeasuring = area
        measureStart = nil; areaPoints.removeAll(); areaPointCount = 0
        markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
        measurement = ""; status = area ? "沿同一平面边界依次点击至少三点" : "点击第一个测量点"
    }
    func finishArea() {
        guard areaMeasuring, areaPoints.count >= 3 else { return }
        if let a = areaPoints.first, let b = areaPoints.last { line(a, b) }
        measurement = String(format: "约 %.2f m²", MeshData.polygonArea(areaPoints))
        areaMeasuring = false; measuring = false; areaPoints.removeAll(); areaPointCount = 0
        status = "面积为近似平面投影值，非专业测绘结果"
    }
    func clearMeasurement() {
        measuring = false; areaMeasuring = false; areaPoints.removeAll(); areaPointCount = 0
        measureStart = nil; measurement = ""
        markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
        status = "继续扫描"
    }
    func discard() {
        stop(); hasDraft = false; meshes.removeAll()
        nodes.values.forEach { $0.removeFromParentNode() }; nodes.removeAll()
        clearMeasurement(); vertices = 0; triangles = 0; target = nil; hasTarget = false
        status = "已放弃当前扫描"
    }
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard running, !processing, Date().timeIntervalSince(lastStats) >= 0.35 else { return }
        lastStats = Date()
        // Oldest anchors first, so large scenes cannot starve later anchors.
        let ordered = frame.anchors.sorted {
            (lastMeshUpdate[$0.identifier] ?? .distantPast) < (lastMeshUpdate[$1.identifier] ?? .distantPast)
        }
        ingest(ordered)
    }
    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { ingest(anchors) }
    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { ingest(anchors) }
    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        guard running else { return }
        if processing { for a in anchors { removedDuringProcessing.insert(a.identifier) } }
        for a in anchors { lastMeshUpdate.removeValue(forKey: a.identifier); meshes.removeValue(forKey: a.identifier); nodes.removeValue(forKey: a.identifier)?.removeFromParentNode() }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        stop(); self.error = error.localizedDescription
    }
    func sessionWasInterrupted(_ session: ARSession) { stop(); status = "扫描中断，请重新开始" }
    private func ingest(_ anchors: [ARAnchor]) {
        guard running, !processing else { return }
        let now = Date()
        let selected = anchors.compactMap { $0 as? ARMeshAnchor }.filter { anchor in
            guard let last = lastMeshUpdate[anchor.identifier] else { return true }
            return now.timeIntervalSince(last) >= 0.30
        }
        guard !selected.isEmpty else { return }
        // Bound retained ARFrame and anchor buffers to one batch.
        let batch = Array(selected.prefix(32))
        let frame = view.session.currentFrame
        let generation = captureGeneration
        let previous = batch.reduce(into: [UUID: MeshData]()) { result, anchor in
            result[anchor.identifier] = meshes[anchor.identifier]
        }
        processing = true
        removedDuringProcessing.removeAll()
        meshQueue.async {
            var results = [(UUID, MeshData, SCNGeometry)]()
            for anchor in batch {
                autoreleasepool {
                    var data = MeshData.read(anchor)
                    guard data.isValid else { return }
                    let old = previous[anchor.identifier]
                    if let frame { MeshColor.capture(&data, frame: frame, previous: old) }
                    if data.colors == nil, let old, old.points == data.points { data.colors = old.colors }
                    results.append((anchor.identifier, data, data.geometry(wire: true)))
                }
            }
            DispatchQueue.main.async {
                self.processing = false
                defer { self.removedDuringProcessing.removeAll() }
                guard self.running, self.captureGeneration == generation else { return }
                for (id, data, geometry) in results {
                    guard !self.removedDuringProcessing.contains(id) else { continue }
                    self.lastMeshUpdate[id] = now
                    self.meshes[id] = data
                    let node = self.nodes[id] ?? SCNNode()
                    node.geometry = geometry
                    node.categoryBitMask = 1
                    node.isHidden = !self.showMesh
                    if self.nodes[id] == nil {
                        self.view.scene.rootNode.addChildNode(node)
                        self.nodes[id] = node
                    }
                }
                self.vertices = self.meshes.values.reduce(0) { $0 + $1.count }
                self.triangles = self.meshes.values.reduce(0) { $0 + $1.triangles }
                if self.triangles > 800_000 {
                    self.stop()
                    self.status = "网格较大，已暂停；请保存当前成果"
                }
            }
        }
    }
    private func worldPoint(_ p: CGPoint) -> SIMD3<Float>? {
        if let hit = view.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .categoryBitMask: 1]).first {
            return SIMD3(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z)
        }
        guard let query = view.raycastQuery(from: p, allowing: .estimatedPlane, alignment: .any),
              let hit = view.session.raycast(query).first else { return nil }
        let t = hit.worldTransform.columns.3
        return SIMD3(t.x, t.y, t.z)
    }
    private func marker(_ p: SIMD3<Float>, color: UIColor) {
        let g = SCNSphere(radius: 0.015); g.firstMaterial?.diffuse.contents = color
        let n = SCNNode(geometry: g); n.simdPosition = p; n.categoryBitMask = 2
        view.scene.rootNode.addChildNode(n); markers.append(n)
    }
    private func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>) {
        let delta = b-a, length = simd_length(delta)
        guard length > 0.00001 else { return }
        let g = SCNCylinder(radius: 0.004, height: CGFloat(length))
        g.firstMaterial?.diffuse.contents = UIColor.systemYellow
        let n = SCNNode(geometry: g)
        n.simdPosition = (a+b)/2
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0,1,0), to: delta/length)
        n.categoryBitMask = 2
        view.scene.rootNode.addChildNode(n); markers.append(n)
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard running, let p = worldPoint(gesture.location(in: view)) else { return }
        if measuring {
            if areaMeasuring {
                if let last = areaPoints.last { line(last,p) }
                areaPoints.append(p); areaPointCount = areaPoints.count
                marker(p, color: .systemYellow)
                status = "已选 \(areaPoints.count) 点；沿边界顺序选点"
                return
            }
            if let a = measureStart {
                marker(p, color: .systemYellow); line(a,p)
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
        guard hasDraft, !saving else { return }
        if mode == .object && target == nil { error = "先点击物体表面确定裁剪中心。"; return }
        guard !meshes.isEmpty else { error = "尚未采集到网格，请继续移动手机。"; return }
        let chunks = meshes.keys.sorted { $0.uuidString < $1.uuidString }.compactMap { meshes[$0] }, center = mode == .object ? target : nil, r = radius, m = mode
        stop(); saving = true; status = "正在保存模型…"
        DispatchQueue.global(qos: .userInitiated).async {
            var all = MeshData()
            for chunk in chunks { all.append(chunk, center: center, radius: r) }
            all = all.sanitized()
            do {
                guard all.triangles > 0 else { throw NSError(domain: "LidarStudio", code: 1, userInfo: [NSLocalizedDescriptionKey:"裁剪范围内没有网格，请扩大半径后重新扫描。"]) }
                _ = try ScanStore.save(all, mode: m)
                DispatchQueue.main.async {
                    self.records = ScanStore.records(); self.saving = false; self.hasDraft = false
                    self.meshes.removeAll(); self.nodes.values.forEach { $0.removeFromParentNode() }; self.nodes.removeAll()
                    self.markers.forEach { $0.removeFromParentNode() }; self.markers.removeAll()
                    self.status = "保存成功，可在模型库查看"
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
    let wire: Bool
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero)
        let s = SCNScene(), node = SCNNode(geometry: mesh.geometry(wire: wire))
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
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TabView {
            ScanPage(scanner: scanner).tabItem { Label("扫描", systemImage: "viewfinder") }
            LibraryPage(scanner: scanner).tabItem { Label("模型库", systemImage: "square.stack.3d.up") }
            RoomLibraryPage(meshScanner: scanner).tabItem { Label("房间", systemImage: "house") }
        }.tint(.mint)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && (scanner.running || scanner.canResume) { scanner.stop(); scanner.status = "已暂停；返回后可保存当前成果" }
        }
        .alert("空间扫描", isPresented: Binding(get: { scanner.error != nil }, set: { if !$0 { scanner.error = nil } })) {
            Button("知道了", role: .cancel) { scanner.error = nil }
        } message: { Text(scanner.error ?? "") }
    }
}
struct ScanPage: View {
    @ObservedObject var scanner: Scanner
    @State private var confirmDiscard = false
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
            }.pickerStyle(.segmented).disabled(scanner.hasDraft || scanner.saving).padding(.horizontal, 18)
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
                        Spacer()
                        if scanner.running { Button { scanner.toggleMesh() } label: { Image(systemName: scanner.showMesh ? "square.3.layers.3d" : "eye.slash") }.foregroundStyle(.mint) }
                        Text("LiDAR").foregroundStyle(.mint)
                    }.font(.caption.monospaced()).padding(12)
                    if scanner.running { Text(scanner.tracking).font(.caption).padding(7).background(.black.opacity(0.65), in: Capsule()) }
                    Spacer()
                    if scanner.areaMeasuring && scanner.areaPointCount >= 3 { Button("闭合并计算面积") { scanner.finishArea() }.buttonStyle(.borderedProminent).tint(.yellow) }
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
                    Menu {
                        Button("两点测距") { scanner.setMeasurement(area: false) }
                        Button("多点平面面积") { scanner.setMeasurement(area: true) }
                        Button("清除测量") { scanner.clearMeasurement() }
                    } label: { Label(scanner.measuring ? "测量中" : "测量", systemImage: "ruler") }.buttonStyle(.bordered).tint(scanner.measuring ? .yellow : .mint)
                }
            }.padding(.horizontal, 22)
            Text(scanner.status).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).lineLimit(2).padding(.horizontal)
            HStack(spacing: 12) {
                if scanner.hasDraft && !scanner.saving {
                    Button("放弃") { confirmDiscard = true }.buttonStyle(.bordered).tint(.secondary)
                    if scanner.running { Button("暂停") { scanner.pause() }.buttonStyle(.bordered) }
                    else if scanner.canResume { Button("继续") { scanner.resume() }.buttonStyle(.bordered) }
                    Button { scanner.save() } label: { Label("完成并保存", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.mint)
                } else {
                    Button { scanner.start() } label: {
                        HStack { if scanner.saving { ProgressView() }; Label(scanner.saving ? "保存中" : "开始扫描", systemImage: "viewfinder") }.frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(.mint).disabled(scanner.saving)
                }
            }.controlSize(.large).padding(.horizontal, 18).padding(.bottom, 8)
        }.padding(.top, 10).background(Color(red: 0.045, green: 0.065, blue: 0.09))
        .confirmationDialog("放弃当前未保存的扫描？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("确认放弃", role: .destructive) { scanner.discard() }
            Button("取消", role: .cancel) {}
        }
        .onDisappear { if scanner.running || scanner.canResume { scanner.stop(); scanner.status = "切换页面，扫描已暂停；可返回保存" } }
    }
}
struct LibraryPage: View {
    @ObservedObject var scanner: Scanner
    @State private var search = ""
    @State private var renameRecord: ScanRecord?
    @State private var draftName = ""
    private var visible: [ScanRecord] {
        scanner.records.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        NavigationStack {
            List {
                if scanner.records.isEmpty {
                    ContentUnavailableView("暂无模型", systemImage: "cube.transparent", description: Text("完成一次扫描后，模型将保存在本机。"))
                }
                ForEach(visible) { r in
                    NavigationLink { ModelPage(record: r) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: r.mode == .room ? "cube.transparent" : "shippingbox").font(.title2).foregroundStyle(.mint).frame(width: 44)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(r.name).font(.headline)
                                Text("\(r.vertices.formatted()) 顶点 · \(r.triangles.formatted()) 面").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 8)
                    }.contextMenu {
                        Button("重命名", systemImage: "pencil") { renameRecord = r; draftName = r.name }
                    }
                }.onDelete { indices in
                    let selected = indices.map { visible[$0] }
                    for r in selected {
                        do { try FileManager.default.removeItem(at: r.folder) }
                        catch { scanner.error = error.localizedDescription }
                    }
                    scanner.records = ScanStore.records()
                }
            }.navigationTitle("模型库").searchable(text: $search, prompt: "搜索模型")
            .onAppear { scanner.records = ScanStore.records() }
            .alert("重命名模型", isPresented: Binding(get: { renameRecord != nil }, set: { if !$0 { renameRecord = nil } })) {
                TextField("名称", text: $draftName)
                Button("取消", role: .cancel) { renameRecord = nil }
                Button("保存") {
                    if let r = renameRecord {
                        do { try ScanStore.rename(r, to: draftName); scanner.records = ScanStore.records() }
                        catch { scanner.error = error.localizedDescription }
                    }
                    renameRecord = nil
                }
            }
        }
    }
}
struct ModelPage: View {
    let record: ScanRecord
    @State private var mesh: MeshData?
    @State private var failed = false
    @State private var wire = false
    @State private var resetID = UUID()
    @State private var surfaceArea = 0.0
    @State private var usdzReady = false
    @State private var exportingUSDZ = false
    @State private var exportError: String?
    var body: some View {
        VStack(spacing: 16) {
            if let mesh {
                Preview3D(mesh: mesh, wire: wire).id(resetID).clipShape(RoundedRectangle(cornerRadius: 16))
                HStack {
                    Button(wire ? "实体模式" : "线框模式") { wire.toggle(); resetID = UUID() }
                    Spacer()
                    Button("重置视角") { resetID = UUID() }
                    NavigationLink("裁剪编辑") { MeshEditorPage(original: mesh, record: record) }
                }.buttonStyle(.bordered)
                Text("拖动旋转 · 双指缩放和平移").font(.caption).foregroundStyle(.secondary)
                let d = mesh.dimensions
                Text(String(format: "包围盒  %.2f × %.2f × %.2f m", d.x, d.y, d.z)).font(.subheadline.monospacedDigit())
                Text(String(format: "网格表面积约 %.2f m²（含全部三角面）", surfaceArea)).font(.caption).foregroundStyle(.secondary)
                HStack {
                    ShareLink(item: record.folder.appendingPathComponent("model.obj")) { Label("OBJ 导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    ShareLink(item: record.folder.appendingPathComponent("model.ply")) { Label("PLY 导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    if FileManager.default.fileExists(atPath: record.folder.appendingPathComponent("model.stl").path) {
                        ShareLink(item: record.folder.appendingPathComponent("model.stl")) { Label("STL", systemImage: "square.and.arrow.up") }
                    }
                }.buttonStyle(.borderedProminent).tint(.mint)
                if mesh.colors != nil {
                    Text("真实顶点颜色覆盖率：\(Int(mesh.colorCoverage*100))% · PLY 支持颜色")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if usdzReady {
                    ShareLink(item: record.folder.appendingPathComponent("model.usdz")) {
                        Label("USDZ 导出", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.bordered).tint(.mint)
                } else if exportingUSDZ {
                    ProgressView("正在生成 USDZ…")
                } else {
                    Button("生成 USDZ") {
                        exportingUSDZ = true
                        let url = record.folder.appendingPathComponent("model.usdz")
                        Task {
                            defer { exportingUSDZ = false }
                            do {
                                try await Task.detached(priority:.userInitiated) { try USDZExporter.write(mesh,to:url) }.value
                                usdzReady = true
                            } catch { exportError = error.localizedDescription }
                        }
                    }.buttonStyle(.bordered).tint(.mint)
                }
                Text("OBJ / PLY / USDZ：米；STL：毫米").font(.caption2).foregroundStyle(.secondary)
            } else if failed { ContentUnavailableView("模型读取失败", systemImage: "exclamationmark.triangle") }
            else { ProgressView("加载模型…").frame(maxHeight: .infinity) }
        }.padding(16).navigationTitle(record.name).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(exportingUSDZ)
        .alert("导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("确定") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .task {
            usdzReady = FileManager.default.fileExists(atPath:record.folder.appendingPathComponent("model.usdz").path)
            let folder = record.folder
            let data = await Task.detached(priority: .userInitiated) { () -> MeshData? in
                try? MeshArchive.read(folder: folder)
            }.value
            let valid = data?.isValid == true ? data : nil
            surfaceArea = await Task.detached(priority: .userInitiated) { valid?.surfaceArea ?? 0 }.value
            mesh = valid; failed = valid == nil
        }
    }
}
