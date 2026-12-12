import SwiftUI

struct ScanReview: View {
    @ObservedObject var scanner: Scanner
    let draft: ScanDraft
    var body: some View {
        ReviewPanel(draft: draft, copy: false, saving: scanner.saving) { mesh, kind, done in
            scanner.saveReviewed(mesh, as: kind, completion: done)
        }
    }
}

struct SavedObjectReview: View {
    let original: MeshData
    let record: ScanRecord
    @State private var saving = false
    var body: some View {
        let info = ScanDraft.Info(version: 1, id: record.id, mode: .object, center: nil,
                                  radius: 0.75, date: record.date)
        let draft = ScanDraft(info: info, chunks: [original])
        ReviewPanel(draft: draft, copy: true, saving: saving) { mesh, _, done in
            guard !saving else { return }
            saving = true
            let name = String(record.name.prefix(70)) + " · 提取"
            Task {
                defer { saving = false }
                do {
                    _ = try await Task.detached(priority: .userInitiated) {
                        try ScanStore.save(mesh, mode: .object, name: name)
                    }.value
                    done(nil)
                } catch { done(error.localizedDescription) }
            }
        }
    }
}

private struct ReviewPanel: View {
    enum Mode: String, CaseIterable, Identifiable {
        case full = "全部", radius = "半径裁剪", object = "自动提取"
        var id: String { rawValue }
    }
    struct Preview {
        let mesh: MeshData
        let coverage: Int
        let report: String
    }
    typealias Save = (MeshData, ScanMode, @escaping (String?) -> Void) -> Void
    let draft: ScanDraft
    let copy: Bool
    let saving: Bool
    let save: Save
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var seed: SIMD3<Float>?
    @State private var radius: Float
    @State private var removeSupport = true
    @State private var selectingDesk = false
    @State private var desk: Float?
    @State private var deskHint = ""
    @State private var gap: Float = 0.004
    @State private var result: Preview?
    @State private var previewError: String?
    @State private var savingError: String?
    @State private var saved = false
    @State private var request = UUID()
    @State private var editing = false

    init(draft: ScanDraft, copy: Bool, saving: Bool, save: @escaping Save) {
        self.draft = draft
        self.copy = copy
        self.saving = saving
        self.save = save
        _mode = State(initialValue: draft.info.center == nil ? .full : .object)
        _seed = State(initialValue: draft.info.center)
        _radius = State(initialValue: draft.info.radius)
    }

    private var canPick: Bool { draft.info.mode == .object && mode == .full }

    private func recalculate() {
        result = nil
        previewError = nil
        request = UUID()
    }

    private func pick(_ point: SIMD3<Float>) {
        guard canPick, !saving else { return }
        if selectingDesk, let seed {
            guard seed.y - point.y >= 0.015 else {
                deskHint = "请点更低处的空白桌面，或取消后重选物体。"
                return
            }
            desk = point.y
            removeSupport = true
            selectingDesk = false
        } else {
            desk = nil
            seed = point
        }
        mode = .object
        recalculate()
    }

    private func prepare() async {
        let token = request
        let source = draft, selection = mode, r = radius, center = seed
        let support = removeSupport, tolerance = gap, existing = copy, manualTable = desk
        let job = Task.detached(priority: .userInitiated) { () -> Preview in
            let model: MeshData
            var report = ""
            if selection == .full {
                if existing, let original = source.chunks.first { model = original }
                else { model = try source.preview(cropped: false, radius: r) }
            } else {
                guard let center else { throw ObjectExtraction.Failure.noSurface }
                let crop = try source.merged(center: center, radius: r).sanitized()
                guard crop.triangles > 0 else { throw ScanDraft.Failure.empty }
                try Task.checkCancellation()
                if selection == .object {
                    let isolated = try ObjectExtraction.extract(crop, seed: center, radius: r,
                                                               removeSupport: support, gap: tolerance,
                                                               context: source.chunks, manualTable: manualTable)
                    model = isolated.mesh
                    if support {
                        if manualTable != nil { report = "已按所选桌面切除" }
                        else { report = isolated.supportHeight != nil ? "已切除水平支撑面" : "未识别到可靠支撑面" }
                    } else { report = "未切除支撑面" }
                    report += " · 移除 \(isolated.removedFaces.formatted()) 个不相连的面"
                } else {
                    model = crop
                    report = "保留球内完整三角面，可能包含背景。"
                }
            }
            try Task.checkCancellation()
            return Preview(mesh: model, coverage: Int(model.colorCoverage * 100), report: report)
        }
        do {
            let preview = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            guard !Task.isCancelled, request == token else { return }
            result = preview
        } catch {
            guard !Task.isCancelled, request == token else { return }
            previewError = error.localizedDescription
        }
    }

    @ViewBuilder private var canvas: some View {
        if let result {
            Preview3D(mesh: result.mesh, wire: false, onPick: canPick ? pick : nil)
                .id(request).clipShape(RoundedRectangle(cornerRadius: 16))
            Text("\(result.mesh.count.formatted()) 顶点 · \(result.mesh.triangles.formatted()) 面 · 颜色覆盖 \(result.coverage)%")
                .font(.caption.monospacedDigit())
        } else if let previewError {
            VStack(spacing: 8) {
                Image(systemName: "viewfinder").font(.largeTitle)
                Text(previewError).font(.callout).multilineTextAlignment(.center)
                if mode != .full {
                    Button("返回全部网格") { mode = .full; recalculate() }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("正在整理网格…").frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private var options: some View {
        if draft.info.mode == .object {
            if seed != nil && !selectingDesk {
                Picker("保留范围", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).onChange(of: mode) { _, _ in recalculate() }
            }
            if canPick {
                if selectingDesk {
                    Label(deskHint, systemImage: "hand.tap")
                        .font(.footnote).foregroundStyle(.yellow)
                    Button("取消选桌面") { selectingDesk = false; mode = .object; recalculate() }
                } else {
                    Label("旋转模型，轻点物体侧面即可提取。", systemImage: "hand.tap")
                        .font(.footnote).foregroundStyle(.mint)
                }
            } else {
                HStack {
                    Text("半径")
                    Slider(value: $radius, in: 0.15...2.0, step: 0.01, onEditingChanged: { editing = $0 })
                        .onChange(of: radius) { _, _ in recalculate() }
                    Text(String(format: "%.2f m", radius)).monospacedDigit()
                }.font(.subheadline)
                if mode == .object {
                    HStack {
                        Toggle("去掉桌面", isOn: $removeSupport)
                            .onChange(of: removeSupport) { _, _ in recalculate() }
                        Button(desk == nil ? "手动点桌面" : "重选桌面") {
                            selectingDesk = true
                            deskHint = "点物体旁的空白桌面，保留上方网格。"
                            mode = .full
                            recalculate()
                        }.buttonStyle(.bordered)
                        if desk != nil {
                            Button("自动") { desk = nil; removeSupport = true; recalculate() }
                        }
                    }.font(.subheadline)
                    HStack {
                        Text("跨越缝隙").font(.subheadline)
                        Picker("缝隙", selection: $gap) {
                            Text("关闭").tag(Float(0))
                            Text("4 mm").tag(Float(0.004))
                            Text("12 mm").tag(Float(0.012))
                        }.pickerStyle(.segmented).onChange(of: gap) { _, _ in recalculate() }
                    }
                }
                if let result {
                    Text(result.report).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var commit: some View {
        Button {
            guard let result, !saving, !selectingDesk else { return }
            save(result.mesh, mode == .full ? .room : .object) { message in
                if let message { savingError = message }
                else if copy { saved = true }
                else { dismiss() }
            }
        } label: {
            HStack {
                if saving { ProgressView() }
                Text(saving ? "保存中…" : (copy ? "另存为新模型" : (mode == .full ? "保存全部网格" : "仅保存当前预览")))
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(result == nil || editing || (copy && mode == .full))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                canvas
                options
                if mode == .object {
                    Text("误删时切换到半径裁剪，或在“全部”中重新点选。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !selectingDesk { commit }
            }.padding().navigationTitle(copy ? "提取物体" : "保存前预览").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("返回") { dismiss() }.disabled(saving)
                    }
                }
                .disabled(saving)
                .interactiveDismissDisabled(saving)
                .task(id: request) {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    await prepare()
                }
                .alert("未能保存", isPresented: Binding(get: { savingError != nil }, set: { if !$0 { savingError = nil } })) {
                    Button("确定") { savingError = nil }
                } message: { Text(savingError ?? "") }
                .alert("已另存到模型库", isPresented: $saved) {
                    Button("返回") { dismiss() }
                } message: { Text("原始模型已保留。") }
        }
    }
}
