import SwiftUI
import simd

struct MeshEditorPage: View {
    let original: MeshData
    let record: ScanRecord
    @Environment(\.dismiss) private var dismiss
    @State private var low = [Double](repeating: 0, count: 3)
    @State private var high = [Double](repeating: 1, count: 3)
    @State private var axis = 0
    @State private var bounds: MeshCropBox?
    @State private var result: MeshData?
    @State private var previewID = UUID()
    @State private var busy = false
    @State private var saving = false
    @State private var message: String?
    @State private var saved = false

    private let axes = ["X 横向","Y 高度","Z 纵深"]
    private var box: MeshCropBox? {
        guard let bounds else { return nil }
        let d = bounds.upper-bounds.lower
        return MeshCropBox(lower: bounds.lower+d*SIMD3<Float>(Float(low[0]),Float(low[1]),Float(low[2])),
                           upper: bounds.lower+d*SIMD3<Float>(Float(high[0]),Float(high[1]),Float(high[2])))
    }
    private func invalidate() { if result != nil { result = nil; previewID = UUID() } }
    private func reset() {
        low = [0,0,0]; high = [1,1,1]; invalidate()
    }
    private func preview() {
        guard let box, !busy, !saving else { return }
        busy = true
        let source = original
        Task {
            defer { busy = false }
            do {
                let cropped = try await Task.detached(priority: .userInitiated) { try box.clip(source) }.value
                result = cropped; previewID = UUID()
            } catch { message = error.localizedDescription }
        }
    }
    private func saveCopy() {
        guard let result, !saving, !busy else { return }
        saving = true
        let mode: ScanMode = record.mode == .room ? .room : .object
        let title = String(record.name.prefix(70)) + " · 裁剪"
        Task {
            defer { saving = false }
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try ScanStore.save(result, mode: mode, name: title)
                }.value
                saved = true
            } catch { message = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Preview3D(mesh: result ?? original, wire: false)
                .id(previewID).clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topLeading) {
                    Text(result == nil ? "原模型" : "裁剪预览")
                        .font(.caption.bold()).padding(8)
                        .background(.ultraThinMaterial, in: Capsule()).padding(10)
                }
                .frame(minHeight: 180)
            if let result {
                Text("\(original.triangles.formatted()) → \(result.triangles.formatted()) 三角面")
                    .font(.caption.monospacedDigit()).foregroundStyle(.mint)
            } else {
                Text("设置保留范围后，点击计算预览。原始模型不会修改。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let bounds {
                Picker("裁剪轴", selection: $axis) {
                    ForEach(0..<3, id: \.self) { i in Text(axes[i]).tag(i) }
                }.pickerStyle(.segmented)
                let span = bounds.upper[axis]-bounds.lower[axis]
                if span > 0.00001 {
                    HStack {
                        Text("下限").font(.caption)
                        Slider(value: Binding(get: { low[axis] }, set: {
                            low[axis] = min($0, high[axis]); invalidate()
                        }), in: 0...1)
                        Text(String(format: "%.2f m", bounds.lower[axis]+span*Float(low[axis])))
                            .font(.caption.monospacedDigit()).frame(width: 76, alignment: .trailing)
                    }
                    HStack {
                        Text("上限").font(.caption)
                        Slider(value: Binding(get: { high[axis] }, set: {
                            high[axis] = max($0, low[axis]); invalidate()
                        }), in: 0...1)
                        Text(String(format: "%.2f m", bounds.lower[axis]+span*Float(high[axis])))
                            .font(.caption.monospacedDigit()).frame(width: 76, alignment: .trailing)
                    }
                } else { Text("此轴无明显厚度，无需调整。").font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button("重置范围") { reset() }.buttonStyle(.bordered)
                    Button("计算预览") { preview() }.buttonStyle(.borderedProminent).tint(.mint)
                }
            } else { ProgressView("读取模型范围…") }
            Text("按世界坐标裁剪实际三角面；切口不自动封闭。")
                .font(.caption2).foregroundStyle(.secondary)
            if busy || saving {
                ProgressView(saving ? "保存副本…" : "计算裁剪…")
            } else {
                Button { saveCopy() } label: {
                    Label("另存为新模型", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(.mint).disabled(result == nil)
            }
        }.padding(16).navigationTitle("模型裁剪").navigationBarTitleDisplayMode(.inline)
            .disabled(busy || saving).navigationBarBackButtonHidden(busy || saving)
            .task {
                let source = original
                bounds = await Task.detached(priority: .userInitiated) { MeshCropBox.bounds(of: source) }.value
                if bounds == nil { message = "无法读取模型范围。" }
            }
            .alert("裁剪失败", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("确定", role: .cancel) { message = nil }
            } message: { Text(message ?? "") }
            .alert("副本已保存", isPresented: $saved) {
                Button("返回") { dismiss() }
            } message: { Text("可在模型库查看新模型，原模型保持不变。") }
    }
}
