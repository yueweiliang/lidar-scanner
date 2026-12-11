import Foundation

/// Single-layer USDZ package: uncompressed ZIP, 64-byte aligned root layer.
/// The USDA mesh uses meters, Y-up, explicit triangles, and optional displayColor.
/// No third-party dependencies. Cut boundaries and texture limitations are retained.
enum USDZExporter {
    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private static func crc(_ data: Data, state: UInt32) -> UInt32 {
        var c = state
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 255)] ^ (c >> 8) }
        return c
    }
    private static func put16(_ x: UInt16, _ d: inout Data) {
        var v = x.littleEndian
        withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
    }
    private static func put32(_ x: UInt32, _ d: inout Data) {
        var v = x.littleEndian
        withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
    }
    private static func create(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try FileHandle(forWritingTo: url)
    }
    static func write(_ mesh: MeshData, to url: URL) throws {
        guard mesh.isValid else { throw CocoaError(.fileWriteUnknown) }
        let folder = url.deletingLastPathComponent()
        let layer = folder.appendingPathComponent(".usd-" + UUID().uuidString + ".usda")
        let temp = folder.appendingPathComponent(".usd-" + UUID().uuidString + ".usdz")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: layer); try? fm.removeItem(at: temp) }
        let f = try create(layer)
        defer { try? f.close() }
        var buffer = Data()
        var checksum: UInt32 = 0xffffffff
        var length: UInt64 = 0
        func flush() throws {
            try Task.checkCancellation()
            guard !buffer.isEmpty else { return }
            checksum = crc(buffer,state:checksum)
            length += UInt64(buffer.count)
            guard length < 1_500_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
            try f.write(contentsOf: buffer); buffer.removeAll(keepingCapacity:true)
        }
        func emit(_ string: String) throws {
            buffer.append(contentsOf:string.utf8)
            if buffer.count >= 262144 { try flush() }
        }
        try emit("#usda 1.0\n(\n defaultPrim = \"Scan\"\n metersPerUnit = 1\n upAxis = \"Y\"\n)\ndef Xform \"Scan\" {\n def Mesh \"Mesh\" {\n uniform token subdivisionScheme = \"none\"\n uniform bool doubleSided = true\n point3f[] points = [\n")
        for i in 0..<mesh.count {
            if i % 4096 == 0 { try Task.checkCancellation() }
            let p = mesh.point(i)
            try emit("\(i == 0 ? "" : ",")(\(p.x),\(p.y),\(p.z))\n")
        }
        try emit("]\n int[] faceVertexCounts = [")
        for i in 0..<mesh.triangles { try emit(i == 0 ? "3" : ",3") }
        try emit("]\n int[] faceVertexIndices = [")
        for (i,index) in mesh.faces.enumerated() { try emit("\(i == 0 ? "" : ",")\(index)") }
        try emit("]\n color3f[] primvars:displayColor = [")
        if mesh.colors != nil {
            // Camera RGB is sRGB encoded; USD displayColor is scene-linear.
            func linear(_ b: UInt8) -> Float {
                let x = Float(b)/255
                return x <= 0.04045 ? x/12.92 : pow((x+0.055)/1.055,2.4)
            }
            for i in 0..<mesh.count {
                let c = mesh.color(at:i)
                try emit("\(i == 0 ? "" : ",")(\(linear(c[0])),\(linear(c[1])),\(linear(c[2])))")
            }
            try emit("] ( interpolation = \"vertex\" )\n")
        } else { try emit("(0.2,0.55,0.6)] ( interpolation = \"constant\" )\n") }
        try emit(" }\n}\n")
        try flush(); try f.synchronize(); try f.close()
        let size = UInt32(length), crc32 = checksum ^ 0xffffffff
        let name = Data("model.usda".utf8)
        var padding = (64 - (30+name.count)%64)%64
        if padding > 0 && padding < 4 { padding += 64 }
        var local = Data()
        put32(0x04034b50,&local); put16(20,&local)
        put16(0,&local); put16(0,&local); put16(0,&local); put16(33,&local)
        put32(crc32,&local); put32(size,&local); put32(size,&local)
        put16(UInt16(name.count),&local); put16(UInt16(padding),&local)
        local.append(name)
        if padding > 0 {
            put16(0x1986,&local); put16(UInt16(padding-4),&local)
            local.append(Data(repeating:0,count:padding-4))
        }
        guard local.count % 64 == 0 else { throw CocoaError(.fileWriteUnknown) }
        let out = try create(temp)
        defer { try? out.close() }
        try out.write(contentsOf:local)
        let source = try FileHandle(forReadingFrom:layer)
        defer { try? source.close() }
        while let data = try source.read(upToCount:262144), !data.isEmpty {
            try Task.checkCancellation(); try out.write(contentsOf:data)
        }
        let centralOffset = UInt32(local.count)+size
        var central = Data()
        put32(0x02014b50,&central); put16(20,&central); put16(20,&central)
        put16(0,&central); put16(0,&central); put16(0,&central); put16(33,&central)
        put32(crc32,&central); put32(size,&central); put32(size,&central)
        put16(UInt16(name.count),&central); put16(0,&central); put16(0,&central)
        put16(0,&central); put16(0,&central); put32(0,&central); put32(0,&central)
        central.append(name)
        try out.write(contentsOf:central)
        var end = Data()
        put32(0x06054b50,&end); put16(0,&end); put16(0,&end)
        put16(1,&end); put16(1,&end)
        put32(UInt32(central.count),&end); put32(centralOffset,&end); put16(0,&end)
        try out.write(contentsOf:end); try out.synchronize(); try out.close()
        if fm.fileExists(atPath:url.path) { _ = try fm.replaceItemAt(url,withItemAt:temp) }
        else { try fm.moveItem(at:temp,to:url) }
    }
}
