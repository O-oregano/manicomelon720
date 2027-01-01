import CryptoKit
import Foundation
import Network
import Observation
import Security
import UIKit

/// Bonjour + Network.framework encrypted local-network transfer between iPhone/iPad and Apple TV.
/// Supports sending games (single ROMs or multi-file disc folders) and the player's own system files (BIOS).
///
/// Security model:
/// 1. First connection requires entering the 6-digit pairing code displayed on Apple TV, while its Receive screen is open.
/// 2. Pairing runs ephemeral X25519 key agreement bound to the 6-digit code via HKDF-SHA256 + HMAC proof.
///    The code alone isn't enough: a device posing as the Apple TV can learn it offline from the iPhone's proof.
///    So both screens then show a 6-digit number derived from the shared key and both sides' nonces (the iPhone
///    commits to its nonce first), and the person confirms it matches on both. Only then is the secret saved,
///    in the Keychain of each device.
/// 3. Every file transfer derives a fresh per-session AES-256-GCM key from `(sharedSecret, nonceA, nonceB)`.
/// 4. The TV immediately rejects any transfer from an unpaired device ID before reading any file data.
enum TVTransfer {
    static let bonjourType = "_texel-tv._tcp"
    static let bonjourDomain = "local."
    static let protocolVersion: UInt8 = 2
    static let chunkSize = 256 * 1024
    static let maxFrameBytes = 4 * 1024 * 1024

    static var localDeviceID: UUID {
        let key = "texel.tvTransfer.deviceID"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) {
            return id
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    static var localDeviceName: String {
        UIDevice.current.name
    }

    static func generatePairingCode() -> String {
        let number = Int.random(in: 100_000...999_999)
        return String(format: "%06d", number)
    }

    static func formattedPairingCode(_ code: String) -> String {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return code }
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    /// Validates a relative path under `System/` before writing a received system file.
    static func isSafeSystemFilePath(_ relativePath: String) -> Bool {
        SyncedGame.safePath(relativePath)
    }

    /// Wrong pairing codes allowed before the code changes and pairing pauses for `pairingLockout`.
    static let maxFailedPairingAttempts = 3
    static let pairingLockout: TimeInterval = 30
    static let maxFilesPerTransfer = 10_000
    /// How long a connection may stay open before it proves it comes from a paired device. Pairing fits in it,
    /// including the time to compare the numbers on both screens.
    static let unauthenticatedTimeout: Duration = .seconds(120)
    static let mismatchMessage = "Pairing cancelled. Pair only when your iPhone or iPad and your Apple TV show the same number."

    /// The only system files Apple TV accepts: BIOS dumps for consoles it can play, by their path under `System/`,
    /// as `SystemFile` installs them on iPhone and iPad. Never saves, memory cards, keys, licences or firmware.
    static let transferableSystemFiles: Set<String> = [
        "gba_bios.bin",
        "bios7.bin", "bios9.bin", "firmware.bin",
        "sega_101.bin", "mpr-17933.bin",
        "dc/dc_boot.bin", "dc/dc_flash.bin",
        "scph5500.bin", "scph5501.bin", "scph5502.bin", "scph1001.bin", "scph7001.bin", "scph101.bin",
        "scph7003.bin", "scph7502.bin", "scph1000.bin", "scph3500.bin",
    ]

    static func isTransferableSystemFile(_ relativePath: String) -> Bool {
        transferableSystemFiles.contains(relativePath)
    }

    /// Checks a transfer header from a paired sender before anything is written: safe, unique paths, non-negative
    /// sizes whose total doesn't overflow, well-formed hashes, and (for a game) a launch file that is one of the files.
    /// Returns the total size.
    static func validate(_ header: TVTransferWire.TransferHeader) throws -> Int64 {
        guard !header.files.isEmpty, header.files.count <= maxFilesPerTransfer else {
            throw SyncProblem("Received an invalid file path.")
        }
        var total: Int64 = 0
        var seen = Set<String>()
        for file in header.files {
            let blob = SyncBlob(hash: file.sha256, size: file.size)
            let next = total.addingReportingOverflow(file.size)
            guard isSafeSystemFilePath(file.relativePath), blob.valid, !next.overflow else {
                throw SyncProblem("Received an invalid file path.")
            }
            total = next.partialValue
            guard seen.insert(file.relativePath.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw SyncProblem("Received an invalid file path.")
            }
        }
        // A file can't also be a folder of another file ("a" and "a/b").
        for path in seen {
            var parts = path.split(separator: "/")
            while parts.count > 1 {
                parts.removeLast()
                if seen.contains(parts.joined(separator: "/")) { throw SyncProblem("Received an invalid file path.") }
            }
        }
        if header.kind == .systemFile {
            guard header.files.allSatisfy({ isTransferableSystemFile($0.relativePath) }) else {
                throw SyncProblem("Apple TV only accepts BIOS files for the consoles it plays.")
            }
        }
        if header.kind == .game {
            guard let launch = header.launchFileName, header.files.contains(where: { $0.relativePath == launch }) else {
                throw SyncProblem("Invalid game metadata received.")
            }
        }
        return total
    }
}

// MARK: - Pairing persistence

struct TVPairedDevice: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var sharedSecret: Data
    var pairedAt: Date
}

/// Paired devices and their shared secrets. Kept in the Keychain (this device only, not in backups); tests pass a
/// private `UserDefaults` instead.
final class TVPairingStore {
    private enum Backend {
        case keychain(service: String)
        case defaults(UserDefaults)
    }

    private let backend: Backend
    private let key: String

    init(key: String = "texel.tvTransfer.pairedDevices") {
        backend = .keychain(service: "app.texel.tvTransfer")
        self.key = key
        // Earlier builds kept the list in UserDefaults, which iPhone backups carry. Move it.
        if let legacy = UserDefaults.standard.data(forKey: key) {
            if read() == nil { write(legacy) }
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    init(defaults: UserDefaults, key: String = "texel.tvTransfer.pairedDevices") {
        backend = .defaults(defaults)
        self.key = key
    }

    func all() -> [TVPairedDevice] {
        guard let data = read(),
              let devices = try? JSONDecoder().decode([TVPairedDevice].self, from: data) else {
            return []
        }
        return devices.sorted { $0.pairedAt > $1.pairedAt }
    }

    func device(id: UUID) -> TVPairedDevice? {
        all().first { $0.id == id }
    }

    func save(_ device: TVPairedDevice) {
        var list = all().filter { $0.id != device.id }
        list.insert(device, at: 0)
        if let data = try? JSONEncoder().encode(list) { write(data) }
    }

    func remove(id: UUID) {
        let list = all().filter { $0.id != id }
        if let data = try? JSONEncoder().encode(list) { write(data) }
    }

    func removeAll() {
        write(nil)
    }

    private func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private func read() -> Data? {
        switch backend {
        case .defaults(let defaults):
            return defaults.data(forKey: key)
        case .keychain(let service):
            var request = query(service)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
            return result as? Data
        }
    }

    private func write(_ data: Data?) {
        switch backend {
        case .defaults(let defaults):
            if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
        case .keychain(let service):
            let match = query(service)
            guard let data else {
                SecItemDelete(match as CFDictionary)
                return
            }
            let values: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            if SecItemUpdate(match as CFDictionary, values as CFDictionary) == errSecItemNotFound {
                SecItemAdd(match.merging(values) { $1 } as CFDictionary, nil)
            }
        }
    }
}

// MARK: - Cryptographic primitives (X25519 pairing + AES-256-GCM session framing)

enum TVTransferCrypto {
    enum CryptoError: LocalizedError {
        case invalidPublicKey
        case wrongPairingCode
        case unpairedDevice
        case decryptionFailed
        case invalidNonce

        var errorDescription: String? {
            switch self {
            case .invalidPublicKey: "Invalid pairing key."
            case .wrongPairingCode: "The pairing code did not match. Check the code on your Apple TV and try again."
            case .unpairedDevice: "This device is not paired with the Apple TV."
            case .decryptionFailed: "Encrypted transfer verification failed."
            case .invalidNonce: "Transfer frame sequence error."
            }
        }
    }

    /// Derives the long-term 32-byte shared secret and confirmation MAC key from X25519 + 6-digit pairing code.
    static func derivePairingMaterial(
        myPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKeyData: Data,
        pairingCode: String
    ) throws -> (sharedSecret: Data, proofKey: SymmetricKey) {
        guard let peerKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKeyData) else {
            throw CryptoError.invalidPublicKey
        }
        let shared = try myPrivateKey.sharedSecretFromKeyAgreement(with: peerKey)
        let normalizedCode = pairingCode.filter(\.isNumber)
        let salt = Data(("texel-tv-code:" + normalizedCode).utf8)
        let secretKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("texel-tv-pair-secret-v1".utf8),
            outputByteCount: 32
        )
        let proofKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("texel-tv-pair-proof-v1".utf8),
            outputByteCount: 32
        )
        let secretData = secretKey.withUnsafeBytes { Data($0) }
        return (secretData, proofKey)
    }

    static func pairingProof(proofKey: SymmetricKey, senderID: UUID, receiverID: UUID, role: String) -> Data {
        let message = Data("\(role)|\(senderID.uuidString)|\(receiverID.uuidString)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: proofKey)
        return Data(mac)
    }

    static func verifyPairingProof(_ proof: Data, proofKey: SymmetricKey, senderID: UUID, receiverID: UUID, role: String) -> Bool {
        let expected = pairingProof(proofKey: proofKey, senderID: senderID, receiverID: receiverID, role: role)
        guard proof.count == expected.count else { return false }
        // Constant-time comparison.
        var diff: UInt8 = 0
        for (a, b) in zip(proof, expected) { diff |= (a ^ b) }
        return diff == 0
    }

    /// SHA-256 of a nonce, sent before the nonce itself so the other side must pick its own without knowing it.
    static func commitment(to nonce: Data) -> Data {
        Data(SHA256.hash(data: nonce))
    }

    /// The 6-digit number both screens show after the code checks out. It depends on the key both devices agreed
    /// and on both nonces, so a device in the middle that learned the code shows a different number.
    static func verificationCode(
        sharedSecret: Data,
        senderPublicKey: Data,
        receiverPublicKey: Data,
        senderNonce: Data,
        receiverNonce: Data
    ) -> String {
        var message = Data("texel-tv-compare-v1".utf8)
        for part in [senderPublicKey, receiverPublicKey, senderNonce, receiverNonce] {
            message.append(part)
        }
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: sharedSecret))
        let value = Data(mac).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06u", value % 1_000_000)
    }

    static func randomNonce(count: Int = 16) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// Derives a fresh AES-256-GCM session key from the persisted shared secret and both peers' random nonces.
    static func deriveSessionKey(sharedSecret: Data, senderNonce: Data, receiverNonce: Data) -> SymmetricKey {
        let input = SymmetricKey(data: sharedSecret)
        var salt = Data()
        salt.append(senderNonce)
        salt.append(receiverNonce)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: input,
            salt: salt,
            info: Data("texel-tv-transfer-session-v1".utf8),
            outputByteCount: 32
        )
    }

    static func makeNonce(direction: UInt8, counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 12)
        bytes[0] = direction
        var bigEndian = counter.bigEndian
        withUnsafeBytes(of: &bigEndian) { src in
            bytes.replaceSubrange(4..<12, with: src)
        }
        guard let nonce = try? AES.GCM.Nonce(data: bytes) else {
            throw CryptoError.invalidNonce
        }
        return nonce
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, direction: UInt8, counter: UInt64) throws -> Data {
        let nonce = try makeNonce(direction: direction, counter: counter)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var combined = Data()
        combined.append(sealed.ciphertext)
        combined.append(sealed.tag)
        return combined
    }

    static func open(_ payload: Data, key: SymmetricKey, direction: UInt8, counter: UInt64) throws -> Data {
        guard payload.count >= 16 else { throw CryptoError.decryptionFailed }
        let ciphertext = payload.dropLast(16)
        let tag = payload.suffix(16)
        let nonce = try makeNonce(direction: direction, counter: counter)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        do {
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CryptoError.decryptionFailed
        }
    }
}

// MARK: - Wire messages

enum TVTransferWire {
    enum MessageKind: UInt8 {
        case pairInit = 1
        case pairChallenge = 2
        case pairConfirm = 3
        case pairResult = 4
        case pairFinish = 5
        case pairDone = 6
        case sessionHello = 10
        case sessionReady = 11
        case encryptedFrame = 20
        case error = 99
    }

    struct PairInit: Codable {
        let senderID: UUID
        let senderName: String
        let senderPublicKey: Data
        /// SHA-256 of the nonce the sender reveals in `PairConfirm`.
        var senderCommitment: Data?
    }

    struct PairChallenge: Codable {
        let receiverID: UUID
        let receiverName: String
        let receiverPublicKey: Data
        var receiverNonce: Data?
    }

    struct PairConfirm: Codable {
        let senderProof: Data
        var senderNonce: Data?
    }

    /// The iPhone's answer to "do both screens show the same number?", authenticated with the pairing proof key.
    struct PairFinish: Codable {
        let accepted: Bool
        let proof: Data
    }

    /// Whether the Apple TV saved the pairing (its person confirmed too).
    struct PairDone: Codable {
        let saved: Bool
        let message: String?
    }

    struct PairResult: Codable {
        let accepted: Bool
        let receiverProof: Data?
        let message: String?
    }

    struct SessionHello: Codable {
        let senderID: UUID
        let senderName: String
        let senderNonce: Data
    }

    struct SessionReady: Codable {
        let paired: Bool
        let receiverID: UUID
        let receiverName: String
        let receiverNonce: Data?
        let message: String?
    }

    enum PayloadKind: String, Codable {
        case game
        case systemFile
    }

    struct TransferHeader: Codable {
        let kind: PayloadKind
        let title: String
        let system: String?
        let launchFileName: String?
        let syncKey: String?
        let files: [FileDescriptor]
        /// For system files: replace files already on the Apple TV. Off unless the person turns it on.
        var replaceExisting: Bool? = nil

        struct FileDescriptor: Codable {
            let relativePath: String
            let size: Int64
            let sha256: String
        }
    }

    struct TransferAck: Codable {
        let ok: Bool
        let message: String?
    }

    /// Encodes a length-prefixed wire frame: `[kind: UInt8][length: UInt32 BE][body]`.
    static func encodeFrame(kind: MessageKind, body: Data) -> Data {
        var frame = Data(capacity: 5 + body.count)
        frame.append(kind.rawValue)
        var length = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }
}

// MARK: - Async NWConnection framing helpers

private final class TVWireConnection {
    let connection: NWConnection
    private let queue: DispatchQueue

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            connection.stateUpdateHandler = { [weak connection] state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    // `.waiting` (TV asleep, refused, no route) would otherwise leave the sender spinning forever.
                    resumed = true
                    continuation.resume(throwing: error)
                    connection?.cancel()
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func cancel() {
        connection.cancel()
    }

    func send(kind: TVTransferWire.MessageKind, body: Data) async throws {
        let frame = TVTransferWire.encodeFrame(kind: kind, body: body)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    func sendJSON<T: Encodable>(kind: TVTransferWire.MessageKind, _ value: T) async throws {
        let data = try JSONEncoder().encode(value)
        try await send(kind: kind, body: data)
    }

    func receiveFrame() async throws -> (TVTransferWire.MessageKind, Data) {
        let header = try await receiveExact(5)
        guard let kind = TVTransferWire.MessageKind(rawValue: header[0]) else {
            throw SyncProblem("Unexpected message from peer.")
        }
        let length = header.subdata(in: 1..<5).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard length <= UInt32(TVTransfer.maxFrameBytes) else {
            throw SyncProblem("Transfer message exceeds maximum allowed size.")
        }
        let body = length > 0 ? try await receiveExact(Int(length)) : Data()
        return (kind, body)
    }

    private func receiveExact(_ count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: SyncProblem("Connection closed unexpectedly."))
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            buffer.append(chunk)
        }
        return buffer
    }
}

// MARK: - Apple TV Receiver

/// A pairing whose code checked out, waiting for the person to compare the number both screens show.
struct TVPendingPairing: Equatable {
    let senderName: String
    let verificationCode: String
}

@MainActor @Observable
final class TVTransferReceiver {
    private(set) var isListening = false
    private(set) var pairingCode = TVTransfer.generatePairingCode()
    private(set) var status = ""
    private(set) var activeTransferTitle: String?
    private(set) var transferProgress: Double = 0
    private(set) var lastReceivedMessage: String?
    private(set) var pairedDevices: [TVPairedDevice] = []
    private(set) var errorMessage: String?
    /// Set while a pairing waits for the person to confirm that both screens show the same number.
    private(set) var pendingPairing: TVPendingPairing?

    /// What receiving a game may delete to make room, and what it must keep. The app sets it: only games Cloud Sync
    /// can download again may go, and never the game being played or downloaded.
    @ObservationIgnored var cachePolicy: @MainActor () -> (canRedownload: Bool, protected: Set<Game.ID>) = { (false, []) }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "app.texel.tvtransfer.receiver")
    @ObservationIgnored private let pairingStore: TVPairingStore
    @ObservationIgnored private let deviceID: UUID
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let systemFilesRoot: URL?
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var advertiseBonjour = true
    @ObservationIgnored private var wantsListening = false
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    /// Pairing is accepted only while a screen showing the code is open (`openPairingWindow`), and pauses after
    /// repeated wrong codes. Without this, anyone on the Wi-Fi could try all 900,000 codes.
    @ObservationIgnored private var pairingWindows = 0
    @ObservationIgnored private var failedPairingAttempts = 0
    @ObservationIgnored private var pairingLockedUntil = Date.distantPast
    @ObservationIgnored private var localDecision: Bool?
    @ObservationIgnored private var decisionWaiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var pendingWire: TVWireConnection?

    var listeningPort: NWEndpoint.Port? { listener?.port }

    /// Call when a screen that shows the pairing code appears.
    func openPairingWindow() {
        pairingWindows += 1
    }

    /// Call when that screen disappears. The code shown on it stops working, and a pairing waiting for confirmation
    /// is cancelled.
    func closePairingWindow() {
        pairingWindows = max(0, pairingWindows - 1)
        if pairingWindows == 0 {
            regeneratePairingCode()
            answerPendingPairing(false)
        }
    }

    /// The person's answer on the Apple TV to "does your iPhone show this number?".
    func answerPendingPairing(_ accept: Bool) {
        guard pendingPairing != nil else { return }
        if let waiter = decisionWaiter {
            decisionWaiter = nil
            waiter.resume(returning: accept)
        } else {
            localDecision = accept
            if !accept { pendingWire?.cancel() }
        }
    }

    init(
        pairingStore: TVPairingStore = TVPairingStore(),
        deviceID: UUID = TVTransfer.localDeviceID,
        deviceName: String = TVTransfer.localDeviceName,
        systemFilesRoot: URL? = nil
    ) {
        self.pairingStore = pairingStore
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.systemFilesRoot = systemFilesRoot
        pairedDevices = pairingStore.all()
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-tvPairCode"), idx + 1 < args.count {
            let digits = args[idx + 1].filter(\.isNumber)
            if digits.count == 6 { pairingCode = digits }
        }
        #endif
    }

    func start(library: LibraryStore, advertiseBonjour: Bool = true) {
        self.library = library
        self.advertiseBonjour = advertiseBonjour
        wantsListening = true
        restartTask?.cancel()
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let listener = try NWListener(using: params)
            if advertiseBonjour {
                let txt = NWTXTRecord(["id": deviceID.uuidString, "v": "\(TVTransfer.protocolVersion)"])
                listener.service = NWListener.Service(name: deviceName, type: TVTransfer.bonjourType, domain: TVTransfer.bonjourDomain, txtRecord: txt)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.errorMessage = nil
                    case .failed(let error):
                        // tvOS can tear the listener down (network change, app suspended). Start a new one.
                        self.isListening = false
                        self.errorMessage = error.localizedDescription
                        listener.cancel()
                        self.listener = nil
                        self.scheduleRestart()
                    case .cancelled:
                        self.isListening = false
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    self?.handle(connection)
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            errorMessage = error.localizedDescription
            scheduleRestart()
        }
    }

    /// Starts the receiver again if it stopped while the app was away. Call when the app becomes active.
    func resumeListening() {
        guard wantsListening, listener == nil, let library else { return }
        start(library: library, advertiseBonjour: advertiseBonjour)
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        guard wantsListening else { return }
        restartTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.resumeListening()
        }
    }

    func stop() {
        wantsListening = false
        restartTask?.cancel()
        listener?.cancel()
        listener = nil
        isListening = false
    }

    func regeneratePairingCode() {
        pairingCode = TVTransfer.generatePairingCode()
    }

    func forgetPairedDevice(_ id: UUID) {
        pairingStore.remove(id: id)
        pairedDevices = pairingStore.all()
    }

    private func handle(_ connection: NWConnection) {
        let wire = TVWireConnection(connection: connection, queue: queue)
        // Until a paired device proves itself, a connection gets a fixed time (pairing includes comparing numbers).
        let watchdog = Task { [weak self] in
            do { try await Task.sleep(for: TVTransfer.unauthenticatedTimeout) } catch { return }
            wire.cancel()
            self?.expirePairing(on: wire)
        }
        Task {
            defer {
                wire.cancel()
                watchdog.cancel()
            }
            do {
                try await wire.start()
                let (kind, body) = try await wire.receiveFrame()
                switch kind {
                case .pairInit:
                    try await handlePairing(wire: wire, initBody: body)
                case .sessionHello:
                    try await handleTransfer(wire: wire, helloBody: body, authenticated: { watchdog.cancel() })
                default:
                    try? await wire.sendJSON(kind: .error, TVTransferWire.TransferAck(ok: false, message: "Unsupported request."))
                }
            } catch {
                if !(error is CancellationError) {
                    errorMessage = error.localizedDescription
                }
            }
            activeTransferTitle = nil
            transferProgress = 0
            status = ""
        }
    }

    private func expirePairing(on wire: TVWireConnection) {
        if pendingWire === wire { answerPendingPairing(false) }
    }

    private func endPendingPairing() {
        pendingPairing = nil
        pendingWire = nil
        localDecision = nil
        if let waiter = decisionWaiter {
            decisionWaiter = nil
            waiter.resume(returning: false)
        }
    }

    private func waitForLocalDecision() async -> Bool {
        if let decided = localDecision { return decided }
        return await withCheckedContinuation { decisionWaiter = $0 }
    }

    private func handlePairing(wire: TVWireConnection, initBody: Data) async throws {
        let request = try JSONDecoder().decode(TVTransferWire.PairInit.self, from: initBody)
        var pairingOpen: Bool { pairingWindows > 0 && Date() >= pairingLockedUntil }
        func refuse(_ message: String) async throws {
            try await wire.sendJSON(kind: .pairResult, TVTransferWire.PairResult(accepted: false, receiverProof: nil, message: message))
        }
        let closedMessage = "Open Receive Games on your Apple TV, wait a moment, and enter the code shown there."
        guard pairingOpen else { return try await refuse(closedMessage) }
        guard pendingPairing == nil else {
            return try await refuse("Another device is pairing with this Apple TV. Try again in a moment.")
        }
        guard let commitment = request.senderCommitment, commitment.count == SHA256.byteCount else {
            return try await refuse("Update Texel on your iPhone or iPad to pair with this Apple TV.")
        }
        // The code this attempt is checked against. If it changes meanwhile (screen closed, lockout), the attempt fails.
        let code = pairingCode
        let myPrivate = Curve25519.KeyAgreement.PrivateKey()
        let receiverID = deviceID
        let receiverNonce = TVTransferCrypto.randomNonce(count: 32)
        let challenge = TVTransferWire.PairChallenge(
            receiverID: receiverID,
            receiverName: deviceName,
            receiverPublicKey: myPrivate.publicKey.rawRepresentation,
            receiverNonce: receiverNonce
        )
        try await wire.sendJSON(kind: .pairChallenge, challenge)

        let (confirmKind, confirmBody) = try await wire.receiveFrame()
        guard confirmKind == .pairConfirm else { return try await refuse("Pairing cancelled.") }
        let confirm = try JSONDecoder().decode(TVTransferWire.PairConfirm.self, from: confirmBody)
        // Checked again here: many connections can be waiting at this point, and each guess must count.
        guard pairingOpen, code == pairingCode, pendingPairing == nil else { return try await refuse(closedMessage) }
        let material = try TVTransferCrypto.derivePairingMaterial(
            myPrivateKey: myPrivate,
            peerPublicKeyData: request.senderPublicKey,
            pairingCode: code
        )
        guard TVTransferCrypto.verifyPairingProof(
            confirm.senderProof,
            proofKey: material.proofKey,
            senderID: request.senderID,
            receiverID: receiverID,
            role: "sender"
        ) else {
            failedPairingAttempts += 1
            if failedPairingAttempts >= TVTransfer.maxFailedPairingAttempts {
                failedPairingAttempts = 0
                pairingLockedUntil = Date().addingTimeInterval(TVTransfer.pairingLockout)
                regeneratePairingCode()
            }
            return try await refuse(TVTransferCrypto.CryptoError.wrongPairingCode.localizedDescription)
        }
        // Whoever sent this proof knows the code, so it is spent either way.
        failedPairingAttempts = 0
        regeneratePairingCode()
        // The sender committed to its nonce before seeing ours, so neither side can steer the number both screens show.
        guard let senderNonce = confirm.senderNonce, TVTransferCrypto.commitment(to: senderNonce) == commitment else {
            return try await refuse("Pairing failed. Try again.")
        }
        let verification = TVTransferCrypto.verificationCode(
            sharedSecret: material.sharedSecret,
            senderPublicKey: request.senderPublicKey,
            receiverPublicKey: myPrivate.publicKey.rawRepresentation,
            senderNonce: senderNonce,
            receiverNonce: receiverNonce
        )
        let receiverProof = TVTransferCrypto.pairingProof(
            proofKey: material.proofKey,
            senderID: request.senderID,
            receiverID: receiverID,
            role: "receiver"
        )
        // Nothing is saved until the person confirms the same number on both screens. A device that only learned
        // the code (for example by posing as this Apple TV to the iPhone) shows a different number. The number is on
        // screen before the iPhone hears the code was right, so it never shows one the TV doesn't.
        localDecision = nil
        pendingWire = wire
        pendingPairing = TVPendingPairing(senderName: request.senderName, verificationCode: verification)
        defer { endPendingPairing() }
        try await wire.sendJSON(kind: .pairResult, TVTransferWire.PairResult(accepted: true, receiverProof: receiverProof, message: nil))

        let (finishKind, finishBody) = try await wire.receiveFrame()
        guard finishKind == .pairFinish else { throw SyncProblem("Pairing cancelled.") }
        let finish = try JSONDecoder().decode(TVTransferWire.PairFinish.self, from: finishBody)
        let phoneConfirmed = finish.accepted && TVTransferCrypto.verifyPairingProof(
            finish.proof,
            proofKey: material.proofKey,
            senderID: request.senderID,
            receiverID: receiverID,
            role: "sender-match"
        )
        let tvConfirmed = phoneConfirmed ? await waitForLocalDecision() : false
        // Off the screen before the iPhone hears the outcome.
        endPendingPairing()
        guard phoneConfirmed, tvConfirmed else {
            try? await wire.sendJSON(kind: .pairDone, TVTransferWire.PairDone(saved: false, message: TVTransfer.mismatchMessage))
            return
        }
        let device = TVPairedDevice(id: request.senderID, name: request.senderName, sharedSecret: material.sharedSecret, pairedAt: Date())
        pairingStore.save(device)
        pairedDevices = pairingStore.all()
        try await wire.sendJSON(kind: .pairDone, TVTransferWire.PairDone(saved: true, message: nil))
        lastReceivedMessage = String(format: "Paired with %@".localized, request.senderName)
    }

    private func handleTransfer(wire: TVWireConnection, helloBody: Data, authenticated: () -> Void) async throws {
        let hello = try JSONDecoder().decode(TVTransferWire.SessionHello.self, from: helloBody)
        guard let paired = pairingStore.device(id: hello.senderID) else {
            // Strictly refuse any file transfer from an unpaired device.
            try await wire.sendJSON(
                kind: .sessionReady,
                TVTransferWire.SessionReady(
                    paired: false,
                    receiverID: deviceID,
                    receiverName: deviceName,
                    receiverNonce: nil,
                    message: TVTransferCrypto.CryptoError.unpairedDevice.localizedDescription
                )
            )
            return
        }

        let receiverNonce = TVTransferCrypto.randomNonce()
        let sessionKey = TVTransferCrypto.deriveSessionKey(
            sharedSecret: paired.sharedSecret,
            senderNonce: hello.senderNonce,
            receiverNonce: receiverNonce
        )
        try await wire.sendJSON(
            kind: .sessionReady,
            TVTransferWire.SessionReady(
                paired: true,
                receiverID: deviceID,
                receiverName: deviceName,
                receiverNonce: receiverNonce,
                message: nil
            )
        )

        let reader = TVSessionReader(wire: wire, key: sessionKey)
        var outgoingCounter: UInt64 = 0
        func sendEncryptedAck(_ ack: TVTransferWire.TransferAck) async throws {
            let data = try JSONEncoder().encode(ack)
            let sealed = try TVTransferCrypto.seal(data, key: sessionKey, direction: 2, counter: outgoingCounter)
            outgoingCounter += 1
            try await wire.send(kind: .encryptedFrame, body: sealed)
        }

        let headerData = try await reader.next()
        // The header decrypted with this device's key, so the sender is the paired device.
        authenticated()
        let header = try JSONDecoder().decode(TVTransferWire.TransferHeader.self, from: headerData)
        let totalBytes: Int64
        do {
            totalBytes = max(1, try TVTransfer.validate(header))
            if header.kind == .game, let library {
                let policy = cachePolicy()
                try library.ensureRoomInCache(for: totalBytes, keeping: policy.protected, canRedownload: policy.canRedownload)
            } else if let available = TVStorage.availableBytes(at: TVStorage.supportDirectory),
                      available < totalBytes + TVStorage.minimumFreeBytes {
                throw SyncProblem("There isn’t enough space on this Apple TV.")
            }
        } catch {
            try? await sendEncryptedAck(TVTransferWire.TransferAck(ok: false, message: error.localizedDescription))
            throw error
        }
        activeTransferTitle = header.title
        status = String(format: "Receiving %@…".localized, header.title)
        transferProgress = 0

        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("texel-tv-recv-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        do {
            try await Self.receiveFiles(header.files, from: reader, into: staging, totalBytes: totalBytes) { [weak self] value in
                self?.transferProgress = value
            }

            var ackMessage: String?
            switch header.kind {
            case .game:
                guard let library,
                      let systemRaw = header.system,
                      let system = GameSystem(rawValue: systemRaw),
                      let launch = header.launchFileName else {
                    throw SyncProblem("Invalid game metadata received.")
                }
                let game = try library.installReceivedGame(
                    title: header.title,
                    system: system,
                    launchFileName: launch,
                    from: staging,
                    sizeBytes: totalBytes,
                    syncKey: header.syncKey
                )
                Task { _ = await library.fetchArt(for: game) }
                lastReceivedMessage = String(format: "Received %@".localized, game.title)
            case .systemFile:
                let systemRoot = systemFilesRoot ?? TVStorage.supportDirectory.appendingPathComponent("System", isDirectory: true)
                try fm.createDirectory(at: systemRoot, withIntermediateDirectories: true)
                let replace = header.replaceExisting ?? false
                var kept = 0
                for descriptor in header.files {
                    let source = staging.appendingPathComponent(descriptor.relativePath)
                    let target = systemRoot.appendingPathComponent(descriptor.relativePath)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: target.path) {
                        // A file already on the TV is replaced only when the person asked for it on the iPhone.
                        guard replace else { kept += 1; continue }
                        try fm.removeItem(at: target)
                    }
                    try fm.moveItem(at: source, to: target)
                }
                if kept > 0 {
                    ackMessage = String(format: "Kept %lld files that were already on the Apple TV.".localized, kept)
                }
                lastReceivedMessage = String(format: "Received %@".localized, header.title)
            }
            try await sendEncryptedAck(TVTransferWire.TransferAck(ok: true, message: ackMessage))
        } catch {
            try? await sendEncryptedAck(TVTransferWire.TransferAck(ok: false, message: error.localizedDescription))
            throw error
        }
    }

    /// Receives, decrypts, hashes and writes the files off the main thread, reporting progress in whole percents.
    private nonisolated static func receiveFiles(
        _ files: [TVTransferWire.TransferHeader.FileDescriptor],
        from reader: TVSessionReader,
        into staging: URL,
        totalBytes: Int64,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let fm = FileManager.default
        var receivedBytes: Int64 = 0
        var reportedPercent = 0
        for descriptor in files {
            let destination = staging.appendingPathComponent(descriptor.relativePath)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: destination.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }

            var hasher = SHA256()
            var fileWritten: Int64 = 0
            while fileWritten < descriptor.size {
                let chunk = try await reader.next()
                // A sender can't write more than it declared.
                guard !chunk.isEmpty, Int64(chunk.count) <= descriptor.size - fileWritten else {
                    throw SyncProblem("Transfer checksum failed. Nothing was installed.")
                }
                try handle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                fileWritten += Int64(chunk.count)
                receivedBytes += Int64(chunk.count)
                let percent = Int(min(100, receivedBytes * 100 / totalBytes))
                if percent != reportedPercent {
                    reportedPercent = percent
                    await progress(Double(percent) / 100)
                }
            }
            try handle.close()
            guard SyncBlob.hex(hasher.finalize()) == descriptor.sha256 else {
                throw SyncProblem("Transfer checksum failed. Nothing was installed.")
            }
        }
    }
}

/// Reads and decrypts the sender's frames of one session, in order.
private final class TVSessionReader: @unchecked Sendable {
    private let wire: TVWireConnection
    private let key: SymmetricKey
    private var counter: UInt64 = 0

    init(wire: TVWireConnection, key: SymmetricKey) {
        self.wire = wire
        self.key = key
    }

    func next() async throws -> Data {
        let (kind, body) = try await wire.receiveFrame()
        guard kind == .encryptedFrame else { throw SyncProblem("Expected encrypted transfer frame.") }
        let plaintext = try TVTransferCrypto.open(body, key: key, direction: 1, counter: counter)
        counter += 1
        return plaintext
    }
}

// MARK: - iPhone/iPad Discovery & Sender

struct DiscoveredAppleTV: Identifiable, Hashable {
    let id: String
    let name: String
    let deviceID: UUID?
    let endpoint: NWEndpoint
}

@MainActor @Observable
final class TVTransferSender {
    private(set) var discoveredTVs: [DiscoveredAppleTV] = []
    private(set) var isSearching = false
    private(set) var isTransferring = false
    private(set) var progress: Double = 0
    private(set) var status = ""
    var errorMessage: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private let queue = DispatchQueue(label: "app.texel.tvtransfer.sender")
    @ObservationIgnored private let pairingStore: TVPairingStore
    @ObservationIgnored private let deviceID: UUID
    @ObservationIgnored private let deviceName: String

    init(
        pairingStore: TVPairingStore = TVPairingStore(),
        deviceID: UUID = TVTransfer.localDeviceID,
        deviceName: String = TVTransfer.localDeviceName
    ) {
        self.pairingStore = pairingStore
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    func startSearching() {
        guard browser == nil else { return }
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: TVTransfer.bonjourType, domain: TVTransfer.bonjourDomain)
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(for: descriptor, using: params)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.isSearching = true
                case .failed(let error):
                    self?.isSearching = false
                    self?.errorMessage = error.localizedDescription
                case .cancelled: self?.isSearching = false
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let tvs: [DiscoveredAppleTV] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var deviceID: UUID?
                if case .bonjour(let record) = result.metadata,
                   let idString = record["id"] {
                    deviceID = UUID(uuidString: idString)
                }
                let id = deviceID?.uuidString ?? name
                return DiscoveredAppleTV(id: id, name: name, deviceID: deviceID, endpoint: result.endpoint)
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            Task { @MainActor in
                self?.discoveredTVs = tvs
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    func stopSearching() {
        browser?.cancel()
        browser = nil
        isSearching = false
    }

    func isPaired(with tv: DiscoveredAppleTV) -> Bool {
        guard let deviceID = tv.deviceID else { return false }
        return pairingStore.device(id: deviceID) != nil
    }

    /// Pairs with an Apple TV using the code it shows. Once the code checks out, `confirmMatch` gets the number both
    /// screens show and returns whether the person says they match; nothing is saved unless they do, on both devices.
    func pair(
        with tv: DiscoveredAppleTV,
        code: String,
        confirmMatch: @MainActor (String) async -> Bool
    ) async throws -> TVPairedDevice {
        errorMessage = nil
        status = "Pairing with Apple TV…".localized
        defer { status = "" }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let wire = TVWireConnection(connection: NWConnection(to: tv.endpoint, using: params), queue: queue)
        defer { wire.cancel() }
        try await wire.start()

        let myPrivate = Curve25519.KeyAgreement.PrivateKey()
        let senderID = deviceID
        // Committed now, revealed after the TV has sent its own nonce, so the TV can't steer the number we compare.
        let senderNonce = TVTransferCrypto.randomNonce(count: 32)
        try await wire.sendJSON(
            kind: .pairInit,
            TVTransferWire.PairInit(
                senderID: senderID,
                senderName: deviceName,
                senderPublicKey: myPrivate.publicKey.rawRepresentation,
                senderCommitment: TVTransferCrypto.commitment(to: senderNonce)
            )
        )

        let (challengeKind, challengeBody) = try await wire.receiveFrame()
        if challengeKind == .pairResult, let refused = try? JSONDecoder().decode(TVTransferWire.PairResult.self, from: challengeBody) {
            throw SyncProblem(refused.message ?? "Pairing failed.")
        }
        guard challengeKind == .pairChallenge else {
            throw SyncProblem("Apple TV did not respond to the pairing request.")
        }
        let challenge = try JSONDecoder().decode(TVTransferWire.PairChallenge.self, from: challengeBody)
        guard let receiverNonce = challenge.receiverNonce, receiverNonce.count == 32 else {
            throw SyncProblem("Update Texel on your Apple TV to pair with it.")
        }
        let material = try TVTransferCrypto.derivePairingMaterial(
            myPrivateKey: myPrivate,
            peerPublicKeyData: challenge.receiverPublicKey,
            pairingCode: code
        )
        let senderProof = TVTransferCrypto.pairingProof(
            proofKey: material.proofKey,
            senderID: senderID,
            receiverID: challenge.receiverID,
            role: "sender"
        )
        try await wire.sendJSON(kind: .pairConfirm, TVTransferWire.PairConfirm(senderProof: senderProof, senderNonce: senderNonce))

        let (resultKind, resultBody) = try await wire.receiveFrame()
        guard resultKind == .pairResult else {
            throw SyncProblem("Pairing failed.")
        }
        let result = try JSONDecoder().decode(TVTransferWire.PairResult.self, from: resultBody)
        guard result.accepted,
              let receiverProof = result.receiverProof,
              TVTransferCrypto.verifyPairingProof(
                  receiverProof,
                  proofKey: material.proofKey,
                  senderID: senderID,
                  receiverID: challenge.receiverID,
                  role: "receiver"
              ) else {
            throw SyncProblem(result.message ?? TVTransferCrypto.CryptoError.wrongPairingCode.localizedDescription)
        }

        let verification = TVTransferCrypto.verificationCode(
            sharedSecret: material.sharedSecret,
            senderPublicKey: myPrivate.publicKey.rawRepresentation,
            receiverPublicKey: challenge.receiverPublicKey,
            senderNonce: senderNonce,
            receiverNonce: receiverNonce
        )
        let matches = await confirmMatch(verification)
        let finishProof = TVTransferCrypto.pairingProof(
            proofKey: material.proofKey,
            senderID: senderID,
            receiverID: challenge.receiverID,
            role: matches ? "sender-match" : "sender-mismatch"
        )
        try await wire.sendJSON(kind: .pairFinish, TVTransferWire.PairFinish(accepted: matches, proof: finishProof))
        guard matches else {
            // Let the TV take its number off the screen before reporting.
            _ = try? await wire.receiveFrame()
            throw SyncProblem(TVTransfer.mismatchMessage)
        }

        let (doneKind, doneBody) = try await wire.receiveFrame()
        let done = doneKind == .pairDone ? try? JSONDecoder().decode(TVTransferWire.PairDone.self, from: doneBody) : nil
        guard let done, done.saved else {
            throw SyncProblem(done?.message ?? TVTransfer.mismatchMessage)
        }

        let paired = TVPairedDevice(id: challenge.receiverID, name: challenge.receiverName, sharedSecret: material.sharedSecret, pairedAt: Date())
        pairingStore.save(paired)
        return paired
    }

    func sendGames(_ games: [Game], library: LibraryStore, to tv: DiscoveredAppleTV) async throws {
        guard !games.isEmpty else { return }
        isTransferring = true
        errorMessage = nil
        progress = 0
        defer {
            isTransferring = false
            status = ""
        }

        for (index, game) in games.enumerated() {
            try Task.checkCancellation()
            status = games.count == 1
                ? String(format: "Sending %@…".localized, game.title)
                : String(format: "Sending %@ (%lld of %lld)…".localized, game.title, index + 1, games.count)
            let folder = library.gamesDirectory.appendingPathComponent(game.folder, isDirectory: true)
            // Hashing a multi-GB disc takes seconds, so it runs off the main thread.
            let fileURLs = try await Task.detached(priority: .userInitiated) { try Self.collectFiles(in: folder) }.value
            let header = TVTransferWire.TransferHeader(
                kind: .game,
                title: game.title,
                system: game.system.rawValue,
                launchFileName: game.fileName,
                syncKey: game.syncKey,
                files: fileURLs.map { .init(relativePath: $0.relativePath, size: $0.size, sha256: $0.sha256) }
            )
            try await sendPayload(header: header, files: fileURLs, to: tv) { itemProgress in
                self.progress = (Double(index) + itemProgress) / Double(games.count)
            }
        }
        progress = 1
    }

    /// Copies the player's BIOS files. Only paths in `TVTransfer.transferableSystemFiles` are sent; the TV refuses
    /// anything else. Returns the TV's note, for example how many files it already had and kept.
    @discardableResult
    func sendSystemFiles(
        _ entries: [(relativePath: String, url: URL)],
        title: String,
        replaceExisting: Bool = false,
        to tv: DiscoveredAppleTV
    ) async throws -> String? {
        guard !entries.isEmpty else { return nil }
        isTransferring = true
        errorMessage = nil
        progress = 0
        status = String(format: "Sending %@…".localized, title)
        defer {
            isTransferring = false
            status = ""
        }

        guard entries.allSatisfy({ TVTransfer.isTransferableSystemFile($0.relativePath) }) else {
            throw SyncProblem("Invalid system file path.")
        }
        let files: [CollectedFile] = try await Task.detached(priority: .userInitiated) {
            try entries.map { entry in
                let blob = try SyncBlob.read(entry.url)
                return CollectedFile(relativePath: entry.relativePath, url: entry.url, size: blob.size, sha256: blob.hash)
            }
        }.value
        let header = TVTransferWire.TransferHeader(
            kind: .systemFile,
            title: title,
            system: nil,
            launchFileName: nil,
            syncKey: nil,
            files: files.map { .init(relativePath: $0.relativePath, size: $0.size, sha256: $0.sha256) },
            replaceExisting: replaceExisting
        )
        let note = try await sendPayload(header: header, files: files, to: tv) { value in
            self.progress = value
        }
        progress = 1
        return note
    }

    fileprivate struct CollectedFile {
        let relativePath: String
        let url: URL
        let size: Int64
        let sha256: String
    }

    private nonisolated static func collectFiles(in folder: URL) throws -> [CollectedFile] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else {
            throw SyncProblem("The game’s files are not on this device.")
        }
        var results: [CollectedFile] = []
        func walk(_ directory: URL, prefix: String) throws {
            let items = try fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { continue }
                let rel = prefix + item.lastPathComponent
                if values.isDirectory == true {
                    try walk(item, prefix: rel + "/")
                } else if values.isRegularFile == true {
                    let blob = try SyncBlob.read(item)
                    results.append(CollectedFile(relativePath: rel, url: item, size: blob.size, sha256: blob.hash))
                }
            }
        }
        try walk(folder, prefix: "")
        guard !results.isEmpty else { throw SyncProblem("No game files found to send.") }
        return results
    }

    /// Sends one payload and returns the TV's note on success.
    private func sendPayload(
        header: TVTransferWire.TransferHeader,
        files: [CollectedFile],
        to tv: DiscoveredAppleTV,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws -> String? {
        guard let tvDeviceID = tv.deviceID, let paired = pairingStore.device(id: tvDeviceID) else {
            throw TVTransferCrypto.CryptoError.unpairedDevice
        }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let wire = TVWireConnection(connection: NWConnection(to: tv.endpoint, using: params), queue: queue)
        defer { wire.cancel() }
        try await wire.start()

        let senderNonce = TVTransferCrypto.randomNonce()
        try await wire.sendJSON(
            kind: .sessionHello,
            TVTransferWire.SessionHello(
                senderID: deviceID,
                senderName: deviceName,
                senderNonce: senderNonce
            )
        )

        let (readyKind, readyBody) = try await wire.receiveFrame()
        guard readyKind == .sessionReady else {
            throw SyncProblem("Apple TV rejected the connection.")
        }
        let ready = try JSONDecoder().decode(TVTransferWire.SessionReady.self, from: readyBody)
        guard ready.paired, let receiverNonce = ready.receiverNonce else {
            pairingStore.remove(id: tvDeviceID)
            throw SyncProblem(ready.message ?? TVTransferCrypto.CryptoError.unpairedDevice.localizedDescription)
        }

        let sessionKey = TVTransferCrypto.deriveSessionKey(
            sharedSecret: paired.sharedSecret,
            senderNonce: senderNonce,
            receiverNonce: receiverNonce
        )
        let headerData = try JSONEncoder().encode(header)
        try await Self.stream(header: headerData, files: files, over: wire, key: sessionKey, onProgress: onProgress)

        let (ackKind, ackBody) = try await wire.receiveFrame()
        guard ackKind == .encryptedFrame else {
            throw SyncProblem("Did not receive transfer confirmation from Apple TV.")
        }
        let ackData = try TVTransferCrypto.open(ackBody, key: sessionKey, direction: 2, counter: 0)
        let ack = try JSONDecoder().decode(TVTransferWire.TransferAck.self, from: ackData)
        guard ack.ok else {
            throw SyncProblem(ack.message ?? "Apple TV could not install the files.")
        }
        return ack.message
    }

    /// Reads, encrypts and sends the header and files off the main thread, reporting progress in whole percents.
    private nonisolated static func stream(
        header: Data,
        files: [CollectedFile],
        over wire: TVWireConnection,
        key: SymmetricKey,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        var counter: UInt64 = 0
        func sendEncrypted(_ plaintext: Data) async throws {
            let sealed = try TVTransferCrypto.seal(plaintext, key: key, direction: 1, counter: counter)
            counter += 1
            try await wire.send(kind: .encryptedFrame, body: sealed)
        }
        try await sendEncrypted(header)

        let totalBytes = max(1, files.reduce(Int64(0)) { $0 + $1.size })
        var sentBytes: Int64 = 0
        var reportedPercent = 0
        for file in files {
            let handle = try FileHandle(forReadingFrom: file.url)
            defer { try? handle.close() }
            var fileSent: Int64 = 0
            while fileSent < file.size {
                try Task.checkCancellation()
                let wanted = Int(min(Int64(TVTransfer.chunkSize), file.size - fileSent))
                let chunk = try autoreleasepool { try handle.read(upToCount: wanted) ?? Data() }
                // The file shrank since it was hashed; the TV would wait forever for the rest.
                guard !chunk.isEmpty else { throw SyncProblem("A file changed while it was being sent. Try again.") }
                try await sendEncrypted(chunk)
                fileSent += Int64(chunk.count)
                sentBytes += Int64(chunk.count)
                let percent = Int(min(100, sentBytes * 100 / totalBytes))
                if percent != reportedPercent {
                    reportedPercent = percent
                    await onProgress(Double(percent) / 100)
                }
            }
        }
    }
}
