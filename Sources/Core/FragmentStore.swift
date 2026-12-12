import Foundation
import Darwin

/// Append-only MP4. A committed offset is recorded before any source is removed.
/// A failed append is rolled back. This is deliberately not byte-concatenation.
final class FragmentStore {
    private let output: FileHandle
    private var sequence: UInt32 = 0
    private var signature: Data?
    private var timescales: [UInt32: UInt32] = [:]
    private var inode: UInt64 = 0
    let url: URL
    init(url: URL) throws {
        self.url = url
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw Failure.message("无法创建成品：" + String(cString: strerror(errno))) }
        output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.message("无法读取成品文件信息") }
        inode = UInt64(info.st_ino)
    }

    func discardIfEmpty() {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == inode,
              (attributes[.size] as? NSNumber)?.uint64Value == 0 else { return }
        try? FileManager.default.removeItem(at: url)
    }
    enum Failure: Error, CustomStringConvertible {
        case message(String)
        var description: String { switch self { case .message(let text): return text } }
    }
    struct Box { let start: Int; let size: Int; let header: Int; let type: String }
    static func boxes(_ d: Data, _ start: Int = 0, _ end: Int? = nil) throws -> [Box] {
        let end = end ?? d.count
        var pos = start, result: [Box] = []
        while pos < end {
            guard end - pos >= 8 else { throw Failure.message("MP4 尾部不完整") }
            guard u32(d,pos) != 1 || end-pos >= 16 else { throw Failure.message("MP4 扩展头不完整") }
            let n = u32(d, pos)
            let size = n == 1 ? Int(u64(d, pos + 8)) : (n == 0 ? end - pos : Int(n))
            guard size >= (n == 1 ? 16 : 8), size <= end - pos else { throw Failure.message("MP4 分片不完整") }
            result.append(Box(start: pos, size: size, header: n == 1 ? 16 : 8,
                              type: String(data: d[pos+4..<pos+8], encoding: .ascii) ?? ""))
            pos += size
        }
        return result
    }
    static func u32(_ d: Data, _ p: Int) -> UInt32 { d[p..<p+4].reduce(0) { ($0 << 8) | UInt32($1) } }
    static func u64(_ d: Data, _ p: Int) -> UInt64 { d[p..<p+8].reduce(0) { ($0 << 8) | UInt64($1) } }
    static func put(_ d: inout Data, _ p: Int, _ n: UInt64, _ bytes: Int) {
        for i in 0..<bytes { d[p+i] = UInt8(truncatingIfNeeded: n >> ((bytes-1-i)*8)) }
    }
    func append(_ source: URL, at seconds: Double) throws -> UInt64 {
        guard (try FileManager.default.attributesOfItem(atPath:url.path)[.systemFileNumber] as? NSNumber)?.uint64Value == inode else { throw Failure.message("成品文件被移动或替换，素材已保留") }
        // A segment is bounded to one minute. No whole-session allocations.
        var data = try Data(contentsOf: source)
        let top = try Self.boxes(data)
        guard let moov = top.first(where: { $0.type == "moov" }),
              top.contains(where: { $0.type == "moof" }) else { throw Failure.message("缺少 MP4 分片") }
        var current = Data()
        for trak in try Self.boxes(data, moov.start+moov.header, moov.start+moov.size) where trak.type == "trak" {
            let children = try Self.boxes(data, trak.start+8, trak.start+trak.size)
            guard let tk = children.first(where: { $0.type == "tkhd" }),
                  let md = children.first(where: { $0.type == "mdia" }) else { throw Failure.message("轨道信息不完整") }
            let id = Self.u32(data, tk.start + (data[tk.start+8] == 1 ? 28 : 20))
            let mc = try Self.boxes(data, md.start+8, md.start+md.size)
            guard let h = mc.first(where: { $0.type == "mdhd" }), let m = mc.first(where: { $0.type == "minf" }) else { throw Failure.message("轨道时间轴不完整") }
            let scale = Self.u32(data, h.start + (data[h.start+8] == 1 ? 28 : 20))
            timescales[id] = scale
            let minf = try Self.boxes(data, m.start+8, m.start+m.size)
            guard let table = minf.first(where: { $0.type == "stbl" }) else { throw Failure.message("缺少编码参数") }
            let stbl = try Self.boxes(data, table.start+8, table.start+table.size)
            guard let desc = stbl.first(where: { $0.type == "stsd" }) else { throw Failure.message("缺少编码描述") }
            // Bitrate boxes vary with segment content/length. Compare decoder
            // configuration, not those per-segment statistics.
            let entry = desc.start+16
            guard entry+36 <= desc.start+desc.size else { throw Failure.message("编码描述不完整") }
            current.append(data[entry+4..<entry+8])
            let kind = String(data:data[entry+4..<entry+8],encoding:.ascii)
            let configs = try Self.boxes(data,entry+(kind == "avc1" ? 86 : 36),desc.start+desc.size)
            for config in configs where config.type == "avcC" {
                current.append(data[config.start..<config.start+config.size])
            }
            if kind == "mp4a" { current.append(data[entry+24..<entry+36]) }

        }
        if let signature, signature != current { throw Failure.message("分段编码参数变化，原始素材已保留") }
        let previous = try output.offset()
        let oldSequence = sequence
        do {
            if signature == nil {
                for box in top where box.type == "ftyp" || box.type == "moov" { try output.write(contentsOf: data[box.start..<box.start+box.size]) }
            }
            for box in top where box.type == "moof" {
                for child in try Self.boxes(data, box.start+8, box.start+box.size) {
                    if child.type == "mfhd" { sequence += 1; Self.put(&data, child.start+12, UInt64(sequence), 4) }
                    if child.type == "traf" {
                        let fields = try Self.boxes(data, child.start+8, child.start+child.size)
                        guard let th = fields.first(where: { $0.type == "tfhd" }),
                              let td = fields.first(where: { $0.type == "tfdt" }),
                              let scale = timescales[Self.u32(data, th.start+12)] else { throw Failure.message("分片时间轴不完整") }
                        let p = td.start+12, bytes = data[td.start+8] == 1 ? 8 : 4
                        let old = bytes == 8 ? Self.u64(data,p) : UInt64(Self.u32(data,p))
                        let value = old + UInt64((seconds * Double(scale)).rounded())
                        guard bytes == 8 || value <= UInt32.max else { throw Failure.message("分片时间戳超出范围") }
                        Self.put(&data,p,value,bytes)
                    }
                }
            }
            for box in top where box.type == "moof" || box.type == "mdat" { try output.write(contentsOf: data[box.start..<box.start+box.size]) }
            try output.synchronize()
            signature = current
            return try output.offset()
        } catch { try? output.truncate(atOffset: previous); try? output.seek(toOffset: previous); sequence = oldSequence; throw error }
    }
}
