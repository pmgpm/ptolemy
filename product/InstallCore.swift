// SPDX-License-Identifier: GPL-2.0-or-later

import CryptoKit
import Darwin
import DiskArbitration
import Foundation
import IOKit

struct InstallError: Error, CustomStringConvertible, LocalizedError {
    let description: String
    var errorDescription: String? { description }
    init(_ message: String) { description = message }
}
func check(_ value: Bool, _ message: String) throws { if !value { throw InstallError(message) } }
func plist(_ data: Data) throws -> [String: Any] {
    guard let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw InstallError("Invalid property list")
    }
    return p
}
func plistData(_ value: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
}
func regular(_ url: URL) throws {
    var s = stat()
    try check(
        lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG, "Expected a regular file: \(url.lastPathComponent)")
}
func directory(_ url: URL) throws {
    var s = stat()
    try check(
        lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR, "Expected a directory, not a link: \(url.path)")
}
func checkedChild(_ root: URL, _ relative: String) throws -> URL {
    let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
    try check(
        !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") },
        "Unsafe relative path")
    return root.appendingPathComponent(relative)
}
func sha1(_ data: Data) -> String { Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() }
/// This run's log is session.log; the previous run's stays as session-previous.log, older ones are removed.
func openSessionLog(_ folder: URL) throws -> (URL, FileHandle) {
    let fm = FileManager.default
    let log = folder.appendingPathComponent("session.log")
    for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
    where name.hasPrefix("session-") && name.hasSuffix(".log") {
        try? fm.removeItem(at: folder.appendingPathComponent(name))
    }
    try? fm.moveItem(at: log, to: folder.appendingPathComponent("session-previous.log"))
    fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
    return (log, try FileHandle(forWritingTo: log))
}
func command(_ path: String, _ arguments: [String]) throws -> Data {
    let p = Process()
    let out = Pipe()
    let err = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = out
    p.standardError = err
    // Drain both pipes concurrently: hdiutil can fill stderr while stdout is read.
    let group = DispatchGroup()
    let lock = NSLock()
    var errorData = Data()
    group.enter()
    DispatchQueue.global().async {
        let bytes = err.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        errorData = bytes
        lock.unlock()
        group.leave()
    }
    do { try p.run() } catch {
        err.fileHandleForWriting.closeFile()
        group.wait()
        throw error
    }
    out.fileHandleForWriting.closeFile()
    err.fileHandleForWriting.closeFile()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    group.wait()
    try check(
        p.terminationReason == .exit && p.terminationStatus == 0,
        "\(URL(fileURLWithPath: path).lastPathComponent): \(String(decoding: errorData.prefix(8192), as: UTF8.self))")
    return data
}
final class ProductLock {
    private var fd: Int32 = -1
    init(_ folder: URL) throws {
        fd = open(folder.appendingPathComponent("session.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw InstallError("Cannot lock this installation") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            fd = -1
            throw InstallError("This installation is already in use")
        }
    }
    deinit { if fd >= 0 { close(fd) } }
}
struct InstallerIdentity: Codable {
    var version: String
    var build: String
    /// Mac OS X Server: the build its ServerVersion.plist names (10.1 Server: 5K10), nil for the client. The system
    /// beneath is the client's of the same version (SystemVersion.plist: 10.1, 5G64), so the machine, its drivers and
    /// its limits follow `system`; only the names differ. Absent in older installation.json files.
    var server: String? = nil
    var system: String {  // the machine's name for the system: words and look follow it
        version.hasPrefix("10.5")
            ? "Leopard"
            : version.hasPrefix("10.3") ? "Panther" : version.hasPrefix("10.2") ? "Jaguar"
            : version.hasPrefix("10.1") ? "Puma" : version.hasPrefix("10.0") ? "Cheetah" : classic ? "Mac OS 9" : "Tiger"
    }
    /// Mac OS X 10.0 and 10.1 (owner, 7.12: supported, not tuned in detail): the 7400, the mouse, GMAC, no Tools.
    var early: Bool { ["Cheetah", "Puma"].contains(system) }
    var classic: Bool { version.hasPrefix("9") }  // Mac OS 9 (os9Installer): no Mac OS X volume, kernel or Tools
    var tools: Bool { !classic }  // Jaguar and Panther get their own build of Ptolemy Tools (ProductResources.medium)
    var shownBuild: String { server ?? build }  // the build the window shows: the Server's own for Mac OS X Server
    var machineName: String { server == nil ? system : system + " Server" }  // the name a new machine gets
}
/// A Mac OS 9 install CD image, read raw: macOS 10.15 and later mount no HFS Standard volume. An Apple partition map
/// (or none) and an HFS Standard volume whose Finder info names a blessed System Folder. Mac OS X discs are HFS Plus,
/// often inside an HFS wrapper (Jaguar's and Panther's CDs): a wrapper names its embedded volume ("H+"), so it is not one.
/// The version is "9", the build the volume's name. Raw images only (.iso, .cdr, .img, .toast), not compressed .dmg.
func os9Installer(_ url: URL) throws -> InstallerIdentity {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    /// n bytes of the CD image at byte `at`.
    func block(_ at: UInt64, _ n: Int) throws -> [UInt8] {
        try file.seek(toOffset: at)
        let d = try file.read(upToCount: n) ?? Data()
        try check(d.count == n, "Not a Mac OS 9 CD image")
        return [UInt8](d)
    }
    func be(_ b: [UInt8], _ at: Int) -> UInt64 { b[at..<at + 4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
    var starts: [UInt64] = [0]
    if try block(0, 2) == [0x45, 0x52] {  // "ER": the partitions whose type is Apple_HFS
        starts = []
        for i in 1..<64 {
            let e = try block(UInt64(512 * i), 512)
            guard e[0] == 0x50 && e[1] == 0x4d else { break }  // "PM"
            if String(decoding: e[48..<80].prefix { $0 != 0 }, as: UTF8.self) == "Apple_HFS" { starts.append(be(e, 8) * 512) }
        }
    }
    for start in starts {
        let mdb = try block(start + 1024, 162)
        guard mdb[0] == 0x42 && mdb[1] == 0x44 && be(mdb, 92) != 0 && !(mdb[124] == 0x48 && mdb[125] == 0x2b) else {
            continue
        }  // "BD", drFndrInfo[0]; drEmbedSigWord "H+": a wrapper
        let name = String(decoding: mdb[37..<37 + min(Int(mdb[36]), 27)], as: UTF8.self)
        return InstallerIdentity(version: "9", build: name)
    }
    throw InstallError("Not a Mac OS 9 CD image")
}
/// A file's resource fork on the user's Mac OS 9 CD (HFS Standard, read raw): catalog leaves, then the fork's three
/// extents. `want` picks the file by its catalog record: parent folder, the CD's blessed folder, name, type and creator.
/// Also returns the volume's boot blocks.
func os9CDFork(_ cd: URL, _ bad: String, _ want: (_ parent: Int, _ blessed: Int, _ name: [UInt8], _ typeCreator: [UInt8]) -> Bool)
    throws -> (fork: [UInt8], boot: [UInt8])
{
    let file = try FileHandle(forReadingFrom: cd)
    defer { try? file.close() }
    /// n bytes of the CD image at byte `at`; at most 64 MiB.
    func read(_ at: UInt64, _ n: Int) throws -> [UInt8] {
        try check(n >= 0 && n <= 64 << 20, bad)
        try file.seek(toOffset: at)
        let d = try file.read(upToCount: n) ?? Data()
        try check(d.count == n, bad)
        return [UInt8](d)
    }
    func u16(_ b: [UInt8], _ o: Int) throws -> Int {
        try check(o >= 0 && o + 2 <= b.count, bad)
        return Int(b[o]) << 8 | Int(b[o + 1])
    }
    func u32(_ b: [UInt8], _ o: Int) throws -> Int {
        let hi = try u16(b, o), lo = try u16(b, o + 2)
        return hi << 16 | lo
    }
    var base: UInt64 = 0
    if try read(0, 2) == [0x45, 0x52] {
        for i in 1..<64 {
            let e = try read(UInt64(512 * i), 512)
            guard e[0] == 0x50 && e[1] == 0x4d else { break }
            if String(decoding: e[48..<80].prefix { $0 != 0 }, as: UTF8.self) == "Apple_HFS" {
                base = try UInt64(u32(e, 8)) * 512
                break
            }
        }
    }
    let mdb = try read(base + 1024, 162)
    try check(mdb[0] == 0x42 && mdb[1] == 0x44, bad)
    let blessed = try u32(mdb, 92)  // drFndrInfo[0]
    let unit = try UInt64(u32(mdb, 20)), start = try base + UInt64(u16(mdb, 28)) * 512
    /// A fork from the three extents of its catalog record, cut to its logical length.
    func fork(_ ext: [UInt8], _ length: Int) throws -> [UInt8] {
        var out = [UInt8]()
        for i in 0..<3 {
            let first = try u16(ext, 4 * i), count = try u16(ext, 4 * i + 2)
            if count > 0 { out += try read(start + UInt64(first) * unit, count * Int(unit)) }
        }
        try check(out.count >= length, bad)  // ponytail: no extents-overflow file; the forks read here have fit in three
        return Array(out.prefix(length))
    }
    let catalog = try fork(Array(mdb[150..<162]), u32(mdb, 146))
    var node = try u32(catalog, 24), seen = Set<Int>(), resources: [UInt8]? = nil
    while node != 0 && resources == nil {
        try check(seen.insert(node).inserted && (node + 1) * 512 <= catalog.count, bad)
        let b = Array(catalog[node * 512..<(node + 1) * 512])
        node = try u32(b, 0)
        let records = try u16(b, 10)
        for i in 0..<records {
            let at = try u16(b, 510 - 2 * i)
            guard at + 7 < 512 else { continue }
            let kl = Int(b[at]), d = at + 1 + kl + ((1 + kl) & 1)
            guard d + 98 <= 512, b[d] == 2 else { continue }
            let name = Array(b[at + 7..<min(at + 7 + Int(b[at + 6]), 512)])
            if try want(u32(b, at + 2), blessed, name, Array(b[d + 4..<d + 12])) {
                resources = try fork(Array(b[d + 86..<d + 98]), u32(b, d + 36))
                break
            }
        }
    }
    guard let r = resources else { throw InstallError(bad) }
    return (r, try read(base, 1024))
}
/// The resources of a resource fork: type, ID, attributes, data.
func os9Resources(_ r: [UInt8], _ bad: String) throws -> [(kind: String, id: Int, attributes: UInt8, data: Data)] {
    func u16(_ o: Int) throws -> Int {
        try check(o >= 0 && o + 2 <= r.count, bad)
        return Int(r[o]) << 8 | Int(r[o + 1])
    }
    func u32(_ o: Int) throws -> Int {
        let hi = try u16(o), lo = try u16(o + 2)
        return hi << 16 | lo
    }
    let data = try u32(0), map = try u32(4)
    let types = try map + u16(map + 24), typeCount = try u16(types)
    var out = [(kind: String, id: Int, attributes: UInt8, data: Data)]()
    for i in 0...typeCount {
        let t = types + 2 + 8 * i
        try check(t + 8 <= r.count, bad)
        let kind = String(decoding: r[t..<t + 4], as: UTF8.self)
        let refs = try types + u16(t + 6), refCount = try u16(t + 4)
        for j in 0...refCount {
            let e = refs + 12 * j
            let id = try Int(Int16(truncatingIfNeeded: u16(e))), word = try u32(e + 4)
            let at = data + (word & 0xffffff), length = try u32(at)
            try check(at + 4 + length <= r.count, bad)
            out.append((kind, id, UInt8(word >> 24), Data(r[at + 4..<at + 4 + length])))
        }
    }
    return out
}
/// A resource fork holding these resources (no names), laid out as the Resource Manager does.
func resourceFork(_ items: [(kind: String, id: Int, attributes: UInt8, data: Data)]) -> Data {
    func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }
    var kinds = [String]()
    for x in items where !kinds.contains(x.kind) { kinds.append(x.kind) }
    var data = [UInt8](), refs = [UInt8](), entries = [(kind: String, count: Int, at: Int)]()
    for k in kinds {
        let group = items.filter { $0.kind == k }
        entries.append((k, group.count, refs.count))
        for x in group {
            refs += be16(x.id) + be16(0xffff) + [x.attributes] + Array(be32(data.count).suffix(3)) + be32(0)
            data += be32(x.data.count) + [UInt8](x.data)
        }
    }
    var types = be16(kinds.count - 1)
    for e in entries { types += Array(e.kind.utf8.prefix(4)) + be16(e.count - 1) + be16(2 + 8 * kinds.count + e.at) }
    let header = be32(256) + be32(256 + data.count) + be32(data.count) + be32(28 + types.count + refs.count)
    let map = header + [UInt8](repeating: 0, count: 8) + be16(28) + be16(28 + types.count + refs.count) + types + refs
    return Data(header + [UInt8](repeating: 0, count: 240) + data + map)
}
/// Mac OS 9 mounts an ATA disk only with Apple's ATA driver in its partition map and in block 0's driver list (u337-u340:
/// a disk made on the Mac alone, or one with empty driver partitions, stays off its desktop). The driver is Apple's and
/// is not part of Ptolemy: it comes from the user's own install CD - Drive Setup's 'ptDR' 129 and 'MDVR' 200 resources,
/// which Drive Setup itself writes to the first two Apple_Driver_ATA partitions (the second with byte 24 set to 0x44, as
/// it leaves it there).
func os9Drivers(_ cd: URL) throws -> (first: Data, second: Data) {
    let bad = "This Mac OS 9 CD has no Drive Setup to take the disk driver from"
    let r = try os9CDFork(cd, bad) { _, _, _, kind in kind == Array("APPLdrst".utf8) }  // "Drive Setup 1.9.2" on MacOS9Lives' CD
    var found = [String: Data]()
    for x in try os9Resources(r.fork, bad) where (x.kind == "ptDR" && x.id == 129) || (x.kind == "MDVR" && x.id == 200) {
        found[x.kind] = x.data
    }
    guard let first = found["ptDR"], let second = found["MDVR"], first.count > 24, second.count > 24 else {
        throw InstallError(bad)
    }
    return (first, second)
}
/// The System of the HFS wrapper (os9Wrapper) and the boot blocks, from the user's CD: resource 'boot' 22460 of the
/// CD's own System - the start-up that brings in the HFS Plus volume, byte for byte the 'boot' 2 of Drive Setup's
/// wrapper System - as 'boot' 2, with the System's vers 1 and 2, itlc 0, itlb 0 and KCHR 0, as Drive Setup's has them.
/// Apple's code comes from the user's CD only.
func os9WrapperSystem(_ cd: URL) throws -> (system: Data, boot: [UInt8]) {
    let bad = "This Mac OS 9 CD's System has no HFS Plus start-up ('boot' 22460)"
    let r = try os9CDFork(cd, bad) { parent, blessed, name, kind in
        parent == blessed && name == Array("System".utf8) && kind == Array("zsysMACS".utf8)
    }
    let all = try os9Resources(r.fork, bad)
    guard let start = all.first(where: { $0.kind == "boot" && $0.id == 22460 }), r.boot.count == 1024,
        r.boot[0] == 0x4c && r.boot[1] == 0x4b  // "LK"
    else { throw InstallError(bad) }
    var items = [(kind: String, id: Int, attributes: UInt8, data: Data)]()
    for (k, i) in [("vers", 1), ("vers", 2), ("itlc", 0), ("itlb", 0), ("KCHR", 0)] {
        if let x = all.first(where: { $0.kind == k && $0.id == i }) { items.append(x) }
    }
    items.append((kind: "boot", id: 2, attributes: start.attributes, data: start.data))
    return (resourceFork(items), r.boot)
}
/// An HFS wrapper around the HFS Plus volume of a Mac OS 9 machine's disk (Inside Macintosh: Files, HFS; TN1150). Mac OS
/// 9 starts here only from such a volume and only with the wrapper's System (u477-u484: plain HFS Plus, or a wrapper
/// without that file, shows the question-mark disk). Allocation blocks: 0 extents B-tree, 1 catalog, then System, then
/// the HFS Plus volume, which the bad-block file owns so HFS code never allocates it; bitmap all used; catalog: the
/// root (blessed), System, an empty Finder - as Drive Setup makes it. Returns where the HFS Plus volume goes (bytes
/// from the partition's start), its length, and the wrapper's writes (offset, data; whole 512-byte sectors).
func os9Wrapper(sectors: Int, system: Data, name: String, now: UInt32) -> (embed: Int, length: Int, writes: [(Int, Data)]) {
    let size = sectors * 512, align = 4096
    let alblk = ((size + 65534) / 65535 + align - 1) / align * align  // at most 65535 blocks
    var alst = align / 512  // the HFS Plus volume on a 4096-byte boundary
    while alst < 3 + (size / alblk + 4095) / 4096 { alst += align / 512 }
    let sysBlocks = (system.count + alblk - 1) / alblk, first = 2 + sysBlocks
    let count = (size - alst * 512 - 1024) / alblk - first, blocks = first + count
    let nodes = min(alblk / 512, 2048)
    func put16(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        b[o] = UInt8(v >> 8 & 0xff)
        b[o + 1] = UInt8(v & 0xff)
    }
    func put32(_ b: inout [UInt8], _ o: Int, _ v: Int) {
        put16(&b, o, v >> 16)
        put16(&b, o + 2, v)
    }
    func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * (n - 1 - $0)) & 0xff) } }
    func pstr(_ s: String, _ n: Int) -> [UInt8] {
        let b = Array(s.utf8.prefix(n - 1))
        return [UInt8(b.count)] + b + [UInt8](repeating: 0, count: n - 1 - b.count)
    }
    /// One 512-byte B-tree node: its descriptor, the records, and the offsets of the records (and of the free space)
    /// from the end of the node.
    func node(_ kind: UInt8, _ height: UInt8, _ records: [[UInt8]]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 512)
        b[8] = kind
        b[9] = height
        put16(&b, 10, records.count)
        var at = 14
        for (i, r) in records.enumerated() {
            put16(&b, 510 - 2 * i, at)
            b.replaceSubrange(at..<at + r.count, with: r)
            at += r.count
        }
        put16(&b, 510 - 2 * records.count, at)
        return b
    }
    /// A two-node B-tree file: the header node (header record, user data record, map) and one leaf with these records.
    func btree(_ keyLength: Int, _ leaf: [[UInt8]]) -> Data {
        var h = [UInt8](repeating: 0, count: 106)
        put16(&h, 0, 1)
        put32(&h, 2, 1)
        put32(&h, 6, leaf.count)
        put32(&h, 10, 1)
        put32(&h, 14, 1)
        put16(&h, 18, 512)
        put16(&h, 20, keyLength)
        put32(&h, 22, nodes)
        put32(&h, 26, nodes - 2)
        var map = [UInt8](repeating: 0, count: 256)
        map[0] = 0xc0
        return Data(node(1, 0, [h, [UInt8](repeating: 0, count: 128), map]) + node(0xff, 1, leaf))
    }
    func key(_ parent: Int, _ n: String) -> [UInt8] {
        let b = Array(n.utf8.prefix(31))
        let k: [UInt8] = [UInt8(6 + b.count), 0] + be(parent, 4) + [UInt8(b.count)] + b
        return k.count % 2 == 1 ? k + [0] : k
    }
    /// An HFS catalog file record: CNID, type and creator, the lock bit, and a data fork of `length` bytes in `count`
    /// allocation blocks from block `at` (no fork when `count` is 0).
    func file(_ cnid: Int, _ typeCreator: String, _ locked: UInt8, _ length: Int, _ count: Int, _ at: Int) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 102)
        r[0] = 2
        r[2] = locked
        r.replaceSubrange(4..<12, with: Array(typeCreator.utf8))
        put16(&r, 12, 0x5100)  // invisible, system, inited: as Drive Setup's
        put32(&r, 20, cnid)
        put32(&r, 36, length)
        put32(&r, 40, count * alblk)
        put32(&r, 44, Int(now))
        put32(&r, 48, Int(now))
        if count > 0 {
            put16(&r, 86, at)
            put16(&r, 88, count)
        }
        return r
    }
    let folder: [UInt8] = [1, 0] + be(0, 2) + be(2, 2) + be(2, 4) + be(Int(now), 4) + be(Int(now), 4) + [UInt8](repeating: 0, count: 52)
    let thread: [UInt8] = [3, 0] + [UInt8](repeating: 0, count: 8) + be(1, 4) + pstr(name, 32)
    let extentRecord: [UInt8] = [7, 0] + be(5, 4) + be(0, 2) + be(first, 2) + be(count, 2) + [UInt8](repeating: 0, count: 8)
    let extents = btree(7, [extentRecord])
    let catalog = btree(
        37,
        [
            key(1, name) + folder, key(2, "") + thread, key(2, "Finder") + file(17, "FNDRMACS", 0, 0, 0, 0),
            key(2, "System") + file(16, "zsysMACS", 1, system.count, sysBlocks, 2),
        ])
    var mdb = [UInt8](repeating: 0, count: 512)
    mdb[0] = 0x42  // "BD"
    mdb[1] = 0x44
    put32(&mdb, 2, Int(now))
    put32(&mdb, 6, Int(now))
    put16(&mdb, 10, 0x8200)  // software lock, spared blocks (the bad-block file in use): as Drive Setup's
    put16(&mdb, 12, 2)  // files in the root
    put16(&mdb, 14, 3)  // bitmap's first sector
    put16(&mdb, 18, blocks)
    put32(&mdb, 20, alblk)
    put32(&mdb, 24, alblk)
    put16(&mdb, 28, alst)
    put32(&mdb, 30, 18)  // next catalog node ID
    mdb.replaceSubrange(36..<64, with: pstr(name, 28))
    put32(&mdb, 74, alblk)
    put32(&mdb, 78, alblk)
    put32(&mdb, 84, 2)  // files on the volume
    put32(&mdb, 92, 2)  // drFndrInfo[0]: the blessed folder, the root
    mdb[124] = 0x48  // drEmbedSigWord "H+", drEmbedExtent
    mdb[125] = 0x2b
    put16(&mdb, 126, first)
    put16(&mdb, 128, count)
    put32(&mdb, 130, nodes * 512)
    put16(&mdb, 136, 1)  // extents B-tree: block 0, 1 block
    put32(&mdb, 146, nodes * 512)
    put16(&mdb, 150, 1)  // catalog: block 1, 1 block
    put16(&mdb, 152, 1)
    var bitmap = [UInt8](repeating: 0, count: (blocks + 4095) / 4096 * 512)
    for i in 0..<blocks { bitmap[i / 8] |= 0x80 >> UInt8(i % 8) }
    let padded = system + Data(count: (512 - system.count % 512) % 512)
    return (
        alst * 512 + first * alblk, count * alblk,
        [
            (1024, Data(mdb)), (1536, Data(bitmap)), (alst * 512, extents), (alst * 512 + alblk, catalog),
            (alst * 512 + 2 * alblk, padded), ((sectors - 2) * 512, Data(mdb)),
        ]
    )
}
/// Drive Setup's driver checksum (pmBootCksum): add each byte, rotate the 16-bit sum left by one (matches its disks).
func os9Checksum(_ d: [UInt8]) -> UInt32 {
    var s: UInt16 = 0
    for x in d { s = s &+ UInt16(x); s = s << 1 | s >> 15 }
    return UInt32(s)
}
/// The first 1 MiB of a Mac OS 9 disk of `blocks` 512-byte blocks: block 0 with its driver list, the partition map
/// (the map, the two ATA drivers at u308's sizes and markers, Apple_HFS to the end) and the drivers. Returns the band and
/// the HFS partition's entry (Open Firmware's hd:N).
func os9FirstBand(first: Data, second: Data, blocks total: UInt32) -> (band: Data, hfs: Int) {
    var out = [UInt8](repeating: 0, count: 1 << 20)
    func put16(_ v: Int, _ o: Int) {
        out[o] = UInt8(v >> 8 & 255)
        out[o + 1] = UInt8(v & 255)
    }
    func put32(_ v: UInt32, _ o: Int) {
        put16(Int(v >> 16), o)
        put16(Int(v & 0xffff), o + 2)
    }
    func put(_ bytes: [UInt8], _ o: Int) { for (i, c) in bytes.enumerated() { out[o + i] = c } }
    var two = [UInt8](second)
    two[24] = 0x44
    let wiki: [UInt8] = [0x77, 0x69, 0x6b, 0x69, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0]
    let drivers = [([UInt8](first), 54, UInt32(0x77f), 0x0701, Array("ptDR".utf8)), (two, 74, UInt32(0x37f), 0xf8ff, wiki)]
    var entries: [(start: UInt32, size: UInt32, name: String, type: String, status: UInt32)] = [(1, 63, "Apple", "Apple_partition_map", 3)]
    var at: UInt32 = 64
    put(Array("ER".utf8), 0)
    put16(512, 2)
    put32(total, 4)
    put16(drivers.count, 16)
    for (k, d) in drivers.enumerated() {
        let blocks = (d.0.count + 511) / 512, code = d.0 + [UInt8](repeating: 0, count: blocks * 512 - d.0.count)
        put(code, Int(at) * 512)
        put32(at, 18 + 8 * k)
        put16(blocks, 22 + 8 * k)
        put16(d.3, 24 + 8 * k)
        let n = 2 + k, e = 512 * n, size = UInt32(max(d.1, blocks))
        entries.append((at, size, "Macintosh", "Apple_Driver_ATA", d.2))
        put32(UInt32(code.count), e + 96)  // pmBootSize; boot start, address and entry 0, as Drive Setup writes them
        put32(os9Checksum(code), e + 116)
        put(Array("68000".utf8), e + 120)
        put(d.4, e + 136)
        at += size
    }
    entries.append((at, total - at, "Macintosh HD", "Apple_HFS", 0x4400_037f))
    for (i, p) in entries.enumerated() {
        let e = 512 * (i + 1)
        put(Array("PM".utf8), e)
        put32(UInt32(entries.count), e + 4)
        put32(p.start, e + 8)
        put32(p.size, e + 12)
        put(Array(p.name.utf8), e + 16)
        put(Array(p.type.utf8), e + 48)
        put32(p.size, e + 84)
        put32(p.status, e + 88)
    }
    return (Data(out), entries.count)
}
/// A new Mac OS 9 machine's disk: the blank bundle gets its first band (drivers and map, os9FirstBand), an HFS Plus volume
/// made on the Mac inside an HFS wrapper (os9Wrapper; macOS 27's newfs_hfs makes no wrapper) and the CD's boot blocks.
/// newfs_hfs works on a map entry that covers only the wrapper's place for the volume; then the entry gets the whole
/// partition back and the wrapper is written around the volume. Returns the HFS partition's entry.
func prepareOS9Disk(
    _ bundle: URL, cd: URL, blocks: UInt32, execute: (String, [String]) throws -> Data
) throws -> Int {
    let drivers = try os9Drivers(cd)
    let wrapperSystem = try os9WrapperSystem(cd)
    let first = os9FirstBand(first: drivers.first, second: drivers.second, blocks: blocks)
    var band = first.band
    let hfs = first.hfs, e = 512 * hfs
    func get32(_ o: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(band[o + $1]) } }
    func set32(_ o: Int, _ v: Int) { for i in 0..<4 { band[o + i] = UInt8(v >> (24 - 8 * i) & 0xff) } }
    let start = get32(e + 8), sectors = get32(e + 12)
    let wrapper = os9Wrapper(
        sectors: sectors, system: wrapperSystem.system, name: "Macintosh HD",
        now: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970) + 2_082_844_800))
    set32(e + 8, start + wrapper.embed / 512)  // for newfs_hfs: the HFS Plus volume's place only
    set32(e + 12, wrapper.length / 512)
    set32(e + 84, wrapper.length / 512)
    let bands = bundle.appendingPathComponent("bands")
    try FileManager.default.createDirectory(at: bands, withIntermediateDirectories: true)
    try band.write(to: bands.appendingPathComponent("0"))
    let entities =
        try plist(execute("/usr/bin/hdiutil", ["attach", "-nomount", "-noautoopen", "-plist", bundle.path]))["system-entities"]
        as? [[String: Any]] ?? []
    guard
        let whole = entities.compactMap({ $0["dev-entry"] as? String }).first(where: {
            $0.range(of: "^/dev/disk[0-9]+$", options: .regularExpression) != nil
        })
    else { throw InstallError("The Mac OS 9 disk could not be attached to format it") }
    defer { _ = try? execute("/usr/bin/hdiutil", ["detach", whole]) }
    let raw = whole.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk")
    _ = try execute("/sbin/newfs_hfs", ["-v", "Macintosh HD", raw + "s\(hfs)"])
    set32(e + 8, start)  // the whole partition again, the wrapper around the volume, the CD's boot blocks
    set32(e + 12, sectors)
    set32(e + 84, sectors)
    let disk = try FileHandle(forUpdating: URL(fileURLWithPath: raw))
    defer { try? disk.close() }
    for (at, data) in [(e - start * 512, band[e..<e + 512]), (0, Data(wrapperSystem.boot))] + wrapper.writes {
        try disk.seek(toOffset: UInt64(start * 512 + at))
        try disk.write(contentsOf: data)
    }
    return hfs
}
/// True when the disk holds an installed Mac OS 9 - its System Folder has System, Finder and the Mac OS ROM file that Open
/// Firmware starts (u341: an interrupted install left System alone) - so the installer's session may end with Shut Down.
func os9Installed(_ folder: URL) -> Bool {
    guard let disk = try? ImageMount(image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: true) else { return false }
    defer { try? disk.close() }
    return ["System", "Finder", "Mac OS ROM"].allSatisfy {
        FileManager.default.fileExists(atPath: disk.volume.appendingPathComponent("System Folder/" + $0).path)
    }
}
/// Mac OS 9 on this board stops at startup in the Energy Saver control panel (u315-u318); without it nothing else broke
/// (owner, 1.12: bypass it). After the installer it moves to Control Panels (Disabled), as Extensions Manager would.
/// ponytail: English folder names only; a localized System Folder keeps Energy Saver (add the names when one is seen).
func disableEnergySaver(_ volume: URL) throws {
    let fm = FileManager.default
    let system = volume.appendingPathComponent("System Folder")
    try directory(system)
    let from = system.appendingPathComponent("Control Panels/Energy Saver")
    guard fm.fileExists(atPath: from.path) else { return }
    let off = system.appendingPathComponent("Control Panels (Disabled)")
    try fm.createDirectory(at: off, withIntermediateDirectories: true)
    try fm.moveItem(at: from, to: off.appendingPathComponent("Energy Saver"))
}
/// Ptolemy Tools Classic (guest/tools-classic) into Mac OS 9's Extensions: an empty data fork, the extension's resource
/// fork with its custom icon (add-icon.py), type 'INIT', creator 'ptol', hasCustomIcon (0x0400). An earlier copy of
/// ours is overwritten. ponytail: English folder names only, as disableEnergySaver.
func installToolsClassic(_ volume: URL, _ rsrc: URL) throws {
    let ext = volume.appendingPathComponent("System Folder/Extensions")
    try directory(ext)
    let fork = try Data(contentsOf: rsrc)
    try check(fork.count >= 16 && fork.count <= 1 << 20, "Invalid Tools Classic resources")
    let file = ext.appendingPathComponent("Ptolemy Tools")
    try Data().write(to: file)
    try fork.write(to: file.appendingPathComponent("..namedfork/rsrc"))
    let info: [UInt8] = Array("INITptol".utf8) + [0x04, 0x00] + [UInt8](repeating: 0, count: 22)
    try check(setxattr(file.path, "com.apple.FinderInfo", info, info.count, 0, 0) == 0, "Tools Classic: no Finder info")
}
// The release pack contains both forks and the original 32-byte Finder info from the Macintosh CD.
struct ClassicDriver: Codable {
    let data, resource, finder: Data
}
let classicDriverNames = ["3Dfx Rave", "3dfx GlideLib2.x", "3dfx GlideLib3.x", "3dfx Graphics Accelerator",
                          "3dfx MacTools", "3dfx OpenGL Renderer"]

/// The 3dfx drivers for Mac OS 9 from the product's archive (classicDriverNames, both forks and the Finder info of each
/// file as on the Voodoo 5 CD) into the volume's System Folder: 3dfx MacTools into Control Panels, the rest into
/// Extensions. Nothing is written unless every file is in the archive.
func installClassicDrivers(_ volume: URL, _ archive: URL) throws {
    let files = try PropertyListDecoder().decode([String: ClassicDriver].self, from: Data(contentsOf: archive))
    try check(Set(files.keys) == Set(classicDriverNames), "Incomplete 3dfx driver archive")
    let system = volume.appendingPathComponent("System Folder")
    let ext = system.appendingPathComponent("Extensions"), panels = system.appendingPathComponent("Control Panels")
    try directory(ext)
    try directory(panels)
    for name in classicDriverNames {
        guard let file = files[name], file.finder.count == 32, !file.data.isEmpty, !file.resource.isEmpty
        else { throw InstallError("Invalid 3dfx driver: " + name) }
    }
    for name in classicDriverNames { try writeClassicFile(files[name]!, name, name == "3dfx MacTools" ? panels : ext) }
}
/// Mac OS 9 keeps its main screen in "Display Preferences": a disk that was started with other cards (or, before ROM
/// b6z-c320, with the Radeon's driver on the Voodoo5's node) put the menu bar on the Voodoo5, which the window does not
/// show (u758zzpb, u758zzpl). Without the file Mac OS takes the boot screen - the Radeon - and writes a new one.
func resetClassicDisplays(_ volume: URL) throws {
    let file = volume.appendingPathComponent("System Folder/Preferences/Display Preferences")
    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
}
/// Both forks and the Finder info of one Mac OS 9 file, put in place of an older one in a single rename.
func writeClassicFile(_ file: ClassicDriver, _ name: String, _ parent: URL) throws {
    let tmp = parent.appendingPathComponent(".pt-install-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    try file.data.write(to: tmp, options: .withoutOverwriting)
    try file.resource.write(to: tmp.appendingPathComponent("..namedfork/rsrc"))
    try check(file.finder.withUnsafeBytes {
        setxattr(tmp.path, "com.apple.FinderInfo", $0.baseAddress, $0.count, 0, 0)
    } == 0, "Could not set Finder info for " + name)
    try check(rename(tmp.path, parent.appendingPathComponent(name).path) == 0, "Could not install " + name)
}
let classicOpenGLNames = ["OpenGLEngine", "OpenGLLibrary", "OpenGLMemory", "OpenGLRenderer", "OpenGLUtility"]
/// Data forks of Apple's OpenGL 1.2.1, which beta 6's dev builds put on Mac OS 9 disks for the Voodoo 5. Mac OS 9
/// keeps its own OpenGL now (1.2.4 on 9.2.2): 3dfx's renderer is patched for it (tools/pack-3dfx-classic.py).
let classicOpenGL121: Set<String> = [
    "56da64a8dd8e5f77444567d7862e34b4854e2453da0c7043ddc65d11057732f6", "92e89850cf3964ce4a6409bf517eb996a71a0b2a1132338f1615bb89c3646386",
    "89d160efccee58a0b8f55c0bd0ed9aaee8679c6ab2568816424e91fdd5f5389c", "4a4b4ef0c301110c3387eae115ba441a9607144d17657ec8c5afa52a4a8f711d",
    "6d3264cb1ba6c7eca4aee574d33dd97dccff949e057ed2390b11a45524f4c829",
]
/// A file of the five that is 1.2.1's (or missing) gets back the disk's own, which the dev builds kept in
/// "Extensions (Disabled)".
func restoreClassicOpenGL(_ volume: URL, known: Set<String> = classicOpenGL121) throws {
    let system = volume.appendingPathComponent("System Folder")
    let ext = system.appendingPathComponent("Extensions"), kept = system.appendingPathComponent("Extensions (Disabled)")
    for name in classicOpenGLNames {
        let now = ext.appendingPathComponent(name), saved = kept.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: saved.path) else { continue }
        if let data = try? Data(contentsOf: now) {
            guard known.contains(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()) else { continue }  // someone else's file: left alone
            try FileManager.default.removeItem(at: now)
        }
        try FileManager.default.moveItem(at: saved, to: now)
    }
}
func ppc32Kernel(_ data: Data) -> Bool {
    func word(_ at: Int, _ little: Bool = false) -> UInt32 {
        guard at >= 0 && at + 4 <= data.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { v, i in v | UInt32(data[at + i]) << UInt32((little ? i : 3 - i) * 8) }
    }
    guard data.count >= 28 else { return false }
    if word(0) == 0xfeed_face { return word(4) == 18 }
    if word(0) == 0xcafe_babe {
        let n = Int(word(4))
        guard n > 0 && n <= 64 && 8 + n * 20 <= data.count else { return false }
        for i in 0..<n where word(8 + i * 20) == 18 {
            let offset = Int(word(16 + i * 20))
            let size = Int(word(20 + i * 20))
            if size >= 28 && offset >= 8 + n * 20 && offset <= data.count - 28 && size <= data.count - offset
                && word(offset) == 0xfeed_face && word(offset + 4) == 18
            {
                return true
            }
        }
    }
    return false
}
func validateSystemVolume(_ volume: URL, installer: Bool = true) throws -> InstallerIdentity {
    try directory(volume)
    let version = try plist(
        Data(contentsOf: volume.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")))
    guard let v = version["ProductVersion"] as? String,
        ["10.0", "10.1", "10.2", "10.3", "10.4", "10.5"].contains(where: { v == $0 || v.hasPrefix($0 + ".") })
    else { throw InstallError("Choose a Mac OS 9 or Mac OS X 10.0-10.5 PowerPC installer") }
    let kernel = volume.appendingPathComponent("mach_kernel")
    try regular(kernel)
    let file = try FileHandle(forReadingFrom: kernel)
    defer { try? file.close() }
    let header = try file.read(upToCount: 4096) ?? Data()
    var powerPC = ppc32Kernel(header)
    if !powerPC && header.count >= 8 && header.prefix(4) == Data([0xca, 0xfe, 0xba, 0xbe]) {
        func be(_ at: Int) -> UInt32 { header[at..<at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        let count = Int(be(4))
        let length = try file.seekToEnd()
        if count > 0 && count <= 64 && header.count >= 8 + 20 * count {
            for i in 0..<count where be(8 + i * 20) == 18 {
                let offset = UInt64(be(16 + i * 20))
                let size = UInt64(be(20 + i * 20))
                if offset >= UInt64(8 + 20 * count) && size >= 28 && offset <= length && size <= length - offset {
                    try file.seek(toOffset: offset)
                    if ppc32Kernel(try file.read(upToCount: 28) ?? Data()) { powerPC = true }
                }
            }
        }
    }
    try check(powerPC, "The selected system has no 32-bit PowerPC kernel")
    if installer { try directory(volume.appendingPathComponent("System/Installation/Packages")) }
    var identity = InstallerIdentity(version: v, build: version["ProductBuildVersion"] as? String ?? "")
    /* Mac OS X Server adds ServerVersion.plist beside SystemVersion.plist, on its install disc and on the installed
     * disk ("Mac OS X Server", "10.1 Server", 5K10). */
    if let data = try? Data(contentsOf: volume.appendingPathComponent("System/Library/CoreServices/ServerVersion.plist")),
        let server = try? plist(data), (server["ProductName"] as? String)?.contains("Server") == true
    {
        identity.server = server["ProductBuildVersion"] as? String ?? identity.build
    }
    return identity
}
// Image ownership lasts through the child process. Detach only the exact IOMedia
// object we attached; a recycled disk number is never an eject authority.
final class ImageMount {
    let device: String, volume: URL, registry: UInt64
    let partition: Int?  // the mounted volume's slice: its entry in the Apple partition map (Open Firmware's hd:N)
    private let execute: (String, [String]) throws -> Data
    private let identity: (String) throws -> UInt64
    private var detached = false
    static func mediaID(_ device: String) throws -> UInt64 {
        guard let session = DASessionCreate(nil), let disk = DADiskCreateFromBSDName(nil, session, device) else {
            throw InstallError("Disk Arbitration is unavailable")
        }
        let media = DADiskCopyIOMedia(disk)
        try check(media != 0, "Image device disappeared")
        defer { IOObjectRelease(media) }
        var id: UInt64 = 0
        try check(IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS, "Cannot identify the image device")
        return id
    }
    static func requireDetached(_ image: URL, execute: (String, [String]) throws -> Data = command) throws {
        let info = try plist(execute("/usr/bin/hdiutil", ["info", "-plist"]))
        let path = image.resolvingSymlinksInPath().standardizedFileURL.path
        let mounted = (info["images"] as? [[String: Any]] ?? []).contains { entry in
            guard let name = entry["image-path"] as? String else { return false }
            return URL(fileURLWithPath: name).resolvingSymlinksInPath().standardizedFileURL.path == path
        }
        try check(!mounted, "Eject this image in Finder before Ptolemy uses it")
    }
    /// shadow: hdiutil keeps every write in that file; the image file itself stays unchanged.
    init(
        image: URL, readOnly: Bool, shadow: URL? = nil, execute: @escaping (String, [String]) throws -> Data = command,
        identity: @escaping (String) throws -> UInt64 = ImageMount.mediaID
    ) throws {
        self.execute = execute
        self.identity = identity
        try Self.requireDetached(image, execute: execute)
        var a = ["attach", "-plist", "-nobrowse", "-noautoopen", "-owners", "off"]
        if readOnly { a.append("-readonly") }
        if let shadow { a += ["-shadow", shadow.path] }
        a.append(image.path)
        let result = try plist(execute("/usr/bin/hdiutil", a))
        let entities = result["system-entities"] as? [[String: Any]] ?? []
        guard
            let dev = entities.compactMap({ $0["dev-entry"] as? String }).first(where: {
                $0.range(of: "^/dev/disk[0-9]+$", options: .regularExpression) != nil
            })
        else { throw InstallError("Unknown image device response; inspect attached images before recovery") }
        device = dev
        let id = try identity(dev)
        registry = id
        func detach() { if (try? identity(dev)) == id { _ = try? execute("/usr/bin/hdiutil", ["detach", dev]) } }
        let volumes = entities.compactMap { $0["mount-point"] as? String }
        guard volumes.count == 1 else {
            detach()
            throw InstallError("Expected exactly one Mac volume")
        }
        volume = URL(fileURLWithPath: volumes[0])
        partition = (entities.first { $0["mount-point"] as? String == volumes[0] }?["dev-entry"] as? String).flatMap {
            d in d.range(of: "s[0-9]+$", options: .regularExpression).flatMap { r in Int(d[r].dropFirst()) }
        }
        if volume.path == "/" {
            detach()
            throw InstallError("Refusing the host system volume")
        }
    }
    deinit { try? close() }
    func close() throws {
        if detached { return }
        try check(try identity(device) == registry, "Image device was replaced; automatic eject refused")
        _ = try execute("/usr/bin/hdiutil", ["detach", device])
        detached = true
    }
}
/// Leopard's install DVD has no /var/db/.AppleSetupDone, so its kextd treats the session as a first boot and serves
/// volume locks only 300 s after it starts. A Ptolemy install can reach "Finalize disk" sooner: the installer's kextcache
/// then gets EAGAIN and the install ends with "could not make the computer start up from Macintosh HD". The guest reads
/// the DVD through a shadow file that adds that empty marker, so kextd waits its usual 60 s; the image is never written.
func openInstaller(_ item: Installation, shadow: URL) throws -> ImageMount {
    let image = URL(fileURLWithPath: item.installer)
    try? FileManager.default.removeItem(at: shadow)
    guard item.installerIdentity.system == "Leopard" else { return try ImageMount(image: image, readOnly: true) }
    let writable = try ImageMount(image: image, readOnly: false, shadow: shadow)
    let made = FileManager.default.createFile(
        atPath: writable.volume.appendingPathComponent("private/var/db/.AppleSetupDone").path, contents: nil)
    try writable.close()
    try check(made, "Cannot prepare the Leopard installer")
    return try ImageMount(image: image, readOnly: true, shadow: shadow)
}
/// The installed system's version, from the machine's disk mounted read-only (a read-only attach keeps the bundle at
/// bundle-backingstore-version 1, which the engine needs; Finder's attach does not, t912/t925).
func installedIdentity(_ folder: URL) throws -> InstallerIdentity {
    let disk = try ImageMount(image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: true)
    defer { try? disk.close() }
    return try validateSystemVolume(disk.volume, installer: false)
}
/// U1: macOS 27 upgrades a sparsebundle that Finder opens to bundle-backingstore-version 2, which the engine does not read
/// ("writable disk: Invalid argument", t912). hdiutil convert writes a version-1 copy (allocated blocks only: the machine is
/// stopped, so the guest's journal is clean); it takes the disk's place, the upgraded one stays beside it as Tiger-v2.sparsebundle
/// until the machine's next normal stop. Returns true when it converted.
func ensureBundleV1(_ bundle: URL, execute: (String, [String]) throws -> Data = command) throws -> Bool {
    func version(_ b: URL) throws -> Int {
        try plist(Data(contentsOf: b.appendingPathComponent("Info.plist")))["bundle-backingstore-version"] as? Int ?? 1
    }
    guard try version(bundle) >= 2 else { return false }
    let fm = FileManager.default, dir = bundle.deletingLastPathComponent()
    let copy = dir.appendingPathComponent("Tiger-v1.sparsebundle"), old = dir.appendingPathComponent("Tiger-v2.sparsebundle")
    try? fm.removeItem(at: copy)
    _ = try execute("/usr/bin/hdiutil", ["convert", bundle.path, "-format", "UDSB", "-o", copy.path])
    try check(try version(copy) == 1, "The disk was opened in Finder and could not be converted back for Ptolemy")
    try? fm.removeItem(at: old)
    try fm.moveItem(at: bundle, to: old)
    try fm.moveItem(at: copy, to: bundle)
    return true
}
/// A guest volume's HFS+ journal header in the byte order of this Mac: macOS writes it little-endian when it attaches a stopped
/// machine's disk read-write (the Tools put on the disk after the install and at an update). Tiger and later read either
/// order; Jaguar's 10.2.8 kernel takes only big-endian ("journal magic is bad (0x784c4e4a)"), refuses the root volume and
/// panics (u758zzpb, u758zzpc). An empty journal (start == end) is written back big-endian into its band of the sparse
/// bundle; one with transactions is left alone. The machine is stopped and its disk detached. Returns true when it wrote.
func nativeJournal(_ bundle: URL) throws -> Bool {
    let bandSize = try plist(Data(contentsOf: bundle.appendingPathComponent("Info.plist")))["band-size"] as? Int ?? 0
    try check(bandSize >= 4096, "Unknown sparse bundle band size")
    func band(_ offset: Int) -> (URL, UInt64) {
        (bundle.appendingPathComponent("bands/" + String(offset / bandSize, radix: 16)), UInt64(offset % bandSize))
    }
    func read(_ offset: Int) throws -> [UInt8] {  // one 512-byte sector; a band never splits one
        let (url, at) = band(offset)
        guard let h = try? FileHandle(forReadingFrom: url) else { return [UInt8](repeating: 0, count: 512) }
        defer { try? h.close() }
        try h.seek(toOffset: at)
        let b = [UInt8](try h.read(upToCount: 512) ?? Data())
        return b + [UInt8](repeating: 0, count: 512 - b.count)
    }
    func be(_ b: [UInt8], _ i: Int, _ n: Int) -> Int { b[i..<i + n].reduce(0) { $0 << 8 | Int($1) } }
    let ddm = try read(0)
    guard ddm[0] == 0x45, ddm[1] == 0x52 else { return false }  // "ER": the Apple partition map of a Mac OS X disk
    let bs = be(ddm, 2, 2)
    var changed = false
    for i in 1...max(1, min(be(try read(bs), 4, 4), 64)) {
        let entry = try read(i * bs)
        guard entry[0] == 0x50, entry[1] == 0x4d, entry[48..<57].elementsEqual(Array("Apple_HFS".utf8)), entry[57] == 0 else { continue }
        let base = be(entry, 8, 4) * bs, vh = try read(base + 1024)
        guard vh[0] == 0x48, vh[1] == 0x2b || vh[1] == 0x58, be(vh, 4, 4) >> 13 & 1 == 1 else { continue }  // H+ or HX, journaled
        let jib = try read(base + be(vh, 12, 4) * be(vh, 40, 4))
        guard be(jib, 0, 4) & 1 == 1 else { continue }  // the journal is in this volume
        let at = base + be(jib, 36, 8)
        var h = try read(at)
        guard h[0..<4].elementsEqual([0x78, 0x4c, 0x4e, 0x4a]) else { continue }  // "JNLx" little-endian
        guard h[8..<16].elementsEqual(h[16..<24]) else { continue }  // start != end: transactions only a newer Mac replays
        for (o, n) in [(0, 4), (4, 4), (8, 8), (16, 8), (24, 8), (32, 4), (36, 4), (40, 4)] { h[o..<o + n].reverse() }
        h[36..<40] = [0, 0, 0, 0]
        var sum: Int32 = 0  // vfs_journal.c calc_checksum over the 48-byte header, its checksum field zero
        for byte in h[0..<48] { sum = (sum << 8) ^ (sum &+ Int32(byte)) }
        let c = UInt32(bitPattern: ~sum)
        h[36..<40] = [UInt8(c >> 24), UInt8(c >> 16 & 0xff), UInt8(c >> 8 & 0xff), UInt8(c & 0xff)]
        let (url, offset) = band(at)
        let w = try FileHandle(forWritingTo: url)
        defer { try? w.close() }
        try w.seek(toOffset: offset)
        try w.write(contentsOf: Data(h))
        changed = true
    }
    return changed
}
enum InstallPhase: String, Codable { case installer, toolsPending, ready }
let cpus = [(id: "750", name: "G3 750"), (id: "7400", name: "G4 7400"), (id: "7447a", name: "G4 7447A"), (id: "7447a-dual", name: "Dual G4 7447A"), (id: "7455", name: "G4 7455")]  // a machine's processors: id, name
/* How much larger than the system asks its 3D is drawn (the engine's OPTICS_INTERNAL): "1" is as it asks. */
let renderScales = ["1", "1.5", "2"]
let defaultRenderScale = "1.5"
/// Boot display modes a machine may choose: the display driver's catalog (b5-0002); "screen" is the Mac's screen size.
let displayModes = [
    "screen", "640x480", "800x600", "1024x768", "1280x960", "1600x1200", "1280x800", "1440x900", "1680x1050", "1920x1200",
    "2560x1600", "1280x720", "1360x768", "1600x900", "1920x1080", "2560x1440",
]
/// A Mac screen as the display profiles see it, in points: the full-screen area (below the camera housing), the visible
/// frame (no menu bar, no Dock), a window's title bar and the screen's pixels per point.
struct HostScreen {
    var safeW, safeH, visibleX, visibleY, visibleW, visibleH, title, scale: Double
}
/// A machine's display profiles: the widest window that fits (the default), full screen on its own desktop, or Custom -
/// the display mode of the settings, full screen (as before the profiles).
let displayProfiles = ["window", "fullscreen", "custom"]
/// A recommended profile's guest mode and the size it is shown at, in points. Mac OS X gets a pixel per point: a whole
/// x2 on a Retina screen. Mac OS 9, drawn for 72 dpi (tiny at a pixel per point, owner 2.12), 1.5 points per pixel on a
/// Retina screen - a whole x3 - while its mode stays at least 1216 x 608 (owner 8.12: at least HD; on the 13" Airs a
/// pixel per point, x2). Width in whole 64 pixels (the ATI pitch is in 64
/// bytes, 64 pixels at 8 bits, b6-c302; Tiger's compositor rows of 256 bytes), at most 2048 on the Radeon 9000 (a wider
/// screen is split into two textures, b5-c62, tried on the 9700 only), at most 2560 in Panther (the 30" Cinema HD
/// Display needed 10.3.6; nothing wider is known to have run); height the area's (even at x1.5, so the window
/// stays in whole points). The engine shows such a mode at a whole scale: exactly in its window; in full screen it takes
/// a scale just above a whole one down to it (b6-c307). Full screen within 0.5% of whole 64 pixels: "screen", which the
/// engine fills (the 13.6" Air: 1472 for 1470). fixed: the guest's mode is 1024 x 768 whatever is asked (Jaguar's and
/// Panther's installers, the Voodoo 5's monitor).
func profileMode(_ s: HostScreen, classic: Bool, card: String, system: String = "", fullScreen: Bool, fixed: Bool)
    -> (mode: String, width: Double, height: Double)
{
    let (aw, ah) = fullScreen ? (s.safeW, s.safeH) : (s.visibleW, s.visibleH - s.title)
    if fixed {
        let k = classic && s.scale >= 2 && aw >= 1536 && ah >= 1152 ? 1.5 : 1
        return ("1024x768", 1024 * k, 768 * k)
    }
    let cap = card.hasPrefix("9000") || card == "7500" ? 2048.0 : system == "Panther" ? 2560 : 4096
    if fullScreen && !classic && aw <= cap && abs((aw / 64).rounded() * 64 - aw) <= aw / 200 { return ("screen", aw, ah) }
    var k = classic && s.scale >= 2 ? 1.5 : 1
    if k > 1 && ((min(aw / k, cap) / 64).rounded(.down) * 64 < 1216 || ah / k < 608) { k = 1 }
    let w = (min(aw / k, cap) / 64).rounded(.down) * 64, h = k > 1 ? (ah / k / 2).rounded(.down) * 2 : min(ah, 4096).rounded(.down)
    return ("\(Int(w))x\(Int(h))", w * k, h * k)
}
/// The processors a machine of this system may choose. By boot to the desktop (u555): Mac OS 9 and Panther stop at a
/// grey screen on the 7447A, Jaguar runs on every single processor; Leopard needs a G4. Dual G4 only under Leopard
/// (Tiger ticks 100 Hz on every CPU in idle: a second G4 doubles its idle cost).
func cpuChoices(_ item: Installation) -> [(id: String, name: String)] {
    switch item.installerIdentity.system {
    case "Mac OS 9", "Panther": return cpus.filter { $0.id != "7447a" && $0.id != "7447a-dual" }
    case "Jaguar": return cpus.filter { $0.id != "7447a-dual" }
    case "Cheetah", "Puma": return Array(cpus.filter { $0.id == "7400" || $0.id == "750" }.reversed())  // their kernels know 7400 and 7450 (u758zzqv)
    case "Leopard": return cpus.filter { $0.id != "750" && $0.id != "7455" }
    default: return cpus.filter { $0.id != "7455" && $0.id != "7447a-dual" }
    }
}
/* A machine's graphics cards: id, name. */
let gpus = [(id: "9700", name: "ATI Radeon 9700"), (id: "9000", name: "ATI Radeon 9000"), (id: "7500", name: "ATI Radeon 7500")]
/// The graphics cards of a machine of this system, the first its card (owner 7.12: no choice to make). Mac OS X: the
/// Radeon 9700 - its path is the complete one (gl-features 102/102, Core Image), Panther on the 9000 stops using the card
/// after some 10 s (u414-u420), Leopard draws the Dock red there (u579) - but Jaguar, which has a driver only for the
/// Radeon 9000 (ATIRadeon8500). Mac OS 9 (owner 10.12): the Radeon 9000 alone, with the screen, RAVE and OpenGL (3dfx's
/// OpenGL in a window is foggy as on the real card - Cinebench, Cinema 4D); in Settings also the Voodoo 5 beside it for
/// Glide (u758zzn3, nc) - its second screen has no menu bar, the pointer drifts there - or the Voodoo 5 alone.
/// Mac OS X 10.0 and 10.1 have a 3D driver only for the first Radeons: the Radeon 7500 (to the engine 1002:5157, for
/// 10.0, which knows only the first Radeon, 1002:5144; src/optics/r100.h), the 9700 - a plain frame buffer there - kept.
/// all: also the cards a machine may take for troubleshooting (Settings opened with Option held): Tiger's and Panther's
/// 9000 (the 7500 only for 10.0/10.1).
func gpuChoices(_ item: Installation, all: Bool = false) -> [(id: String, name: String)] {
    let list: [(id: String, name: String)]
    switch item.installerIdentity.system {
    case "Mac OS 9":
        return [
            (id: "9000", name: "ATI Radeon 9000"), (id: "9000+v5500", name: "ATI Radeon 9000 + 3dfx Voodoo 5 5500"),
            (id: "v5500", name: "3dfx Voodoo 5 5500"),
        ]
    case "Puma", "Cheetah": list = [gpus[2], gpus[0]]
    case "Jaguar": list = gpus.filter { $0.id == "9000" }
    case "Leopard": list = gpus.filter { $0.id == "9700" }
    default: list = Array(gpus.prefix(2))
    }
    return all ? list : [list[0]]
}
/// The largest disk a machine of this system may have, GiB (the disk is one volume). Mac OS 9: 128 - 2^28 sectors,
/// what a 28-bit ATA driver reaches; the drivers on the user's CD (Drive Setup 1.9.2 on MacOS9Lives' 2013 CD, ...)
/// are not known to speak 48-bit LBA, and Mac OS 9.2.2 starts up from no partition over 200 GB anyway (Apple, HT2544).
func maxDiskGiB(_ identity: InstallerIdentity) -> Int { identity.classic ? 128 : 2047 }
/// Tiger and Leopard: the Radeon's memory to choose, MB (owner 10.12). Tiger has 128 by default, as in beta 4: with 256
/// a freshly installed Tiger panics at startup on a user's Mac and boots with 128 (GitHub issue, 1.0b5), as Panther does on
/// the 9700 (u637); Leopard keeps 256.
func vramChoices(_ item: Installation) -> [Int] {
    ["Tiger", "Leopard"].contains(item.installerIdentity.system) ? [128, 256] : []
}
/// Mac OS 9's machine identity for Open Firmware: "compatible" PowerMac3,1 first (the Mac OS ROM file knows no PowerBook5,8).
let os9Compatible =
    #"" /" find-device " PowerMac3,1" encode-string " MacRISC" encode-string encode+ " MacRISC2" encode-string encode+ " Power Macintosh" encode-string encode+ " compatible" property device-end "#
struct Installation: Codable {
    var schema = 1, id = UUID(), name = "Tiger", cpu = "7447a", ram = 2048, diskGiB = 40, phase = InstallPhase.installer
    var installer: String, installerIdentity: InstallerIdentity
    var systemIdentity: InstallerIdentity? = nil  // the installed system, read from the machine's disk; nil until the first read
    var toolsDigest: String? = nil  // SHA-256 of the PtolemyTools.dmg last put on the disk; nil: before this record existed
    var display: String? = nil  // the boot display mode, one of displayModes; nil: the Mac's screen size
    var upscale: Bool? = nil  // MetalFX for a picture shown larger than the guest draws it; nil: on
    var renderScale: String? = nil  // 3D drawn larger than the system asks, one of renderScales; nil: defaultRenderScale
    var bootPartition: Int? = nil  // Mac OS 9: the disk's HFS partition (hd:N), read after the installer
    var gpu: String? = nil  // the graphics card, one of gpuChoices; nil: the first of them
    var profile: String? = nil  // one of displayProfiles; nil: Custom for a machine with a display mode, else the window
    var screenName: String? = nil  // the Mac display it shows on (NSScreen.localizedName); nil or not connected: the main one
    var displayCard: String? = nil  // Mac OS 9: the cards its "Display Preferences" were made with; nil: before b6-c322
    var vram: Int? = nil  // Tiger and Leopard: the Radeon's memory in MB, one of vramChoices; nil: videoMemory's default
    /// The network: "lan", the machines' private network (ptolemy-lan, src/lan_switch.c) where one machine - Mac OS X
    /// Server, say - gives the others DHCP and DNS; nil, the rootless NAT to the Internet (net_user.c), one per machine.
    var network: String? = nil
    var privateLAN: Bool { network == "lan" }
    var displayProfile: String { profile ?? (display == nil ? "window" : "custom") }
    var card: String { gpu ?? gpuChoices(self)[0].id }
    /// The memory the product gives the card when the system has a choice (vramChoices): Tiger 128, Leopard 256.
    var videoMemory: Int? { vramChoices(self).isEmpty ? nil : vram ?? (installerIdentity.system == "Tiger" ? 128 : 256) }
    var shownIdentity: InstallerIdentity { systemIdentity ?? installerIdentity }  // what the window names: updates show
    func validate() throws {
        try check(
            schema == 1 && !name.isEmpty && name.utf8.count <= 80 && !name.contains("\0"), "Invalid installation record"
        )
        try check(
            cpus.contains(where: { $0.id == cpu }) && (512...2048).contains(ram) && ram % 64 == 0,
            "Invalid CPU or memory settings")
        try check(cpu != "750" || installerIdentity.system != "Leopard", "Leopard needs a G4 processor")
        try check(cpu != "7447a-dual" || installerIdentity.system == "Leopard", "Dual G4 needs Leopard")
        try check(cpuChoices(self).contains { $0.id == cpu }, "This processor does not run \(installerIdentity.system) here")
        try check((8...2047).contains(diskGiB), "Disk size must be 8–2047 GiB")  // LBA48 (b6-0051, u642); APM: 2 TiB
        try check(display.map { displayModes.contains($0) } ?? true, "Invalid display mode")
        try check(profile.map { displayProfiles.contains($0) } ?? true, "Invalid display profile")
        try check(renderScale.map { renderScales.contains($0) } ?? true, "Invalid 3D resolution")
        try check(
            gpu.map { g in gpuChoices(self, all: true).contains { $0.id == g } } ?? true,
            "This graphics card does not run \(installerIdentity.system) here")
        try check(vram.map { vramChoices(self).contains($0) } ?? true, "Invalid video memory size")
        try check(network == nil || network == "lan", "Invalid network")
    }
    static func load(_ folder: URL) throws -> Installation {
        var r = try JSONDecoder().decode(
            Self.self, from: Data(contentsOf: folder.appendingPathComponent("installation.json")))
        if let g = r.gpu, !gpuChoices(r, all: true).contains(where: { $0.id == g }) { r.gpu = nil }  // a card no longer offered: the default
        if let v = r.vram, !vramChoices(r).contains(v) { r.vram = nil }
        try r.validate()
        return r
    }
    func save(_ folder: URL) throws {
        try validate()
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appendingPathComponent("installation.json"), options: .atomic)
    }
    var diskArguments: [String] {
        if installerIdentity.classic {  // blank: prepareOS9Disk writes the map, the drivers and the volume
            return ["create", "-size", "\(diskGiB)g", "-type", "SPARSEBUNDLE", "-layout", "NONE", "-imagekey", "sparse-band-size=2048"]
        }
        return [
            "create", "-size", "\(diskGiB)g", "-type", "SPARSEBUNDLE", "-fs", "HFS+J", "-layout", "SPUD", "-volname",
            "Macintosh HD", "-imagekey", "sparse-band-size=2048",
        ]
    }
}
struct ProductResources {
    let engine: URL, rom: URL, tools: URL, legacyTools: URL, classicTools: URL, lanSwitch: URL
    /// The private network's switch and its directory: the user's own, mode 0700, as the engine requires of a
    /// --network-socket path (net_macos.m). Short enough for a socket path (104 bytes).
    var lanDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Ptolemy/LAN")
    var lanSocket: URL { lanDirectory.appendingPathComponent("lan.sock") }
    init(root: URL) {
        engine = root.appendingPathComponent("ptolemy-engine")
        lanSwitch = root.appendingPathComponent("ptolemy-lan")
        rom = root.appendingPathComponent("openbios-ppc")
        tools = root.appendingPathComponent("PtolemyTools.dmg")
        legacyTools = root.appendingPathComponent("PtolemyTools-legacy.dmg")  // guest/build-legacy.sh; optional
        classicTools = root.appendingPathComponent("PtolemyToolsClassic.rsrc")  // guest/tools-classic + add-icon.py; optional
    }
    /// The Tools medium for this system: Jaguar and Panther have their own build (10.2 SDK target), Mac OS 9 the extension.
    func medium(_ identity: InstallerIdentity) -> URL {
        identity.classic ? classicTools : identity.early ? rom.deletingLastPathComponent().appendingPathComponent("PtolemyTools-10.1.dmg")  // none yet: no Tools
            : ["Jaguar", "Panther"].contains(identity.system) ? legacyTools : tools
    }
    var v5Firmware: URL { rom.deletingLastPathComponent().appendingPathComponent("openbios-ppc-v5") }
    var v5Driver: URL { rom.deletingLastPathComponent().appendingPathComponent("Voodoo5.ndrv") }
    var classicDrivers: URL { classicTools.deletingLastPathComponent().appendingPathComponent("3dfx-drivers.plist") }
    /// The disk's own OpenGL for every card: 3dfx's renderer is patched for Mac OS 9.2.2's (tools/pack-3dfx-classic.py).
    func installClassic(_ volume: URL) throws {
        try installClassicDrivers(volume, classicDrivers)
        try restoreClassicOpenGL(volume)
        try installToolsClassic(volume, classicTools)
    }
    /// The bundled Tools medium's identity for this system (for Mac OS 9 with the 3dfx drivers): an installation whose
    /// record differs gets these Tools on its next start.
    func toolsDigest(_ identity: InstallerIdentity) throws -> String {
        let base = SHA256.hash(data: try Data(contentsOf: medium(identity)))
        let digest: SHA256.Digest
        if identity.classic {
            let driver = SHA256.hash(data: try Data(contentsOf: classicDrivers))
            digest = SHA256.hash(data: Data(base) + Data(driver))
        } else {
            digest = base
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    /// Starts the private network's switch unless one already serves lanDirectory (it holds lan.lock, so a second one
    /// leaves at once), then waits until its socket takes connections. The switch outlives the app and leaves by itself
    /// half a minute after the last machine.
    func ensureLAN(timeout: TimeInterval = 5) throws {
        func listening() -> Bool {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let path = Array(lanSocket.path.utf8)
            guard path.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: path) }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
            }
        }
        if listening() { return }
        try check(FileManager.default.isExecutableFile(atPath: lanSwitch.path), "This Ptolemy has no private network (ptolemy-lan)")
        try FileManager.default.createDirectory(at: lanDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lanDirectory.path)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let p = Process()
            p.executableURL = lanSwitch
            p.arguments = [lanDirectory.path]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            for _ in 0..<20 {
                if listening() { return }
                if !p.isRunning { break }  // another switch holds the lock and is still starting, or just left
                usleep(50_000)
            }
        }
        throw InstallError("The private network did not start")
    }
    func validate() throws {
        for p in [engine, rom, tools] { try regular(p) }
        try check(FileManager.default.isExecutableFile(atPath: engine.path), "The bundled engine is not executable")
    }
    func arguments(_ item: Installation, _ folder: URL, cd: String?) -> [String] {
        var a = [
            "--rom", item.installerIdentity.classic ? v5Firmware.path : rom.path, "--radeon-fast", "--disk", folder.appendingPathComponent("Tiger.sparsebundle").path,
            "--ram-mb", String(item.ram), "--audio", "--nvram", folder.appendingPathComponent("nvram.bin").path, "--of",
            "auto-boot?=true", "--network-user", "--window", "--seconds", "0",
        ]  // rootless network on by default
        if item.privateLAN, let i = a.firstIndex(of: "--network-user") {  // the machines' own network (ptolemy-lan)
            a.replaceSubrange(i...i, with: ["--network-socket", lanSocket.path])
        }
        if item.installerIdentity.classic { a.append("--network-gmac") }
        // Explicit model selection leaves the engine's optimization policy independent.
        a += ["--cpu", item.cpu == "7447a-dual" ? "7447a" : item.cpu]  // Dual G4: two 7447A, PT_CPUS=2 (environment(_:_:))
        if let cd = cd { a += ["--cd", cd, "--boot-cd"] }
        if ["Panther", "Jaguar"].contains(item.installerIdentity.system) { a += ["--vram-mb", "128"] }  // as run (u290-u328)
        if let v = item.videoMemory { a += ["--vram-mb", String(v)] }  // Tiger 128, Leopard 256, or the one chosen
        if item.installerIdentity.classic { a += ["--vram-mb", "64"] }  // Mac OS 9 maps one 256 MiB segment of a BAR (owner, 5.12; u727)
        if item.card.hasPrefix("9000") { a += ["--radeon-id", "4966"] }  // the Radeon 9000 (1002:4966); the engine's own: the 9700
        if item.card == "7500" {  // the card had 64 MB at most; Mac OS X 10.0 has a driver only for the first Radeon
            a += ["--radeon-id", item.installerIdentity.version.hasPrefix("10.0") ? "5144" : "5157", "--vram-mb", "64"]
        }
        // Jaguar has no driver for our tablet (interface 3/0/0) or the RTL8139 (b6-0019, b6-0021, b6-c95)
        if item.installerIdentity.system == "Jaguar" || item.installerIdentity.early {  // 10.0/10.1: as Jaguar (u758zzrf)
            a += ["--pointer-as-mouse", "--network-gmac"]
        }
        if item.installerIdentity.classic {  // from the CD, else from the disk's HFS partition; the Voodoo card for Glide (u329)
            if item.card.hasSuffix("v5500") { a += ["--voodoo5", v5Driver.path] }
            if item.card == "9000+v5500" { a.append("--voodoo5-second") }  // the Radeon stays in the machine and has the screen
            if cd != nil { a += ["--of", "boot-command=" + os9Compatible + "boot"] }
            else if let p = item.bootPartition { a += ["--of", "boot-command=" + os9Compatible + "boot hd:\(p),\\\\:tbxi"] }
        }
        return a
    }
    func environment(_ phase: InstallPhase) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PT_FULLSCREEN"] = "1"
        e["PT_EDID_MODE"] = "screen"
        e["PT_POINTER_V2"] = e["PT_POINTER_V2"] ?? "1"
        e["PT_R1_UX"] = e["PT_R1_UX"] ?? "1"
        e["PT_CAMERA"] = e["PT_CAMERA"] ?? "1" /* the Mac's camera as a USB camera (b4-0085/0086); macOS asks at first use */
        e["PT_PRODUCT_UI"] = "1"
        /* Antikythera: the gateway lays out today's pages in the Mac's WebKit and gives the guest's Safari or IE their
         * HTML 4 + CSS 2 copy (b6-0097, b6-0098; on in the beta 6 dev builds by the owner's word, 7.12; PT_ANTIKYTHERA=0: off) */
        e["PT_ANTIKYTHERA"] = e["PT_ANTIKYTHERA"] ?? "1"
        e["PT_RESTART"] = phase == .ready ? "reexec" : "exit"
        return e
    }
    /// screen: the Mac's screen, for the recommended display profiles; nil: the display mode of the settings, full screen.
    func environment(_ phase: InstallPhase, _ item: Installation, screen: HostScreen? = nil) -> [String: String] {
        var e = environment(phase)
        if item.cpu == "7447a-dual" { e["PT_CPUS"] = "2" }
        /* Mac OS 9's games are tried by the owner, not by scripts (7.12): the session log (Logs) keeps a snapshot of the
         * JIT, the VM and the graphics every 10 s for the reading afterwards. */
        if item.installerIdentity.classic {
            e["PT_STATS"] = e["PT_STATS"] ?? "1"
            e["PT_STATS_EVERY"] = e["PT_STATS_EVERY"] ?? "10"
        }
        /* Mac OS 9 is drawn for 72-dpi screens: at the screen's size in points it is tiny (the owner, 2.12), so by
         * default it gets the screen's size over 1.5 and MetalFX enlarges it to the screen. */
        /* Jaguar's and Panther's installers draw from VRAM 0 while the screen starts at 0x8000 (b6-c149): at 1024 x 768
         * that is 8 black rows, at the screen's width a sheared picture. The installed systems' ATI drivers draw where the
         * screen is, so after the installer they get the screen's size. */
        if let d = item.display {
            e["PT_EDID_MODE"] = d
        } else if item.installerIdentity.classic {
            e["PT_EDID_MODE"] = "screen/1.5"
        } else if phase == .installer && (["Panther", "Jaguar"].contains(item.installerIdentity.system) || item.installerIdentity.early) {
            e["PT_EDID_MODE"] = "1024x768"
        }
        /* A recommended profile: the mode for this screen, shown to fit (whole for its own mode, larger for a game's).
         * Mac OS 9 keeps the screen itself among its modes (Monitors), as with screen/1.5. Every profile: the window's
         * frame on this screen (PtGuestWindow takes PT_WINDOW_FRAME once), so the window, full screen and the engine's
         * own "screen" modes are on the display the settings chose. */
        if let s = screen {
            var w = 1024.0, h = 768.0
            if item.displayProfile != "custom" {
                let fixed = item.card == "v5500" || (phase == .installer && (["Panther", "Jaguar"].contains(item.installerIdentity.system) || item.installerIdentity.early))
                let full = item.displayProfile == "fullscreen", classic = item.installerIdentity.classic
                let p = profileMode(s, classic: classic, card: item.card, system: item.installerIdentity.system, fullScreen: full, fixed: fixed)
                e["PT_EDID_MODE"] = p.mode
                e["PT_FIT"] = "1"
                if classic { e["PT_HOST_SCREEN"] = "\(Int((s.safeW / 8).rounded()) * 8)x\(Int(s.safeH))" }
                if !full { e["PT_FULLSCREEN"] = nil }
                (w, h) = (p.width, p.height)
            }
            w = min(w, s.visibleW)
            h = min(h + s.title, s.visibleH)
            let x = s.visibleX + ((s.visibleW - w) / 2).rounded(.down), y = s.visibleY + ((s.visibleH - h) / 2).rounded(.down)
            e["PT_WINDOW_FRAME"] = "{{\(x), \(y)}, {\(w), \(h)}}"
        }
        if item.installerIdentity.classic { e["PT_CAMERA"] = "0" }  // Mac OS 9 has no driver for it: an alert at every start (u486)
        /* Mac OS 9 on the Radeon: the display driver built for it (modes in Monitors, hardware cursor); without it the
         * Open Firmware frame buffer of its ROM (one mode). The engine leaves it out when the Voodoo 5 is the card. */
        if item.installerIdentity.classic && item.card.hasPrefix("9000") { e["PT_DISPLAY_NDRV"] = "classic" }
        e["PT_UPSCALE"] = item.upscale ?? true ? "1" : "0"  // the engine's View > MetalFX Upscaling at the start
        e["OPTICS_INTERNAL"] = item.renderScale ?? defaultRenderScale
        return e
    }
}
final class ProductLibrary {
    let root: URL
    let execute: (String, [String]) throws -> Data
    init(root: URL? = nil, execute: @escaping (String, [String]) throws -> Data = command) throws {
        let chosen =
            root
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ptolemy/Installations")
        try FileManager.default.createDirectory(
            at: chosen, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let canonical = realpath(chosen.path, nil) else {
            throw InstallError("Cannot resolve the installation library")
        }
        defer { free(canonical) }
        self.root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        self.execute = execute
    }

    func list() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ).filter { $0.pathExtension == "ptolemy" && (try? Installation.load($0)) != nil }.sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }
    }
    func create(_ value: Installation) throws -> URL {
        try value.validate()
        let limit = maxDiskGiB(value.installerIdentity)
        try check(value.diskGiB <= limit, "Disk size must be at most \(limit) GiB for \(value.installerIdentity.system)")
        let destination = root.appendingPathComponent(value.id.uuidString + ".ptolemy", isDirectory: true)
        let stage = root.appendingPathComponent(".create-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: stage) } }
        _ = try execute(
            "/usr/bin/hdiutil", value.diskArguments + [stage.appendingPathComponent("Tiger.sparsebundle").path])
        try directory(stage.appendingPathComponent("Tiger.sparsebundle"))
        var value = value
        if value.installerIdentity.classic {  // the installer finds this disk ready: Apple's driver from the user's CD
            value.bootPartition = try prepareOS9Disk(
                stage.appendingPathComponent("Tiger.sparsebundle"), cd: URL(fileURLWithPath: value.installer),
                blocks: UInt32(value.diskGiB) * 2_097_152, execute: execute)
        }
        try value.save(stage)
        try FileManager.default.moveItem(at: stage, to: destination)
        published = true
        return destination
    }
    func resize(_ folder: URL, to size: Int, settings: Installation? = nil) throws {
        let lease = try ProductLock(folder)
        defer { withExtendedLifetime(lease) {} }
        var item = try settings ?? Installation.load(folder)
        try ImageMount.requireDetached(folder.appendingPathComponent("Tiger.sparsebundle"), execute: execute)
        let limit = maxDiskGiB(item.installerIdentity)
        try check(size > item.diskGiB && size <= limit, "Choose a larger disk, up to \(limit) GiB")
        let copy = root.appendingPathComponent(".resize-" + UUID().uuidString + ".ptolemy")
        try directory(folder)
        _ = try execute("/bin/cp", ["-c", "-R", folder.path, copy.path])
        var exchanged = false
        defer { if !exchanged { try? FileManager.default.removeItem(at: copy) } }
        _ = try execute(
            "/usr/bin/hdiutil", ["resize", "-size", "\(size)g", copy.appendingPathComponent("Tiger.sparsebundle").path])
        let copyLease = try ProductLock(copy)
        defer { withExtendedLifetime(copyLease) {} }
        item.diskGiB = size
        try item.save(copy)
        // Publish the disk and its configuration together; retain the old bundle.
        try check(
            renameatx_np(AT_FDCWD, folder.path, AT_FDCWD, copy.path, UInt32(RENAME_SWAP)) == 0,
            "Cannot publish resized installation")
        exchanged = true
        let backup = root.appendingPathComponent("Before Resize-" + UUID().uuidString + ".ptolemy-backup")
        try FileManager.default.moveItem(at: copy, to: backup)
        dropBackups(of: item.id, keeping: backup.lastPathComponent)  // one backup per machine: the bundle before its latest resize
    }

    /// A copy of a stopped machine under a new id and name, next to it: an APFS clone of its folder (instant; the disks
    /// share their blocks until either machine writes them). Its session logs stay behind.
    func duplicate(_ folder: URL) throws -> URL {
        let lease = try ProductLock(folder)
        defer { withExtendedLifetime(lease) {} }
        var item = try Installation.load(folder)
        try ImageMount.requireDetached(folder.appendingPathComponent("Tiger.sparsebundle"), execute: execute)
        try directory(folder)
        let stage = root.appendingPathComponent(".duplicate-" + UUID().uuidString)
        _ = try execute("/bin/cp", ["-c", "-R", folder.path, stage.path])
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: stage) } }
        for log in ["session.log", "session-previous.log"] { try? FileManager.default.removeItem(at: stage.appendingPathComponent(log)) }
        item.id = UUID()
        var name = item.name + " Copy"
        while name.utf8.count > 80 { name = String(name.dropFirst()) }
        item.name = name
        try item.save(stage)
        let destination = root.appendingPathComponent(item.id.uuidString + ".ptolemy", isDirectory: true)
        try FileManager.default.moveItem(at: stage, to: destination)
        published = true
        return destination
    }

    func trash(_ folder: URL) throws {
        try check(
            folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
            "Installation is outside this library")
        let lease = try ProductLock(folder)
        defer { withExtendedLifetime(lease) {} }
        let id = try? Installation.load(folder).id
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        if let id { dropBackups(of: id) }
    }
    private func dropBackups(of id: UUID, keeping kept: String? = nil) {
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.pathExtension == "ptolemy-backup" && old.lastPathComponent != kept
            && (try? Installation.load(old))?.id == id
        { try? fm.removeItem(at: old) }
    }
}
/// Silent Tools update (owner, 17.11): a stopped machine whose record names other Tools than this Ptolemy carries gets them
/// on its disk; the guest installs them itself at the next login (the login item, install.py), with no question.
/// Returns true when the disk was changed. The window calls it before a start; `--update-tools FOLDER` runs it alone.
func updateTools(_ folder: URL, _ item: inout Installation, _ resources: ProductResources) throws -> Bool {
    let digest = try resources.toolsDigest(item.installerIdentity)
    guard item.phase == .ready, item.toolsDigest != digest else { return false }
    if item.installerIdentity.classic {  // Mac OS 9: the extension itself, read at the next start (Tools Classic's agent, u542)
        let target = try ImageMount(image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: false)
        defer { try? target.close() }
        try resources.installClassic(target.volume)
        try target.close()
        item.toolsDigest = digest
        try item.save(folder)
        return true
    }
    let medium = try ImageMount(image: resources.medium(item.installerIdentity), readOnly: true)
    defer { try? medium.close() }
    let target = try ImageMount(image: folder.appendingPathComponent("Tiger.sparsebundle"), readOnly: false)
    defer { try? target.close() }
    try ToolsPreinstaller.install(volume: target.volume, medium: medium.volume)
    try target.close()
    try medium.close()
    _ = try? nativeJournal(folder.appendingPathComponent("Tiger.sparsebundle"))  // Jaguar boots on what this attach wrote
    item.toolsDigest = digest
    try item.save(folder)
    return true
}
struct ToolsPreinstaller {
    static func install(volume: URL, medium: URL) throws {
        _ = try validateSystemVolume(volume, installer: false)
        try directory(medium)
        try directory(medium.appendingPathComponent("payload"))
        let manifest = medium.appendingPathComponent("manifest.sha1")
        try regular(manifest)
        let bytes = try Data(contentsOf: manifest)
        try check(bytes.count <= 1024 * 1024, "Tools manifest is too large")
        guard let text = String(data: bytes, encoding: .utf8) else { throw InstallError("Invalid Tools manifest") }
        let receipt = sha1(bytes)
        let library = volume.appendingPathComponent("Library")
        try directory(library)
        let dest = library.appendingPathComponent("Ptolemy Tools")
        let stage = library.appendingPathComponent(".Ptolemy Tools-" + UUID().uuidString)
        /* root/payload/name: no link on its path below root, a regular file with this SHA-1. */
        func payload(_ root: URL, _ name: String, _ hash: String, _ link: String, _ mismatch: String) throws {
            let file = try checkedChild(root.appendingPathComponent("payload"), name)
            var parent = file
            while parent.path != root.path {
                try check(!(try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false), link)
                parent = parent.deletingLastPathComponent()
            }
            try regular(file)
            try check(sha1(Data(contentsOf: file)) == hash, mismatch)
        }
        var entries = [(String, Int, String)]()
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2)
            try check(fields.count == 3, "Invalid Tools record")
            let hash = String(fields[0])
            let mode = String(fields[1])
            let name = String(fields[2])
            _ = try checkedChild(medium, name)
            try check(
                hash.count == 40 && hash.allSatisfy { "0123456789abcdef".contains($0) }
                    && ["0644", "0755"].contains(mode) && seen.insert(name).inserted, "Invalid Tools entry")
            try payload(medium, name, hash, "Link in Tools payload", "Tools checksum mismatch")
            entries.append((hash, mode == "0755" ? 0o755 : 0o644, name))
        }
        try check(!entries.isEmpty, "Empty Tools payload")
        let fm = FileManager.default
        /* Earlier Tools of ours (their receipt is there) are replaced whole: the new set is staged beside them and takes
         * their place by rename; the login item then installs it in the guest at the next login (install.py keeps the
         * user's older versions and logs). A folder without our receipt is someone else's and is preserved. */
        var replace = false
        if fm.fileExists(atPath: dest.path) {
            try directory(dest)
            try regular(dest.appendingPathComponent("manifest.sha1"))
            /* The manifest covers the payload only: a changed install.py alone (b6-c156) replaces the set as well. */
            let script = "install.py"
            if try Data(contentsOf: dest.appendingPathComponent("manifest.sha1")) == bytes,
                (try? Data(contentsOf: dest.appendingPathComponent(script)))
                    == (try? Data(contentsOf: medium.appendingPathComponent(script)))
            {
                for (hash, _, name) in entries {
                    try payload(
                        dest, name, hash, "Link in installed Tools payload",
                        "Installed Tools checksum mismatch; files preserved")
                }
            } else {
                try check(
                    fm.fileExists(atPath: dest.appendingPathComponent(".ptolemy-receipt").path),
                    "Different Tools already exist; preserved")
                replace = true
            }
        }
        if replace || !fm.fileExists(atPath: dest.path) {
            try fm.createDirectory(
                at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
            defer { try? fm.removeItem(at: stage) }
            for (_, mode, name) in entries {
                let output = try checkedChild(stage.appendingPathComponent("payload"), name)
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: medium.appendingPathComponent("payload/" + name), to: output)
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: output.path)
            }
            for (hash, _, name) in entries {
                let file = stage.appendingPathComponent("payload/" + name)
                try check(sha1(Data(contentsOf: file)) == hash, "Tools changed while copying")
            }
            for name in ["install.py", "manifest.sha1"] {
                try regular(medium.appendingPathComponent(name))
                try fm.copyItem(at: medium.appendingPathComponent(name), to: stage.appendingPathComponent(name))
            }
            let contents = stage.appendingPathComponent("Ptolemy Tools Setup.app/Contents")
            let mac = contents.appendingPathComponent("MacOS")
            try fm.createDirectory(at: mac, withIntermediateDirectories: true)
            let script =
                "#!/bin/sh\nmkdir -p \"$HOME/Library/Logs\"\nexec /usr/bin/python \"/Library/Ptolemy Tools/install.py\" >> \"$HOME/Library/Logs/Ptolemy Tools Setup.log\" 2>&1\n"
            try Data(script.utf8).write(to: mac.appendingPathComponent("setup"))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mac.appendingPathComponent("setup").path)
            try plistData([
                "CFBundleExecutable": "setup", "CFBundleIdentifier": "org.ptolemy.experimental.tools-setup",
                "CFBundleName": "Ptolemy Tools Setup", "CFBundlePackageType": "APPL", "LSUIElement": true,
            ]).write(to: contents.appendingPathComponent("Info.plist"))
            try Data(receipt.utf8).write(to: stage.appendingPathComponent(".ptolemy-receipt"))
            if replace {
                let old = library.appendingPathComponent(".Ptolemy Tools-old-" + UUID().uuidString)
                try fm.moveItem(at: dest, to: old)
                do { try fm.moveItem(at: stage, to: dest) } catch {
                    try? fm.moveItem(at: old, to: dest)  // the earlier Tools stay as they were
                    throw error
                }
                try? fm.removeItem(at: old)
            } else {
                try fm.moveItem(at: stage, to: dest)
            }
        }
        let prefs = library.appendingPathComponent("Preferences")
        try directory(prefs)
        let file = prefs.appendingPathComponent("loginwindow.plist")
        if fm.fileExists(atPath: file.path) { try regular(file) }
        var value = fm.fileExists(atPath: file.path) ? try plist(Data(contentsOf: file)) : [:]
        var items = value["AutoLaunchedApplicationDictionary"] as? [[String: Any]] ?? []
        let path = "/Library/Ptolemy Tools/Ptolemy Tools Setup.app"
        if !items.contains(where: { $0["Path"] as? String == path }) { items.append(["Hide": false, "Path": path]) }
        value["AutoLaunchedApplicationDictionary"] = items
        try plistData(value).write(to: file, options: .atomic)
        /* Mac OS X 10.2's loginwindow reads a login item's Hide as a boolean: the string "0" an earlier install.py wrote
         * ("defaults write ... {Hide = 0;}") raised -[NSCFString boolValue], and no login item started - neither the
         * Tools agent nor this Setup (u758zzpf). Each user's list gets booleans back. */
        let users = volume.appendingPathComponent("Users")
        for user in (try? fm.contentsOfDirectory(at: users, includingPropertiesForKeys: nil)) ?? [] {
            let own = user.appendingPathComponent("Library/Preferences/loginwindow.plist")
            guard (try? regular(own)) != nil, var mine = try? plist(Data(contentsOf: own)),
                var list = mine["AutoLaunchedApplicationDictionary"] as? [[String: Any]], list.contains(where: { $0["Hide"] is String })
            else { continue }
            for i in list.indices { if let hide = list[i]["Hide"] as? String { list[i]["Hide"] = (hide as NSString).boolValue } }
            mine["AutoLaunchedApplicationDictionary"] = list
            try plistData(mine).write(to: own, options: .atomic)
        }
    }
}
