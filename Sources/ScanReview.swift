import SwiftUI

struct ScanReview: View {
    @ObservedObject var scanner: Scanner
    let draft: ScanDraft
    @Environment(\.dismiss) private var dismiss
    @State private var cropped: Bool
    @State private var radius: Float
    @State private var result: MeshData?
    @State private var coverage = 0
    @State private var previewError: String?
    @State private var savingError: String?
    @State private var request = UUID()
    @State private var editing = false

    init(scanner: Scanner, draft: ScanDraft) {
        self.scanner = scanner
        self.draft = draft
        _cropped = State(initialValue: draft.info.center != nil)
        _radius = State(initialValue: draft.info.radius)
    }

    private func recalculate() {
        result = nil
        previewError = nil
        request = UUID()
    }

    private func prepare() async {
        let token = request
        let source = draft, crop = cropped, r = radius
        let job = Task.detached(priority: .userInitiated) { () -> (MeshData, Int) in
            let model = try source.preview(cropped: crop, radius: r)
            return (model, Int(model.colorCoverage * 100))
        }
        do {
            let (model, percent) = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            guard !Task.isCancelled, request == token else { return }
            result = model
            coverage = percent
        } catch {
            guard !Task.isCancelled, request == token else { return }
            previewError = error.localizedDescription
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let result {
                    Preview3D(mesh: result, wire: false).id(request)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    Text("\(result.count.formatted()) 顶点 · \(result.triangles.formatted()) 面 · 颜色覆盖 \(coverage)%")
                        .font(.caption.monospacedDigit())
                } else if let previewError {
                    ContentUnavailableView("无法生成预览", systemImage: "viewfinder", description: Text(previewError))
                } else {
                    ProgressView("正在整理网格…").frame(maxHeight: .infinity)
                }
                if draft.info.center != nil {
                    Toggle("仅保留球形范围内的完整三角面", isOn: $cropped)
                        .font(.subheadline).onChange(of: cropped) { _, _ in recalculate() }
                    if cropped {
                        HStack {
                            Text("半径")
                            Slider(value: $radius, in: 0.15...2.0, step: 0.01, onEditingChanged: { editing = $0 })
                                .onChange(of: radius) { _, _ in recalculate() }
                            Text(String(format: "%.2f m", radius)).monospacedDigit()
                        }.font(.subheadline)
                    }
                }
                Text(cropped ? "检查有无缺口或多余背景，可调整半径后再保存。" : "当前将保存全部网格，包括周围环境。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    guard let result else { return }
                    scanner.saveReviewed(result, as: cropped ? .object : .room) { message in
                        if let message { savingError = message } else { dismiss() }
                    }
                } label: {
                    HStack {
                        if scanner.saving { ProgressView() }
                        Text(scanner.saving ? "保存中…" : "保存当前预览")
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(result == nil || editing)
            }.padding().navigationTitle("保存前预览").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("返回") { dismiss() }.disabled(scanner.saving)
                    }
                }
                .disabled(scanner.saving)
                .interactiveDismissDisabled(scanner.saving)
                .task(id: request) {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    await prepare()
                }
                .alert("未能保存", isPresented: Binding(get: { savingError != nil }, set: { if !$0 { savingError = nil } })) {
                    Button("确定") { savingError = nil }
                } message: { Text(savingError ?? "") }
        }
    }
}
