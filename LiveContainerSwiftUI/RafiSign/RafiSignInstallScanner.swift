//
//  RafiSignInstallScanner.swift
//  RafiSign 2.5.0 — Wave C (canonical install system), consuming the
//  B3-2 spec from batch3-spec.md: EVERY install path scans the
//  staged IPA before anything is signed — injected-dylib inventory,
//  LC_LOAD_DYLIB commands, t.me/promo strings, foreign dev certs,
//  unexpected Frameworks entries — and produces one verdict:
//  clean / additions found (listed) / dangerous (blocked with a
//  plain reason). Promo dylibs are stripped (file + load command
//  together, never file-only) and the stripped build is what gets
//  signed. The scan result is stored per app for the repair export
//  (the caller writes `verdictToken` into the F2 source record).
//
//  The verdict is about the FILE's contents, worded as a scan
//  result, never a character judgment on the app (the F3 honesty
//  discipline, carried into Stage 2 of the canonical sheet).
//

import Foundation

enum RafiSignScanState: String {
    case clean
    case additions
    case dangerous
}

struct RafiSignScanResult {
    var state: RafiSignScanState
    /// One plain-Arabic line per finding, rendered by Stage 2 as-is.
    var findingLines: [String] = []
    /// The one plain reason line when state == .dangerous.
    var dangerousReason: String? = nil
    /// Loose dylib files inside the bundle that carry promo strings
    /// AND are referenced by the main executable's load commands —
    /// the only set the strip may touch (file + command together).
    var strippableDylibFiles: [URL] = []
    var strippableLoadNames: [String] = []
    var promoFound: Bool = false

    var verdictToken: String { state.rawValue }
    var stripApplies: Bool { !strippableDylibFiles.isEmpty }
}

// MARK: - Minimal Mach-O reader (load commands + cryptid + removal)

/// Just enough Mach-O to inventory LC_LOAD_DYLIB-family commands,
/// read LC_ENCRYPTION_INFO's cryptid, and delete named dylib
/// commands in place (the header's command region is rewritten and
/// the tail zero-filled; file size never changes, and the bundle is
/// re-signed afterwards on every path that consumes a strip).
enum RafiSignMachO {
    struct Slice {
        var offset: Int
        var is64: Bool
        var ncmds: Int
        var sizeofcmds: Int
        var headerSize: Int { is64 ? 32 : 28 }
        var commandsStart: Int { offset + headerSize }
    }

    struct LoadCommand {
        var cmd: UInt32
        var cmdsize: Int
        var offset: Int // absolute, in the file
        var dylibName: String?
    }

    static func slices(in data: Data) -> [Slice] {
        guard data.count >= 4 else { return [] }
        let b = [UInt8](data.prefix(4))
        // Fat (0xCAFEBABE / 0xCAFEBABF, big-endian fields).
        if b[0] == 0xCA && b[1] == 0xFE && b[2] == 0xBA && (b[3] == 0xBE || b[3] == 0xBF) {
            let is64 = b[3] == 0xBF
            guard let nfat = be32(data, 4) else { return [] }
            var result: [Slice] = []
            var pos = 8
            for _ in 0..<Int(nfat) {
                let entrySize = is64 ? 32 : 20
                guard pos + entrySize <= data.count else { break }
                let sliceOffset: Int?
                if is64 { sliceOffset = be64(data, pos + 8).flatMap { Int(exactly: $0) } }
                else { sliceOffset = be32(data, pos + 8).map(Int.init) }
                guard let sliceOffset, let slice = thinSlice(in: data, at: sliceOffset) else {
                    pos += entrySize
                    continue
                }
                result.append(slice)
                pos += entrySize
            }
            return result
        }
        if let slice = thinSlice(in: data, at: 0) { return [slice] }
        return []
    }

    private static func thinSlice(in data: Data, at offset: Int) -> Slice? {
        guard offset + 28 <= data.count else { return nil }
        let m = [UInt8](data[offset..<(offset + 4)])
        // Little-endian thin magics only: 64-bit CF FA ED FE, 32-bit CE FA ED FE.
        let is64: Bool
        if m == [0xCF, 0xFA, 0xED, 0xFE] { is64 = true }
        else if m == [0xCE, 0xFA, 0xED, 0xFE] { is64 = false }
        else { return nil }
        guard let ncmds = le32(data, offset + 16), let sizeofcmds = le32(data, offset + 20) else { return nil }
        return Slice(offset: offset, is64: is64, ncmds: Int(ncmds), sizeofcmds: Int(sizeofcmds))
    }

    static func loadCommands(in data: Data, slice: Slice) -> [LoadCommand] {
        var result: [LoadCommand] = []
        var pos = slice.commandsStart
        let end = min(data.count, slice.commandsStart + slice.sizeofcmds)
        for _ in 0..<slice.ncmds {
            guard pos + 8 <= end, let cmd = le32(data, pos), let cmdsize = le32(data, pos + 4),
                  cmdsize >= 8, pos + Int(cmdsize) <= data.count else { break }
            var name: String? = nil
            if cmd == 0xC || cmd == 0x8000_0018 || cmd == 0xD || cmd == 0x1F { // LOAD_DYLIB / LOAD_WEAK_DYLIB / ID_DYLIB / REEXPORT_DYLIB
                if let nameOffset = le32(data, pos + 8), nameOffset < cmdsize {
                    name = cString(in: data, from: pos + Int(nameOffset), limit: pos + Int(cmdsize))
                }
            }
            result.append(LoadCommand(cmd: cmd, cmdsize: Int(cmdsize), offset: pos, dylibName: name))
            pos += Int(cmdsize)
        }
        return result
    }

    static func isEncrypted(in data: Data) -> Bool {
        for slice in slices(in: data) {
            for command in loadCommands(in: data, slice: slice) where (command.cmd == 0x21 || command.cmd == 0x2C) && command.cmdsize >= 20 {
                if le32(data, command.offset + 16) != 0 { return true }
            }
        }
        return false
    }

    /// Removes every dylib load command whose name is in `names`
    /// (exact match or same last path component) from every slice.
    /// Returns the edited file bytes, or nil if nothing matched.
    static func removingDylibCommands(named names: Set<String>, from data: Data) -> Data? {
        guard !names.isEmpty else { return nil }
        var out = data
        var changed = false
        for slice in slices(in: data) {
            let commands = loadCommands(in: data, slice: slice)
            let removed = commands.filter { command in
                guard let name = command.dylibName else { return false }
                return names.contains(name) || names.contains((name as NSString).lastPathComponent)
            }
            guard !removed.isEmpty else { continue }
            changed = true
            var kept = Data()
            for command in commands where !removed.contains(where: { $0.offset == command.offset }) {
                kept.append(data[command.offset..<(command.offset + command.cmdsize)])
            }
            let removedSize = slice.sizeofcmds - kept.count
            // Rewrite the command region: kept commands, then zeros.
            out.replaceSubrange((slice.commandsStart)..<(slice.commandsStart + kept.count), with: kept)
            let zeroStart = slice.commandsStart + kept.count
            let zeroEnd = slice.commandsStart + slice.sizeofcmds
            if zeroEnd > zeroStart, zeroEnd <= out.count {
                out.replaceSubrange(zeroStart..<zeroEnd, with: Data(count: zeroEnd - zeroStart))
            }
            // Header: ncmds / sizeofcmds shrink by what was removed.
            writeLE32(&out, at: slice.offset + 16, value: UInt32(slice.ncmds - removed.count))
            writeLE32(&out, at: slice.offset + 20, value: UInt32(slice.sizeofcmds - removedSize))
        }
        return changed ? out : nil
    }

    // MARK: byte helpers

    static func le32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    static func be32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
    }

    static func be64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 { value = value << 8 | UInt64(data[offset + i]) }
        return value
    }

    static func writeLE32(_ data: inout Data, at offset: Int, value: UInt32) {
        guard offset + 4 <= data.count else { return }
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    static func cString(in data: Data, from start: Int, limit: Int) -> String? {
        guard start < limit, limit <= data.count else { return nil }
        var bytes: [UInt8] = []
        var pos = start
        while pos < limit, data[pos] != 0 {
            bytes.append(data[pos])
            pos += 1
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

// MARK: - The B3-2 scan

enum RafiSignInstallScanner {
    /// Framework names that are never part of a stock app — the
    /// tweak-ecosystem residents B3-2 calls "unexpected Frameworks
    /// entries". Ordinary third-party frameworks are NOT findings:
    /// the scan cannot call every framework unexpected and stay
    /// honest.
    static let tweakFrameworkNames: Set<String> = [
        "MobileSubstrate", "CydiaSubstrate", "ElleKit", "libhooker",
        "Substitute", "Cephei", "CepheiPrefs", "RocketBootstrap",
        "PreferenceLoader", "AltList", "Orion", "Choicy",
    ]

    static let injectionNameFragments = [
        "MobileSubstrate", "CydiaSubstrate", "ElleKit", "libhooker",
        "Substitute", "substitute", "TweakInject",
    ]

    /// Channel-promo markers (B3-2: t.me/promo strings).
    static let promoMarkers: [Data] = [
        Data("t.me/".utf8), Data("telegram.me/".utf8), Data("joinchat/".utf8),
    ]

    static func scan(bundleURL: URL) -> RafiSignScanResult {
        var result = RafiSignScanResult(state: .clean)
        let fm = FileManager.default

        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        let executableName = info?["CFBundleExecutable"] as? String
        let execURL = executableName.map { bundleURL.appendingPathComponent($0) }

        // 1. Loose .dylib inventory (anywhere in the bundle except
        //    the code-signature directory).
        var looseDylibs: [URL] = []
        if let enumerator = fm.enumerator(at: bundleURL, includingPropertiesForKeys: nil) {
            for case let file as URL in enumerator {
                if file.pathExtension == "dylib", !file.path.contains("_CodeSignature") {
                    looseDylibs.append(file)
                }
            }
        }
        looseDylibs.sort { $0.lastPathComponent < $1.lastPathComponent }

        // 2. Unexpected Frameworks entries (tweak-ecosystem names).
        var tweakFrameworks: [String] = []
        let frameworksURL = bundleURL.appendingPathComponent("Frameworks")
        if let entries = try? fm.contentsOfDirectory(atPath: frameworksURL.path) {
            for entry in entries where entry.hasSuffix(".framework") {
                let base = String(entry.dropLast(".framework".count))
                if tweakFrameworkNames.contains(base) { tweakFrameworks.append(base) }
            }
        }

        // 3. Main executable: load commands + encryption.
        var loadNames: [String] = []
        var execData: Data? = nil
        if let execURL, let data = try? Data(contentsOf: execURL, options: .mappedIfSafe) {
            execData = data
            for slice in RafiSignMachO.slices(in: data) {
                for command in RafiSignMachO.loadCommands(in: data, slice: slice) {
                    if let name = command.dylibName, !loadNames.contains(name) {
                        loadNames.append(name)
                    }
                }
            }
            if RafiSignMachO.isEncrypted(in: data) {
                result.dangerousReason = "الملف مشفّر — ما يشتغل عندنا"
            }
        }

        // Injected load commands: substrate-family names, or a
        // command that reaches a loose .dylib file in the bundle.
        let looseNames = Set(looseDylibs.map(\.lastPathComponent))
        var injectedLoadNames: [String] = []
        for name in loadNames {
            let last = (name as NSString).lastPathComponent
            if injectionNameFragments.contains(where: { name.contains($0) }) || looseNames.contains(last) {
                injectedLoadNames.append(name)
            }
        }

        // 4. Promo strings: in the executable or in a loose dylib.
        var promoDylibs: [URL] = []
        if let execData, containsPromo(execData) { result.promoFound = true }
        for dylib in looseDylibs {
            if let data = try? Data(contentsOf: dylib, options: .mappedIfSafe), containsPromo(data) {
                result.promoFound = true
                promoDylibs.append(dylib)
            }
        }

        // 5. Foreign dev cert: an embedded provision that provisions
        //    ALL devices is an enterprise cert — the classic
        //    foreign-cert vector. (Any other provision is replaced
        //    by our own signing and is not a finding.)
        let provisionURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
        if let provision = provisionPlist(at: provisionURL),
           provision["ProvisionsAllDevices"] as? Bool == true {
            result.dangerousReason = "الملف موقّع بشهادة غريبة"
        }

        // Findings, one line each.
        var lines: [String] = []
        for dylib in looseDylibs {
            lines.append("ملف تعديل مضاف: \(dylib.lastPathComponent)")
        }
        for name in injectedLoadNames where !looseNames.contains((name as NSString).lastPathComponent) {
            lines.append("ملف تعديل مضاف: \((name as NSString).lastPathComponent)")
        }
        for framework in tweakFrameworks {
            lines.append("ملف تعديل مضاف: \(framework)")
        }
        if result.promoFound {
            lines.append("إعلانات مضافة من المصدر")
        }
        result.findingLines = lines

        // Strippable set: promo dylibs the main executable actually
        // loads (file + its load command leave together).
        for dylib in promoDylibs {
            let referencing = loadNames.filter { ($0 as NSString).lastPathComponent == dylib.lastPathComponent }
            if !referencing.isEmpty {
                result.strippableDylibFiles.append(dylib)
                result.strippableLoadNames.append(contentsOf: referencing)
            }
        }

        if result.dangerousReason != nil {
            result.state = .dangerous
        } else if !lines.isEmpty {
            result.state = .additions
        } else {
            result.state = .clean
        }
        return result
    }

    /// The B3-2 strip: remove each strippable dylib's load command
    /// from the main executable (all slices), then delete the files.
    /// Returns false if the executable edit failed — the caller then
    /// installs unstripped and the stored scan result says so.
    @discardableResult
    static func strip(_ result: RafiSignScanResult, bundleURL: URL, executableName: String?) -> Bool {
        guard result.stripApplies, let executableName else { return false }
        let execURL = bundleURL.appendingPathComponent(executableName)
        guard let data = try? Data(contentsOf: execURL) else { return false }
        // Idempotent: a signing retry re-runs the strip on an
        // already-stripped executable — no matching commands left
        // is success, not failure.
        if let edited = RafiSignMachO.removingDylibCommands(named: Set(result.strippableLoadNames), from: data) {
            do {
                try edited.write(to: execURL, options: .atomic)
            } catch {
                return false
            }
        }
        for file in result.strippableDylibFiles {
            try? FileManager.default.removeItem(at: file)
        }
        return true
    }

    private static func containsPromo(_ data: Data) -> Bool {
        promoMarkers.contains { data.range(of: $0) != nil }
    }

    /// embedded.mobileprovision is a CMS-signed plist; the plist
    /// itself sits in cleartext inside the blob.
    static func provisionPlist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8))?.lowerBound ?? data.range(of: Data("<plist".utf8))?.lowerBound,
              let endMarker = data.range(of: Data("</plist>".utf8), options: [], in: start..<data.count) else {
            return nil
        }
        let plistData = data[start..<(endMarker.upperBound)]
        return try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    }
}
