import SwiftUI
import RoomPlan
import QuickLook
import AVFoundation

struct RoomRecord: Codable, Identifiable {
    let id: UUID
    var name: String
    let date: Date
    let walls: Int
    let doors: Int
    let windows: Int
    let openings: Int
    let objects: Int
    var folder: URL { RoomStore.base.appendingPathComponent(id.uuidString, isDirectory: true) }
    var model: URL { folder.appendingPathComponent("room.usdz") }
    var json: URL { folder.appendingPathComponent("room.json") }
}

enum RoomStore {
    static var base: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rooms", isDirectory: true)
    }
    static func records() -> [RoomRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("record.json")),
                  let record = try? JSONDecoder().decode(RoomRecord.self, from: data),
                  url.lastPathComponent == record.id.uuidString,
                  FileManager.default.fileExists(atPath: record.model.path),
                  FileManager.default.fileExists(atPath: record.json.path) else { return nil }
            return record
        }.sorted { $0.date > $1.date }
    }
    static func save(_ room: CapturedRoom) throws -> RoomRecord {
        let record = RoomRecord(id: UUID(), name: "房间 · " + Date().formatted(date: .abbreviated, time: .shortened),
                                date: Date(), walls: room.walls.count, doors: room.doors.count,
                                windows: room.windows.count, openings: room.openings.count, objects: room.objects.count)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let stage = base.appendingPathComponent(".staging-" + record.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
            try room.export(to: stage.appendingPathComponent("room.usdz"), exportOptions: .parametric)
            let encoder = JSONEncoder()
            try encoder.encode(room).write(to: stage.appendingPathComponent("room.json"), options: .atomic)
            try encoder.encode(record).write(to: stage.appendingPathComponent("record.json"), options: .atomic)
            try fm.moveItem(at: stage, to: record.folder)
            return record
        } catch { try? fm.removeItem(at: stage); throw error }
    }
}

final class RoomScanner: NSObject, ObservableObject, RoomCaptureViewDelegate {
    enum Phase { case ready, scanning, processing, processed, saving }
    @Published private(set) var phase: Phase = .ready
    @Published var message: String?
    @Published private(set) var status = "沿墙缓慢移动，覆盖门窗与家具"
    @Published private(set) var record: RoomRecord?
    @Published private(set) var result: CapturedRoom?
    private(set) var captureView: RoomCaptureView?
    private var generation = UUID()

    override init() { super.init() }
    // The live camera/session coordinator is deliberately not restorable via NSCoder.
    required init?(coder: NSCoder) { return nil }
    func encode(with coder: NSCoder) {}

    func attach(_ view: RoomCaptureView) {
        captureView = view; view.delegate = self
    }
    func start() {
        guard phase == .ready, let captureView else { return }
        let access = AVCaptureDevice.authorizationStatus(for: .video)
        if access == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.start() }
                    else { self?.message = "请在系统设置中允许相机访问。" }
                }
            }
            return
        }
        guard access == .authorized else { message = "请在系统设置中允许相机访问。"; return }
        guard RoomCaptureSession.isSupported else { message = "当前设备不支持 RoomPlan。"; return }
        generation = UUID(); result = nil; record = nil
        phase = .scanning
        status = "扫描中：沿墙移动，观察系统识别提示"
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
    }
    func finish() {
        guard phase == .scanning else { return }
        phase = .processing; status = "正在识别房间结构…"
        captureView?.captureSession.stop()
    }
    func cancel() {
        generation = UUID()
        let wasScanning = phase == .scanning
        if phase != .saving { phase = .ready }
        if wasScanning { captureView?.captureSession.stop() }
        captureView?.delegate = nil; captureView = nil
    }
    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        guard phase == .processing else { return false }
        if let error { phase = .ready; message = error.localizedDescription; return false }
        return true
    }
    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        guard phase == .processing else { return }
        if let error { phase = .ready; message = error.localizedDescription; return }
        guard !processedResult.walls.isEmpty else {
            phase = .ready; message = "未识别到墙体，请重新扫描。"; return
        }
        result = processedResult; phase = .processed
        status = "结构识别完成，检查结果后保存"
    }
    func save() {
        guard phase == .processed, let room = result else { return }
        phase = .saving
        let token = generation
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let item = try RoomStore.save(room)
                DispatchQueue.main.async {
                    guard self.generation == token else { return }
                    self.record = item; self.phase = .processed; self.status = "已保存到房间库"
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.generation == token else { return }
                    self.phase = .processed; self.message = error.localizedDescription
                }
            }
        }
    }
}

struct RoomCaptureSurface: UIViewRepresentable {
    let scanner: RoomScanner
    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero)
        scanner.attach(view)
        return view
    }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

struct RoomCapturePage: View {
    @StateObject private var scanner = RoomScanner()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmExit = false
    var body: some View {
        VStack(spacing: 12) {
            if RoomCaptureSession.isSupported {
                RoomCaptureSurface(scanner: scanner).clipShape(RoundedRectangle(cornerRadius: 18))
                Text(scanner.status).font(.caption).foregroundStyle(.secondary)
                if let room = scanner.result {
                    Text("墙 \(room.walls.count) · 门 \(room.doors.count) · 窗 \(room.windows.count) · 家具 \(room.objects.count)")
                        .font(.subheadline.monospacedDigit())
                }
                switch scanner.phase {
                case .ready:
                    Button("开始结构化扫描") { scanner.start() }.buttonStyle(.borderedProminent).tint(.mint)
                case .scanning:
                    Button("结束并识别") { scanner.finish() }.buttonStyle(.borderedProminent).tint(.mint)
                case .processing, .saving:
                    ProgressView(scanner.phase == .processing ? "识别中…" : "保存中…")
                case .processed:
                    if let item = scanner.record {
                        ShareLink(item: item.model) { Label("导出 USDZ", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent).tint(.mint)
                        Button("返回房间库") { dismiss() }
                    } else {
                        Button("保存房间") { scanner.save() }.buttonStyle(.borderedProminent).tint(.mint)
                    }
                }
            } else {
                ContentUnavailableView("设备不支持 RoomPlan", systemImage: "sensor.tag.radiowaves.forward")
            }
        }.padding(16).navigationTitle("房间结构扫描").navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if scanner.phase == .scanning || scanner.phase == .processing || (scanner.result != nil && scanner.record == nil) {
                            confirmExit = true
                        } else { dismiss() }
                    }.disabled(scanner.phase == .saving)
                }
            }
            .confirmationDialog("退出并放弃未保存的房间？", isPresented: $confirmExit, titleVisibility: .visible) {
                Button("确认退出", role: .destructive) { dismiss() }
                Button("继续", role: .cancel) {}
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && scanner.phase == .scanning { scanner.finish() }
            }
            .onDisappear { scanner.cancel() }
            .alert("房间扫描", isPresented: Binding(get: { scanner.message != nil }, set: { if !$0 { scanner.message = nil } })) {
                Button("确定") { scanner.message = nil }
            } message: { Text(scanner.message ?? "") }
    }
}

struct RoomLibraryPage: View {
    @ObservedObject var meshScanner: Scanner
    @State private var records: [RoomRecord] = []
    @State private var error: String?
    @State private var pending: RoomRecord?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        RoomCapturePage()
                    } label: {
                        Label("新建房间结构扫描", systemImage: "square.dashed.inset.filled")
                    }.disabled(meshScanner.hasDraft || meshScanner.saving || meshScanner.restoring)
                    if meshScanner.hasDraft {
                        Text("请先保存或放弃网格扫描，再启动房间扫描。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("识别墙、门、窗、开口与家具，生成参数化模型。并非建筑测绘图。")
                }
                Section("房间资产") {
                    if records.isEmpty { Text("暂无已保存房间").foregroundStyle(.secondary) }
                    ForEach(records) { item in
                        NavigationLink {
                            VStack(spacing: 16) {
                                RoomQuickLook(url: item.model)
                                Text("墙 \(item.walls) · 门 \(item.doors) · 窗 \(item.windows) · 开口 \(item.openings) · 物体 \(item.objects)")
                                    .font(.caption)
                                HStack {
                                    ShareLink(item: item.model) { Label("USDZ", systemImage: "square.and.arrow.up") }
                                    ShareLink(item: item.json) { Label("结构 JSON", systemImage: "square.and.arrow.up") }
                                }.buttonStyle(.borderedProminent).tint(.mint)
                            }.padding().navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).font(.headline)
                                Text("\(item.walls) 面墙 · \(item.objects) 个物体").font(.caption).foregroundStyle(.secondary)
                            }
                        }.swipeActions {
                            Button("删除", role: .destructive) { pending = item }
                        }
                    }
                }
            }.navigationTitle("房间库")
                .onAppear { records = RoomStore.records() }
                .confirmationDialog("删除这个房间模型？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
                    Button("确认删除", role: .destructive) {
                        if let item = pending {
                            do { try FileManager.default.removeItem(at: item.folder); records = RoomStore.records() }
                            catch { self.error = error.localizedDescription }
                        }
                        pending = nil
                    }
                }
                .alert("操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("确定") { error = nil }
                } message: { Text(error ?? "") }
        }
    }
}

struct RoomQuickLook: UIViewControllerRepresentable {
    let url: URL
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController(); controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
}
