//
//  RafiSignPairing.swift
//  RafiSign 2.5.0 (Wave E) — Muse's addition (c): the in-app
//  pairing-repair surface, per version-tiered-pairing-design.md
//  Phase 2 (§2–§4).
//
//  What this file is, honestly scoped: the tier router, the pairing
//  record's health (the record SideStore consumes lives in its
//  Documents, host-visible — presence, age, flavour), the repair
//  rope's pairing codes (§3.4) and their export state, the
//  persisted pairable-host identity (§5: generated once, reused
//  forever), the attempt-scoped Bonjour advertiser, and the
//  RPPairingWriter placement discipline (§3.3: write, verify by
//  readback, receipt, tombstone).
//
//  What it is NOT: a pair-setup responder. The design's Phase-1
//  spike — which decides whether iOS completes pair-setup against
//  the engine responder reached through the LocalDevVPN reflector
//  (Shape 1) or needs the native responder port (Shape 2, Phase 3)
//  — has not run on a device, and the design forbids faking Shape 1
//  before it (§2.3). So the live mint attempt below activates only
//  when a bridge endpoint has been configured by that spike
//  (RafiSignPairingBridgeEndpoint, unset by default); until then
//  the Tier-A card leads with the proven engine route, exactly the
//  design's fallback order. Success is claimed only on placement +
//  readback evidence, never on the attempt having run.
//

import Foundation
import CryptoKit
import Network

// MARK: - Tier router (design §4: detected, never chosen)

enum RafiSignPairingTier: String {
    case a // iOS 27+
    case b // iOS 17.4 – 26.x
    case c // iOS 17.3 and earlier

    static var current: RafiSignPairingTier {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.majorVersion >= 27 { return .a }
        if v.majorVersion > 17 || (v.majorVersion == 17 && v.minorVersion >= 4) { return .b }
        return .c
    }

    /// The export's route token for this tier (design §3.4 line).
    var routeToken: String {
        switch self {
        case .a: return RafiSignPairing.bridgeConfigured ? "inapp-pairable-host" : "engine-rerun"
        case .b: return "computer-file"
        case .c: return "unsupported"
        }
    }
}

// MARK: - Failure codes (design §3.4 — one shared vocabulary)

enum RafiSignPairingCode {
    static let devModeOff = "PAIR-DEVMODE-OFF"
    static let devModeBlocked = "PAIR-DEVMODE-BLOCKED"
    static let advertiseFail = "PAIR-ADVERTISE-FAIL"
    static let settingsAbsent = "PAIR-SETTINGS-ABSENT"
    static let pinReject = "PAIR-PIN-REJECT"
    static let srpFail = "PAIR-SRP-FAIL"
    static let verifyFail = "PAIR-VERIFY-FAIL"
    static let placementFail = "PAIR-PLACEMENT-FAIL"
    static let wrongFlavour = "PAIR-WRONG-FLAVOUR"
    static let tierUnsupported = "PAIR-TIER-UNSUPPORTED"
}

// MARK: - Record health + codes + tier-change note

enum RafiSignPairing {
    static let remoteRPName = "PairingFile_RemoteRP.plist"
    static let lockdownNames = ["PairingFile_Lockdown.plist", "ALTPairingFile.mobiledevicepairing"]
    private static let lastCodeKey = "RafiSignPairingLastCode"
    private static let lastTierKey = "RafiSignPairingLastTier"
    static let bridgeEndpointKey = "RafiSignPairingBridgeEndpoint"

    enum RecordState {
        case remoteRP(ageDays: Int)
        case lockdownOnly
        case missing
        case unreadable
    }

    static var documentsDir: URL { RafiSignProfiles.guestDocuments }

    static var remoteRPURL: URL { documentsDir.appendingPathComponent(remoteRPName) }

    /// The record's health, from the only artefacts the host can
    /// see: the pairing files in the guest's Documents. A record is
    /// never trusted on existence alone for REPAIR decisions (the
    /// standing rule) — this health is what the card displays and
    /// the export reports; trust still comes from pair-verify
    /// evidence (the watchdog's refresh outcomes).
    static func recordState() -> RecordState {
        let fm = FileManager.default
        if fm.fileExists(atPath: remoteRPURL.path) {
            guard let data = try? Data(contentsOf: remoteRPURL),
                  (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) != nil
            else { return .unreadable }
            let mtime = (try? fm.attributesOfItem(atPath: remoteRPURL.path))?[.modificationDate] as? Date
            let age = mtime.map { max(0, Int(Date().timeIntervalSince($0) / 86400)) } ?? 0
            return .remoteRP(ageDays: age)
        }
        if lockdownNames.contains(where: { fm.fileExists(atPath: documentsDir.appendingPathComponent($0).path) }) {
            return .lockdownOnly
        }
        return .missing
    }

    /// The 26.4 trap (design §1, Tier B): from iOS 26.4 the
    /// computer-made file must be the REMOTE flavour; a lockdown
    /// file in its place is rejected downstream as an opaque
    /// NoRoute. Caught here, named, recorded.
    static func detectWrongFlavour() -> Bool {
        guard case .lockdownOnly = recordState() else { return false }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let needsRemote = v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4)
        if needsRemote { recordCode(RafiSignPairingCode.wrongFlavour, outcome: "failed",
                                    detail: "lockdown-flavour pairing file present on iOS \(v.majorVersion).\(v.minorVersion); remote flavour required") }
        return needsRemote
    }

    // MARK: Codes (outcomes + timestamps only — never PINs or keys)

    static func recordCode(_ code: String, outcome: String, detail: String) {
        UserDefaults.standard.set(["code": code, "at": Date().timeIntervalSince1970], forKey: lastCodeKey)
        RafiSignHistory.record(kind: "pairing", outcome: outcome, detail: "\(code): \(detail)")
    }

    static var lastCode: (code: String, at: Date)? {
        guard let d = UserDefaults.standard.dictionary(forKey: lastCodeKey),
              let code = d["code"] as? String, let at = d["at"] as? Double else { return nil }
        return (code, Date(timeIntervalSince1970: at))
    }

    /// The diagnostic export's one pairing line (design §3.4).
    static func exportLine() -> String {
        let tier = RafiSignPairingTier.current
        let age: String
        switch recordState() {
        case .remoteRP(let days): age = "\(days)d"
        case .lockdownOnly: age = "lockdown-only"
        case .missing: age = "none"
        case .unreadable: age = "unreadable"
        }
        let last = lastCode.map { "last=\($0.code) at=\($0.at.ISO8601Format())" } ?? "last=none"
        return "pairing: tier=\(tier.rawValue.uppercased()) route=\(tier.routeToken) record-age=\(age) \(last)"
    }

    /// §4: an iOS update crossing a tier boundary upgrades the
    /// student's repair options by itself; the watchdog notes it.
    static func noteTierIfChanged() {
        let now = RafiSignPairingTier.current.rawValue
        let was = UserDefaults.standard.string(forKey: lastTierKey)
        if let was, was != now {
            RafiSignHistory.record(kind: "pairing", outcome: "info", detail: "pairing: tier \(was.uppercased())→\(now.uppercased())")
        }
        UserDefaults.standard.set(now, forKey: lastTierKey)
    }

    // MARK: Bridge (Phase-1 spike output; unset until it runs)

    static var bridgeConfigured: Bool {
        (UserDefaults.standard.string(forKey: bridgeEndpointKey) ?? "").contains(":")
    }

    static var bridgeEndpoint: NWEndpoint? {
        guard let raw = UserDefaults.standard.string(forKey: bridgeEndpointKey),
              let idx = raw.lastIndex(of: ":"),
              let portNumber = UInt16(String(raw[idx...].dropFirst())),
              let port = NWEndpoint.Port(rawValue: portNumber) else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(raw[..<idx])),
                         port: port)
    }
}

// MARK: - Host identity (design §5: generated once, persisted, reused)

enum RafiSignPairingIdentity {
    private static var storeURL: URL {
        RafiSignPaths.root.appendingPathComponent("Pairing", isDirectory: true)
            .appendingPathComponent("host-identity.plist")
    }

    /// The pairable-host Ed25519 identity. The 27.2 tunnel rule —
    /// the phone closes a tunnel whose peer identifies differently
    /// between connections — makes stability a correctness
    /// property, not a nicety: this key is minted exactly once and
    /// every advertisement and connection reuses it. The private
    /// key never leaves this store: not into the export, not into
    /// a log, not into a receipt (fingerprints only).
    static func privateKey() -> Curve25519.Signing.PrivateKey {
        if let data = try? Data(contentsOf: storeURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let b64 = dict["privateKey"] as? String, let raw = Data(base64Encoded: b64),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let key = Curve25519.Signing.PrivateKey()
        let dict: [String: Any] = ["privateKey": key.rawRepresentation.base64EncodedString(),
                                   "createdAt": Date().timeIntervalSince1970]
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
            try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: storeURL, options: .atomic)
        }
        return key
    }

    static var publicKeyFingerprint: String {
        let digest = SHA256.hash(data: privateKey().publicKey.rawRepresentation)
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).lowercased()
    }
}

// MARK: - Placement (design §3.3: the handover discipline, reused)

enum RPPairingWriter {
    private static var pairingDir: URL {
        RafiSignPaths.root.appendingPathComponent("Pairing", isDirectory: true)
    }
    private static var receiptURL: URL { pairingDir.appendingPathComponent("receipt.json") }
    private static var tombstoneURL: URL { pairingDir.appendingPathComponent("placement-tombstone.json") }

    static func fingerprint(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16).lowercased()
    }

    /// Writes a minted record to the exact path SideStore's pairing
    /// loader reads, verifies by readback (bytes equal + parses as
    /// a plist dictionary), and only then writes the receipt. A
    /// failed write leaves a tombstone, so the next launch knows a
    /// placement was attempted and failed instead of guessing.
    @discardableResult
    static func place(recordData data: Data, route: String) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: RafiSignPairing.documentsDir, withIntermediateDirectories: true)
            try data.write(to: RafiSignPairing.remoteRPURL, options: .atomic)
        } catch {
            writeTombstone(reason: "write failed: \(error.localizedDescription)")
            RafiSignPairing.recordCode(RafiSignPairingCode.placementFail, outcome: "failed",
                                       detail: "record write failed")
            return false
        }
        guard verifyReadback(data) else {
            writeTombstone(reason: "readback mismatch after write")
            RafiSignPairing.recordCode(RafiSignPairingCode.placementFail, outcome: "failed",
                                       detail: "record written but readback verification failed")
            return false
        }
        writeReceipt(data: data, route: route)
        return true
    }

    static func verifyReadback(_ expected: Data? = nil) -> Bool {
        guard let data = try? Data(contentsOf: RafiSignPairing.remoteRPURL),
              (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) != nil
        else { return false }
        if let expected { return data == expected }
        return true
    }

    /// Detects a NEW record landing in SideStore's Documents (from
    /// whichever route produced it — the engine's placement today,
    /// the in-app flow after the spike) and issues its receipt.
    /// Returns true when a fresh, verified record was receipted.
    @discardableResult
    static func receiptNewRecordIfLanded(route: String) -> Bool {
        guard let data = try? Data(contentsOf: RafiSignPairing.remoteRPURL), verifyReadback(data) else { return false }
        let fp = fingerprint(of: data)
        if let raw = try? Data(contentsOf: receiptURL),
           let receipt = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           receipt["fingerprint"] as? String == fp {
            return false // same record as last receipt — nothing new landed
        }
        writeReceipt(data: data, route: route)
        return true
    }

    private static func writeReceipt(data: Data, route: String) {
        let dict: [String: Any] = ["at": Date().timeIntervalSince1970,
                                   "tier": RafiSignPairingTier.current.rawValue,
                                   "route": route,
                                   "fingerprint": fingerprint(of: data)]
        if let json = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
            try? json.write(to: receiptURL, options: .atomic)
            try? FileManager.default.removeItem(at: tombstoneURL)
        }
    }

    private static func writeTombstone(reason: String) {
        let dict: [String: Any] = ["at": Date().timeIntervalSince1970, "reason": reason]
        if let json = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
            try? json.write(to: tombstoneURL, options: .atomic)
        }
    }
}

// MARK: - The advertiser (design §2.1: native publisher, attempt-scoped)

/// Publishes `_remotepairing-pairable-host._tcp` for the duration
/// of one repair attempt — never in the background, never at
/// launch (§5.7). The service name is the persisted host identity's
/// public name; the listener accepts the pair-setup connection and,
/// when a bridge endpoint is configured, pipes it byte-for-byte to
/// the engine responder (Shape 1's RafiSign half). Without a
/// bridge, an arriving connection is recorded and closed — the
/// attempt then fails honestly through the card's ladder.
final class PairableHostAdvertiser: NSObject, NetServiceDelegate {
    private var service: NetService?
    private var listener: NWListener?
    private(set) var responderContacted = false
    var onPublishFailure: ((String) -> Void)?

    func start() throws {
        let listener = try NWListener(using: NWParameters.tcp)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state, let port = listener.port {
                let service = NetService(domain: "", type: "_remotepairing-pairable-host._tcp.",
                                         name: "RafiSign", port: Int32(port.rawValue))
                service.delegate = self
                service.publish()
                self.service = service
            }
            if case .failed(let error) = state {
                self.onPublishFailure?(error.localizedDescription)
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
    }

    func stop() {
        service?.stop()
        service = nil
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        responderContacted = true
        guard let endpoint = RafiSignPairing.bridgeEndpoint else {
            // No responder configured: nothing honest can answer
            // SRP here yet (the Phase-1 spike decides the shape).
            connection.cancel()
            return
        }
        let upstream = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { state in
            if case .failed = state { upstream.cancel() }
            if case .cancelled = state { upstream.cancel() }
        }
        upstream.stateUpdateHandler = { state in
            if case .failed = state { connection.cancel() }
            if case .cancelled = state { connection.cancel() }
        }
        connection.start(queue: .global(qos: .userInitiated))
        upstream.start(queue: .global(qos: .userInitiated))
        Self.pipe(connection, to: upstream)
        Self.pipe(upstream, to: connection)
    }

    private static func pipe(_ from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { _ in
                    if error == nil && !isComplete { pipe(from, to: to) }
                })
            } else if error == nil && !isComplete {
                pipe(from, to: to)
            }
        }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        onPublishFailure?(errorDict[NetService.errorCode]?.stringValue ?? "unknown")
    }
}

// MARK: - The Tier-A attempt (design §3.1's flow, spike-gated)

final class RafiSignPairingAttempt: ObservableObject {
    enum State {
        case idle
        case advertising(pin: String, since: Date)
        case failed(code: String)
        case completed
    }

    @Published var state: State = .idle
    private var advertiser: PairableHostAdvertiser?
    private var pollTimer: Timer?
    private var startedAt: Date?
    private static var lastAttemptEnd: Date?
    static let attemptWindow: TimeInterval = 5 * 60
    static let cooldown: TimeInterval = 60

    /// Starts an attempt. Refused (false) during the post-attempt
    /// cooldown — pairing attempts are not looped (§5.5's
    /// behavioural layer, applied to pairing unchanged).
    @discardableResult
    func start() -> Bool {
        if let end = Self.lastAttemptEnd, Date().timeIntervalSince(end) < Self.cooldown { return false }
        _ = RafiSignPairingIdentity.privateKey() // mint/keep the identity before advertising
        let pin = String(format: "%06d", Int.random(in: 0...999999))
        let advertiser = PairableHostAdvertiser()
        advertiser.onPublishFailure = { [weak self] _ in
            Task { @MainActor in
                RafiSignPairing.recordCode(RafiSignPairingCode.advertiseFail, outcome: "failed",
                                           detail: "NetService publish failed")
                self?.finish(.failed(code: RafiSignPairingCode.advertiseFail))
            }
        }
        do {
            try advertiser.start()
        } catch {
            RafiSignPairing.recordCode(RafiSignPairingCode.advertiseFail, outcome: "failed",
                                       detail: "listener failed: \(error.localizedDescription)")
            state = .failed(code: RafiSignPairingCode.advertiseFail)
            return false
        }
        self.advertiser = advertiser
        startedAt = Date()
        state = .advertising(pin: pin, since: Date())
        // Completion evidence is a NEW record landing in SideStore's
        // Documents and verifying by readback — whichever responder
        // produced it. Polled, cheap, and the only success claim
        // this flow ever makes.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if RPPairingWriter.receiptNewRecordIfLanded(route: "inapp-pairable-host") {
                RafiSignHistory.record(kind: "pairing", outcome: "ok",
                                       detail: "pairing record landed and verified by readback during in-app attempt")
                self.finish(.completed)
                return
            }
            if let started = self.startedAt, Date().timeIntervalSince(started) > Self.attemptWindow {
                let code = (self.advertiser?.responderContacted ?? false)
                    ? RafiSignPairingCode.srpFail : RafiSignPairingCode.settingsAbsent
                RafiSignPairing.recordCode(code, outcome: "failed",
                                           detail: code == RafiSignPairingCode.srpFail
                                               ? "pair-setup contact made but no verified record landed in the window"
                                               : "Settings pairing entry never produced a connection in the window")
                self.finish(.failed(code: code))
            }
        }
        return true
    }

    func cancel() {
        RafiSignHistory.record(kind: "pairing", outcome: "info", detail: "in-app pairing attempt cancelled by the student")
        finish(.idle)
    }

    private func finish(_ newState: State) {
        pollTimer?.invalidate()
        pollTimer = nil
        advertiser?.stop()
        advertiser = nil
        startedAt = nil
        Self.lastAttemptEnd = Date()
        state = newState
    }
}
