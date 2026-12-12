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
    private static func missingColors(_ count: Int) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(count * 4)
        for _ in 0..<count { bytes.append(contentsOf: MeshColor.missing) }
        return bytes
    }
    mutating func appendColor(_ color: [UInt8], previousCount: Int) {
        if colors == nil { colors = Self.missingColors(previousCount) }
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
            let floats = rgba.map { Float($0)/255 }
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
                if colors == nil { colors = Self.missingColors(count) }
                if let incoming = other.colors { colors?.append(contentsOf: incoming) }
                else { colors?.append(contentsOf: Self.missingColors(other.count)) }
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
            guard let record = try? JSONDecoder().decode(ScanRecord.self, from: data),
                  url.lastPathComponent == record.id.uuidString else { return nil }
            return record
        }.sorted { $0.date > $1.date }
    }
    static func rename(_ record: ScanRecord, to name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw NSError(domain: "LidarStudio", code: 3, userInfo: [NSLocalizedDescriptionKey:"名称不能为空。"]) }
        var changed = record
        changed.name = String(title.prefix(80))
        try JSONEncoder().encode(changed).write(to: changed.folder.appendingPathComponent("record.json"), options: .atomic)
    }
    static func save(_ mesh: MeshData, mode: ScanMode, name: String? = nil, id: UUID = UUID()) throws -> ScanRecord {
        guard mesh.isValid else { throw NSError(domain: "LidarStudio", code: 2, userInfo: [NSLocalizedDescriptionKey:"模型数据无效，无法保存。"]) }
        let record = ScanRecord(id: id, name: name ?? ((mode == .room ? "空间" : "物体") + " · " + Date().formatted(date: .abbreviated, time: .shortened)), date: Date(), mode: mode == .room ? .room : .object, vertices: mesh.count, triangles: mesh.triangles)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        // A recovered draft reuses its original ID. Never reuse an interrupted staging directory.
        let staging = base.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try MeshArchive.encode(mesh).write(to: staging.appendingPathComponent("mesh.ldm"), options: .atomic)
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
    @Published var radius: Float = 0.75 {
        didSet { if running && target != nil { requestFocus() } }
    }
    private let focusNode = SCNNode()
    private var focusBusy = false
    private var focusPending = false
    @Published private(set) var focusCount: Int?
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
    private var advancedMeasure: String? = nil
    private var lastStats = Date.distantPast
    private let meshQueue = DispatchQueue(label: "studio.mesh.processing", qos: .userInitiated)
    @Published private(set) var processing = false
    @Published private(set) var restoring = true
    @Published private(set) var recoveryFailed = false
    @Published private(set) var lastCheckpoint: Date?
    @Published private(set) var draftWarning: String?
    @Published var reviewDraft: ScanDraft?
    private var draftID = UUID()
    private var checkpointBusy = false
    private var lastAttempt = Date.distantPast
    private var reviewAfterBatch = false
    private var captureGeneration = UUID()
    private var removedDuringProcessing = Set<UUID>()
    override init() {
        super.init()
        view.scene = SCNScene()
        focusNode.categoryBitMask = 1
        view.scene.rootNode.addChildNode(focusNode)
        view.session.delegate = self
        view.session.delegateQueue = .main
        view.automaticallyUpdatesLighting = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        restoreDraft()
    }
    func start() {
        guard !running, !saving, !hasDraft, !restoring, !recoveryFailed else { return }
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else { error = "当前设备不支持 LiDAR 三维重建。"; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
            error = "请在设置中允许摄像头权限。"; return
        }
        captureGeneration = UUID()
        lastStats = .distantPast
        nodes.values.forEach { $0.removeFromParentNode() }
        markers.forEach { $0.removeFromParentNode() }
        nodes.removeAll(); meshes.removeAll(); markers.removeAll()
        resetFocus()
        target = nil; hasTarget = false; measuring = false; measureStart = nil; measurement = ""
        vertices = 0; triangles = 0
        areaPoints.removeAll(); areaPointCount = 0; areaMeasuring = false
        lastMeshUpdate.removeAll(); hasDraft = false; canResume = false; tracking = "初始化追踪"
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
        if mode == .room { config.planeDetection = [.horizontal, .vertical] }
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
    func pause(resumable: Bool = true) {
        guard running, hasDraft, !saving else { return }
        view.session.pause()
        running = false
        canResume = resumable
        status = resumable ? "已暂停，可继续扫描或预览保存" : "已停止采集，可预览保存已有网格"
        if !processing { checkpoint(force: true) }
    }
    func resume() {
        guard canResume, hasDraft, !running, !saving, !processing, reviewDraft == nil else { return }
        guard let config = view.session.configuration else {
            canResume = false; status = "无法恢复定位；请保存已有网格"; return
        }
        canResume = false
        tracking = "正在恢复追踪"
        running = true
        requestFocus()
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
        applyMeshVisibility()
    }
    private func applyMeshVisibility() {
        let focused = mode == .object && target != nil
        nodes.values.forEach { $0.isHidden = !showMesh || focused }
        focusNode.isHidden = !showMesh || !focused
    }
    private func resetFocus() {
        focusPending = false
        focusCount = nil
        focusNode.geometry = nil
    }
    func reselectObject() {
        guard mode == .object, running else { return }
        clearMeasurement()
        target = nil
        hasTarget = false
        showMesh = true
        resetFocus()
        applyMeshVisibility()
        status = "轻点物体侧面的网格，避开桌面"
    }
    private func requestFocus() {
        guard running, let center = target, mode == .object else { return }
        guard !focusBusy else { focusPending = true; return }
        focusBusy = true
        focusPending = false
        let generation = captureGeneration, r = radius
        let chunks = Array(meshes.values)
        meshQueue.async {
            let focus = ObjectFocus.overlay(chunks, center: center, radius: r)
            let count = focus.triangles
            let geometry = count == 0 ? nil : focus.geometry(wire: true)
            DispatchQueue.main.async {
                self.focusBusy = false
                if self.captureGeneration == generation && self.target == center && self.radius == r {
                    self.focusNode.geometry = geometry
                    self.focusCount = count
                }
                if self.focusPending { self.requestFocus() }
            }
        }
    }
    func setMeasurement(area: Bool) {
        advancedMeasure = nil
        measuring = true; areaMeasuring = area
        measureStart = nil; areaPoints.removeAll(); areaPointCount = 0
        markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
        measurement = ""; status = area ? "沿同一平面边界依次点击至少三点" : "点击第一个测量点"
    }
    func setAdvancedMeasurement(angle: Bool) {
        setMeasurement(area: false)
        advancedMeasure = angle ? "angle" : "height"
        status = angle ? "依次点击端点、角顶点、另一端点" : "点击高度起点"
    }
    func finishArea() {
        guard areaMeasuring, areaPoints.count >= 3 else { return }
        if let a = areaPoints.first, let b = areaPoints.last { line(a, b) }
        measurement = String(format: "约 %.2f m²", MeshData.polygonArea(areaPoints))
        areaMeasuring = false; measuring = false; areaPoints.removeAll(); areaPointCount = 0
        status = "面积为近似平面投影值，非专业测绘结果"
    }
    func clearMeasurement() {
        advancedMeasure = nil
        measuring = false; areaMeasuring = false; areaPoints.removeAll(); areaPointCount = 0
        measureStart = nil; measurement = ""
        markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
        status = "继续扫描"
    }
    func discard() {
        guard !saving, !restoring else { return }
        stop()
        resetFocus()
        reviewAfterBatch = false
        recoveryFailed = false
        hasDraft = false
        removeCheckpoint()
        meshes.removeAll()
        lastMeshUpdate.removeAll()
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
        updateCounts()
        requestFocus()
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        guard hasDraft else { return }
        pause(resumable: false)
        canResume = false
        self.error = error.localizedDescription
    }
    func sessionWasInterrupted(_ session: ARSession) { pause() }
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
                guard self.hasDraft, self.captureGeneration == generation else { return }
                for (id, data, geometry) in results {
                    guard !self.removedDuringProcessing.contains(id) else { continue }
                    self.lastMeshUpdate[id] = now
                    self.meshes[id] = data
                    let node = self.nodes[id] ?? SCNNode()
                    node.geometry = geometry
                    node.categoryBitMask = 1
                    node.isHidden = !self.showMesh || self.target != nil
                    if self.nodes[id] == nil {
                        self.view.scene.rootNode.addChildNode(node)
                        self.nodes[id] = node
                    }
                }
                self.updateCounts()
                self.requestFocus()
                if self.triangles > 800_000 {
                    self.canResume = false
                    if self.running { self.pause(resumable: false) }
                    else { self.checkpoint(force: true) }
                    self.status = "网格较大，已停止采集，请预览并保存"
                } else {
                    self.checkpoint(force: !self.running)
                }
                if self.reviewAfterBatch {
                    self.reviewAfterBatch = false
                    self.review()
                }
            }
        }
    }
    private func worldPoint(_ p: CGPoint) -> SIMD3<Float>? {
        if let hit = view.hitTest(p, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .categoryBitMask: 1]).first {
            return SIMD3(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z)
        }
        guard measuring || mode != .object else { return nil }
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
        guard running else { return }
        if !measuring && mode == .object && hasTarget { return }
        if !measuring && mode == .object && !showMesh {
            showMesh = true
            applyMeshVisibility()
        }
        guard let p = worldPoint(gesture.location(in: view)) else {
            status = "这里还没有表面网格，请从侧面补扫后再点"
            return
        }
        if measuring {
            if advancedMeasure == "angle" {
                if areaPoints.count == 3 {
                    areaPoints.removeAll()
                    markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
                    measurement = ""
                }
                if let last = areaPoints.last { line(last,p) }
                marker(p,color:.systemYellow)
                areaPoints.append(p)
                if areaPoints.count == 3 {
                    if let degrees = MeshMeasurement.angle(areaPoints[0],areaPoints[1],areaPoints[2]) {
                        measurement = String(format:"%.1f°",degrees)
                        status = "角度测量完成；点击重新测量"
                    } else { status = "测量点过近，请重新选点" }
                } else { status = areaPoints.count == 1 ? "点击角顶点" : "点击另一端点" }
                return
            }
            if areaMeasuring {
                if let last = areaPoints.last { line(last,p) }
                areaPoints.append(p); areaPointCount = areaPoints.count
                marker(p, color: .systemYellow)
                status = "已选 \(areaPoints.count) 点；沿边界顺序选点"
                return
            }
            if let a = measureStart {
                marker(p, color: .systemYellow); line(a,p)
                if advancedMeasure == "height" {
                    measurement = String(format: "高差 %.2f m", MeshMeasurement.height(a,p))
                } else {
                    measurement = String(format: "%.2f m", simd_distance(a,p))
                }
                measureStart = nil
                status = "测量完成；点击可重新测量"
            } else {
                markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
                measureStart = p; marker(p, color: .systemYellow)
                measurement = ""; status = "点击第二个测量点"
            }
        } else if mode == .object {
            target = p; hasTarget = true
            applyMeshVisibility()
            requestFocus()
            markers.forEach { $0.removeFromParentNode() }; markers.removeAll()
            marker(p, color: .systemTeal)
            status = "已锁定选点，只显示半径内网格。预览时可切除桌面"
        }
    }
    private func snapshot() -> ScanDraft {
        let info = ScanDraft.Info(version: 1, id: draftID, mode: mode == .room ? .room : .object,
                                  center: target, radius: radius, date: Date())
        let chunks = meshes.keys.sorted { $0.uuidString < $1.uuidString }.compactMap { meshes[$0] }
        return ScanDraft(info: info, chunks: chunks)
    }

    func restoreDraft() {
        guard !hasDraft, !saving else { return }
        restoring = true
        recoveryFailed = false
        DraftStore.queue.async {
            do {
                let draft = try DraftStore.local.read()
                DispatchQueue.main.async {
                    self.restoring = false
                    guard let draft, let mesh = draft.chunks.first else { return }
                    if self.records.contains(where: { $0.id == draft.id }) {
                        self.removeCheckpoint()
                        return
                    }
                    self.draftID = draft.id
                    self.mode = draft.info.mode == .room ? .room : .object
                    self.target = draft.info.center
                    self.hasTarget = self.target != nil
                    self.radius = draft.info.radius
                    self.meshes = [draft.id: mesh]
                    self.updateCounts()
                    self.hasDraft = true
                    self.lastCheckpoint = draft.info.date
                    self.status = "已恢复本机草稿，可预览并保存。重新启动后无法继续定位。"
                }
            } catch {
                DispatchQueue.main.async {
                    self.restoring = false
                    self.recoveryFailed = true
                    self.status = "草稿暂时无法读取，请解锁设备后重试，或放弃草稿。"
                }
            }
        }
    }

    private func checkpoint(force: Bool = false) {
        guard hasDraft, !saving, !meshes.isEmpty else { return }
        guard force || (!checkpointBusy && Date().timeIntervalSince(lastAttempt) >= 20) else { return }
        let draft = snapshot()
        lastAttempt = Date()
        checkpointBusy = true
        DraftStore.queue.async {
            let failure: String?
            do { try DraftStore.local.write(draft); failure = nil }
            catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                guard self.draftID == draft.id, self.hasDraft else { return }
                self.checkpointBusy = false
                self.draftWarning = failure
                if failure == nil { self.lastCheckpoint = draft.info.date }
            }
        }
    }

    private func removeCheckpoint() {
        draftID = UUID()
        lastAttempt = .distantPast
        lastCheckpoint = nil
        checkpointBusy = false
        draftWarning = nil
        restoring = true
        DraftStore.queue.async {
            defer { DispatchQueue.main.async { self.restoring = false } }
            do { try DraftStore.local.remove() }
            catch {
                DispatchQueue.main.async {
                    self.recoveryFailed = true
                    self.status = "未能清除旧草稿，请重试。"
                }
            }
        }
    }

    private func updateCounts() {
        vertices = meshes.values.reduce(0) { $0 + $1.count }
        triangles = meshes.values.reduce(0) { $0 + $1.triangles }
    }

    func review() {
        guard hasDraft, !saving else { return }
        if running { pause() }
        if processing {
            reviewAfterBatch = true
            status = "正在接收最后一批网格…"
            return
        }
        guard !meshes.isEmpty else { error = "尚未采集到网格，请继续扫描。"; return }
        reviewDraft = snapshot()
    }

    func saveReviewed(_ model: MeshData, as kind: ScanMode, completion: @escaping (String?) -> Void) {
        guard hasDraft, !running, !saving, reviewDraft?.id == draftID else { return }
        let id = draftID
        saving = true
        status = "正在保存模型…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try ScanStore.save(model, mode: kind, id: id)
                DispatchQueue.main.async {
                    self.records = ScanStore.records()
                    self.saving = false
                    self.discard()
                    self.status = "保存成功，可在模型库查看"
                    completion(nil)
                }
            } catch {
                DispatchQueue.main.async {
                    self.saving = false
                    self.status = "保存失败，已保留草稿"
                    completion(error.localizedDescription)
                }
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
    var onPick: ((SIMD3<Float>) -> Void)? = nil

    final class Coordinator: NSObject {
        var onPick: ((SIMD3<Float>) -> Void)?
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView, let model, let onPick else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.backFaceCulling: false,
                                                     .searchMode: SCNHitTestSearchMode.closest.rawValue])
            guard let hit = hits.first(where: { $0.node === model }) else { return }
            let p = hit.worldCoordinates
            onPick(SIMD3<Float>(p.x, p.y, p.z))
        }

        var wire = false
        weak var model: SCNNode?
        var task: Task<Void, Never>?
        func applyStyle() {
            guard let material = model?.geometry?.firstMaterial else { return }
            material.fillMode = wire ? .lines : .fill
            material.lightingModel = wire ? .constant : .lambert
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero)
        v.backgroundColor = UIColor(red: 0.05, green: 0.08, blue: 0.11, alpha: 1)
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
        spinner.startAnimating()
        let coordinator = context.coordinator
        coordinator.onPick = onPick
        if onPick != nil {
            let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
            tap.cancelsTouchesInView = false
            v.addGestureRecognizer(tap)
        }
        let source = mesh
        coordinator.wire = wire
        coordinator.task = Task { @MainActor [weak v, weak coordinator] in
            let geometry = await Task.detached(priority: .userInitiated) { source.geometry() }.value
            guard !Task.isCancelled, let v, let coordinator else { return }
            let s = SCNScene(), node = SCNNode(geometry: geometry)
            s.rootNode.addChildNode(node)
            let (lo, hi) = node.boundingBox
            let center = SIMD3<Float>((lo.x+hi.x)/2, (lo.y+hi.y)/2, (lo.z+hi.z)/2)
            let d = max(0.05, max(hi.x-lo.x, max(hi.y-lo.y, hi.z-lo.z)))
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.zNear = Double(max(0.001, d * 0.001))
            camera.camera?.zFar = Double(max(100, d*10))
            camera.simdPosition = center + SIMD3<Float>(d*0.9, d*0.65, d*1.5)
            camera.look(at: SCNVector3(center.x, center.y, center.z))
            s.rootNode.addChildNode(camera)
            coordinator.model = node
            coordinator.applyStyle()
            v.scene = s
            v.pointOfView = camera
            v.allowsCameraControl = true
            v.autoenablesDefaultLighting = true
            v.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
            spinner.removeFromSuperview()
        }
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.onPick = onPick
        if context.coordinator.wire != wire {
            context.coordinator.wire = wire
            context.coordinator.applyStyle()
        }
    }
    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        uiView.scene = nil
    }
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
            if phase == .background { scanner.pause() }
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
                        Text(scanner.hasDraft ? "可预览已采集的网格" : (scanner.mode == .room ? "采集房间及建筑的三维网格" : "点击物体后围绕目标扫描")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                VStack {
                    HStack {
                        Label(scanner.running ? "采集中" : (scanner.hasDraft ? "已暂停" : "待机"), systemImage: "circle.fill").foregroundStyle(scanner.running ? .mint : .secondary)
                        Spacer()
                        if scanner.running { Button { scanner.toggleMesh() } label: { Image(systemName: scanner.showMesh ? "square.3.layers.3d" : "eye.slash") }.foregroundStyle(.mint) }
                        Text("LiDAR").foregroundStyle(.mint)
                    }.font(.caption.monospaced()).padding(12)
                    if scanner.running { Text(scanner.tracking).font(.caption).padding(7).background(.black.opacity(0.65), in: Capsule()) }
                    Spacer()
                    if scanner.running && scanner.hasTarget && !scanner.measuring {
                        HStack {
                            if let count = scanner.focusCount {
                                Text(count == 0 ? "范围内无完整面，请补扫或调大半径" : "范围内 " + count.formatted() + " 面")
                                    .font(.caption.monospacedDigit())
                            } else { Text("更新范围…").font(.caption) }
                            Button("重选") { scanner.reselectObject() }.buttonStyle(.bordered)
                        }.padding(6).background(.black.opacity(0.7), in: Capsule())
                    }
                    if scanner.areaMeasuring && scanner.areaPointCount >= 3 { Button("闭合并计算面积") { scanner.finishArea() }.buttonStyle(.borderedProminent).tint(.yellow) }
                    if !scanner.measurement.isEmpty { Text(scanner.measurement).font(.title.bold()).padding(12).background(.ultraThinMaterial, in: Capsule()) }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12))).padding(.horizontal, 14)
            if scanner.mode == .object {
                HStack {
                    Button("桌面小物") { scanner.radius = 0.18 }
                        .font(.caption).buttonStyle(.bordered)
                    Slider(value: $scanner.radius, in: 0.15...2.0, step: 0.01)
                        .accessibilityLabel("裁剪半径")
                    Text(String(format: "%.2f m", scanner.radius)).font(.caption.monospaced())
                }.padding(.horizontal, 18)
            }
            HStack {
                VStack(alignment: .leading) { Text(scanner.hasTarget ? "总顶点" : "顶点").font(.caption).foregroundStyle(.secondary); Text(scanner.vertices.formatted()).font(.headline.monospacedDigit()) }
                Spacer()
                VStack(alignment: .leading) { Text(scanner.hasTarget ? "总三角面" : "三角面").font(.caption).foregroundStyle(.secondary); Text(scanner.triangles.formatted()).font(.headline.monospacedDigit()) }
                Spacer()
                if scanner.running {
                    Menu {
                        Button("两点测距") { scanner.setMeasurement(area: false) }
                        Button("多点平面面积") { scanner.setMeasurement(area: true) }
                        Button("三点角度") { scanner.setAdvancedMeasurement(angle: true) }
                        Button("垂直高差") { scanner.setAdvancedMeasurement(angle: false) }
                        Button("清除测量") { scanner.clearMeasurement() }
                    } label: { Label(scanner.measuring ? "测量中" : "测量", systemImage: "ruler") }.buttonStyle(.bordered).tint(scanner.measuring ? .yellow : .mint)
                }
            }.padding(.horizontal, 22)
            if let warning = scanner.draftWarning {
                Text("草稿写入失败 · \(warning)").foregroundStyle(.orange).font(.caption).lineLimit(2)
            } else if let date = scanner.lastCheckpoint {
                Text("本机草稿 · \(date.formatted(date: .omitted, time: .standard)) · 含裁剪前网格")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text(scanner.status).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).lineLimit(2).padding(.horizontal)
            HStack(spacing: 12) {
                if scanner.restoring { ProgressView("检查草稿…") }
                else if scanner.recoveryFailed {
                    Button("放弃草稿", role: .destructive) { confirmDiscard = true }
                    Button("重试读取") { scanner.restoreDraft() }.buttonStyle(.bordered)
                } else if scanner.hasDraft && !scanner.saving {
                    Button("放弃") { confirmDiscard = true }.buttonStyle(.bordered).tint(.secondary)
                    if scanner.running { Button("暂停") { scanner.pause() }.buttonStyle(.bordered) }
                    else if scanner.canResume { Button("继续") { scanner.resume() }.buttonStyle(.bordered).disabled(scanner.processing) }
                    Button { scanner.review() } label: {
                        Text("预览保存").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(.mint)
                        .disabled(scanner.triangles == 0 || (!scanner.running && scanner.processing))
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
        .onDisappear { scanner.pause() }
        .sheet(item: $scanner.reviewDraft) { draft in
            ScanReview(scanner: scanner, draft: draft)
        }
    }
}
struct LibraryPage: View {
    @ObservedObject var scanner: Scanner
    @State private var search = ""
    @State private var pendingDelete: ScanRecord?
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
                    .swipeActions(allowsFullSwipe: false) {
                        Button("删除", role: .destructive) { pendingDelete = r }
                    }
                }
            }.navigationTitle("模型库").searchable(text: $search, prompt: "搜索模型")
            .onAppear { scanner.records = ScanStore.records() }
            .confirmationDialog("删除模型「\(pendingDelete?.name ?? "")」及其所有导出文件？",
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { record in
                Button("确认删除", role: .destructive) {
                    do { try FileManager.default.removeItem(at: record.folder); scanner.records = ScanStore.records() }
                    catch { scanner.error = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            }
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
    @State private var dimensions = SIMD3<Float>.zero
    @State private var coverage = 0
    @State private var exporting: MeshExporter.Format?
    @State private var job: Task<URL, Error>?
    @State private var extracting = false
    @State private var share: SharedFile?
    @State private var exportError: String?

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func export(_ format: MeshExporter.Format, mesh: MeshData) {
        guard exporting == nil else { return }
        exporting = format
        let folder = record.folder
        let operation = Task.detached(priority: .userInitiated) {
            try MeshExporter.export(mesh, format: format, to: folder)
        }
        job = operation
        Task {
            defer { exporting = nil; job = nil }
            do {
                let url = try await operation.value
                if !operation.isCancelled { share = SharedFile(url: url) }
            } catch is CancellationError {
                // The preview stays open for another format.
            } catch { exportError = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            if let mesh {
                Preview3D(mesh: mesh, wire: wire).id(resetID).clipShape(RoundedRectangle(cornerRadius: 16))
                HStack {
                    Button(wire ? "实体模式" : "线框模式") { wire.toggle() }
                    Spacer()
                    Button("重置视角") { resetID = UUID() }
                    NavigationLink("裁剪编辑") { MeshEditorPage(original: mesh, record: record) }
                }.buttonStyle(.bordered).disabled(exporting != nil)
                Button { extracting = true } label: {
                    Label("提取物体并另存", systemImage: "viewfinder")
                }.disabled(exporting != nil)
                .sheet(isPresented: $extracting) { SavedObjectReview(original: mesh, record: record) }
                Text("拖动旋转 · 双指缩放和平移").font(.caption).foregroundStyle(.secondary)
                Text(String(format: "包围盒  %.2f × %.2f × %.2f m", dimensions.x, dimensions.y, dimensions.z)).font(.subheadline.monospacedDigit())
                Text(String(format: "网格表面积约 %.2f m²（含全部三角面）", surfaceArea)).font(.caption).foregroundStyle(.secondary)
                if mesh.colors != nil {
                    Text("顶点颜色覆盖 \(coverage)%").font(.caption).foregroundStyle(.secondary)
                }
                if let exporting {
                    HStack {
                        ProgressView("正在生成 \(exporting.rawValue.uppercased())…")
                        Spacer()
                        Button("取消") { job?.cancel() }
                    }
                } else {
                    Menu {
                        ForEach(MeshExporter.Format.allCases) { format in
                            Button(format.title) { export(format, mesh: mesh) }
                        }
                    } label: {
                        Label("导出模型", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            } else if failed { ContentUnavailableView("模型读取失败", systemImage: "exclamationmark.triangle") }
            else { ProgressView("加载模型…").frame(maxHeight: .infinity) }
        }.padding(16).navigationTitle(record.name).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(exporting != nil)
        .sheet(item: $share) { item in ModelShare(url: item.url) }
        .alert("导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("确定") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .task {
            guard mesh == nil else { return }
            let folder = record.folder
            let info = await Task.detached(priority: .userInitiated) { () -> (MeshData, Double, SIMD3<Float>, Int)? in
                guard let loaded = try? MeshArchive.read(folder: folder) else { return nil }
                return (loaded, loaded.surfaceArea, loaded.dimensions, Int(loaded.colorCoverage * 100))
            }.value
            guard !Task.isCancelled else { return }
            guard let info else { failed = true; return }
            surfaceArea = info.1
            dimensions = info.2
            coverage = info.3
            mesh = info.0
        }
    }
}

struct ModelShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
