import Foundation

public struct ProtocolEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let name: String
    public let detail: String
    public let isError: Bool

    public init(timestamp: Date = Date(), name: String, detail: String, isError: Bool = false) {
        self.timestamp = timestamp
        self.name = name
        self.detail = detail
        self.isError = isError
    }
}

public struct SessionSnapshot: Equatable, Sendable {
    public var isRunning: Bool = false
    public var mode: SessionMode = .send
    public var linkReady: Bool = false
    public var identified: Bool = false
    public var authenticated: Bool = false
    public var activeSentences: [UInt16] = []
    public var packetsAcknowledged: Int = 0
    public var lastError: String? = nil

    public init() {}
}

public enum SessionMode: String, Sendable {
    case probe
    case send
}

public struct SessionConfiguration: Sendable {
    public var mode: SessionMode
    public var intervalSeconds: TimeInterval
    /// 0 means run continuously until stopped manually.
    public var durationSeconds: TimeInterval

    public init(
        mode: SessionMode = .send,
        intervalSeconds: TimeInterval = 1.0,
        durationSeconds: TimeInterval = 0
    ) {
        self.mode = mode
        self.intervalSeconds = max(1.0, intervalSeconds)
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// Thread-safe holder for live target coordinates while a session is streaming.
public final class LiveLocationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TargetLocation

    public init(_ initial: TargetLocation) {
        self.current = initial
    }

    public func get() -> TargetLocation {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func set(_ location: TargetLocation) {
        lock.lock()
        current = location
        lock.unlock()
    }
}

/// Manages the iAP2 location session on a local virtual accessory endpoint.
public final class AccessoryLocationSession {
    public typealias EventCallback = @Sendable (ProtocolEvent) -> Void
    public typealias SnapshotCallback = @Sendable (SessionSnapshot) -> Void

    private static let queue = DispatchQueue(label: "dev.catloc.ios.accessory.session", qos: .userInitiated)
    private let stateLock = NSLock()
    private var cancelled = false
    private var activeTransport: RLVirtualAccessoryTransport?
    private var activeLink: IAP2Link?

    public let locationBox: LiveLocationBox
    private let onEvent: EventCallback
    private let onSnapshot: SnapshotCallback
    private let onSubscriptionRestarted: (@Sendable () -> Void)?

    public init(
        initialLocation: TargetLocation,
        onEvent: @escaping EventCallback,
        onSnapshot: @escaping SnapshotCallback,
        onSubscriptionRestarted: (@Sendable () -> Void)? = nil
    ) {
        self.locationBox = LiveLocationBox(initialLocation)
        self.onEvent = onEvent
        self.onSnapshot = onSnapshot
        self.onSubscriptionRestarted = onSubscriptionRestarted
    }

    public static func verifyConnection() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let transport = try RLVirtualAccessoryTransport(eventHandler: nil)
                    defer { transport.close() }
                    try IAP2Link(socket: transport.socket).handshake()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func start(configuration: SessionConfiguration, mfiSigner: RLMFiSigner) {
        resetCancellation()
        Self.queue.async { [weak self] in
            self?.runOverLocalAccessory(configuration: configuration, mfiSigner: mfiSigner)
        }
    }

    public func stop() {
        stateLock.lock()
        cancelled = true
        let link = activeLink
        let transport = activeTransport
        stateLock.unlock()

        link?.close()
        transport?.close()
    }

    private func resetCancellation() {
        stateLock.lock()
        cancelled = false
        stateLock.unlock()
    }

    private func isCancelled() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    private func emitEvent(_ name: String, details: [String: Any] = [:], isError: Bool = false) {
        var payload = details
        payload["event"] = name
        let detailText: String
        if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let str = String(data: jsonData, encoding: .utf8) {
            detailText = str
        } else {
            detailText = "{\"event\":\"\(name)\"}"
        }
        onEvent(ProtocolEvent(name: name, detail: detailText, isError: isError))
    }

    private enum SocketRunOutcome {
        case completed(packetCount: Int)
        case recoverableError(String, didSendPackets: Bool, packetCount: Int)
        case fatalError(String)
    }

    private func sleepCancellable(_ seconds: TimeInterval, deadline: CFAbsoluteTime?) {
        let end = CFAbsoluteTimeGetCurrent() + seconds
        while !isCancelled() {
            let now = CFAbsoluteTimeGetCurrent()
            if now >= end { return }
            if let deadline, now >= deadline { return }
            let slice = min(0.1, end - now)
            Thread.sleep(forTimeInterval: max(0.01, slice))
        }
    }

    private func runOverLocalAccessory(configuration: SessionConfiguration, mfiSigner: RLMFiSigner) {
        let deadline = configuration.durationSeconds > 0
            ? CFAbsoluteTimeGetCurrent() + configuration.durationSeconds : nil
        var snapshot = SessionSnapshot()
        snapshot.mode = configuration.mode
        snapshot.isRunning = true
        var reconnectAttempt = 0

        while !isCancelled(), deadline.map({ CFAbsoluteTimeGetCurrent() < $0 }) ?? true {
            let reason: String
            do {
                let transport = try RLVirtualAccessoryTransport { [weak self] event, details in
                    self?.emitEvent(event, details: details)
                }
                stateLock.lock()
                activeTransport = transport
                let wasCancelled = cancelled
                stateLock.unlock()
                defer {
                    transport.close()
                    stateLock.lock()
                    activeTransport = nil
                    stateLock.unlock()
                }
                if wasCancelled { break }

                snapshot.lastError = nil
                let outcome = runOnSocket(
                    socket: transport.socket,
                    configuration: configuration,
                    mfiSigner: mfiSigner,
                    initialSnapshot: snapshot,
                    overallDeadline: deadline,
                    keepRunningOnExit: true
                )
                switch outcome {
                case .completed(let count):
                    snapshot.packetsAcknowledged = count
                    snapshot.isRunning = false
                    onSnapshot(snapshot)
                    return
                case .fatalError(let message):
                    snapshot.lastError = message
                    snapshot.isRunning = false
                    onSnapshot(snapshot)
                    return
                case .recoverableError(let message, let didSend, let count):
                    snapshot.packetsAcknowledged = count
                    if didSend { reconnectAttempt = 0 }
                    reason = message
                }
            } catch {
                let failure = error as NSError
                if failure.domain == "dev.catloc.ios.virtual-accessory" && failure.code == 2 {
                    snapshot.lastError = error.localizedDescription
                    break
                }
                reason = error.localizedDescription
            }

            if isCancelled() { break }
            if configuration.mode == .probe {
                snapshot.lastError = reason
                break
            }

            reconnectAttempt += 1
            let delay = min(5.0, pow(1.5, Double(reconnectAttempt - 1)))
            snapshot.lastError = String(format: L("本机外设连接中断，%@ 秒后重试"), String(format: "%.1f", delay))
            onSnapshot(snapshot)
            emitEvent("virtual_accessory_reconnecting", details: ["reason": reason, "delay_s": delay], isError: true)
            sleepCancellable(delay, deadline: deadline)
        }

        snapshot.isRunning = false
        if isCancelled() { snapshot.lastError = nil }
        if let error = snapshot.lastError {
            emitEvent("virtual_accessory_error", details: ["detail": error], isError: true)
        }
        onSnapshot(snapshot)
    }

    @discardableResult
    private func runOnSocket(
        socket: RLTLSSocket,
        configuration: SessionConfiguration,
        mfiSigner: RLMFiSigner,
        initialSnapshot: SessionSnapshot,
        overallDeadline: CFAbsoluteTime? = nil,
        keepRunningOnExit: Bool = false
    ) -> SocketRunOutcome {
        var snapshot = initialSnapshot
        snapshot.isRunning = true
        snapshot.mode = configuration.mode
        let initialPacketCount = snapshot.packetsAcknowledged
        onSnapshot(snapshot)

        let link = IAP2Link(socket: socket) { [weak self] event, details in
            self?.emitEvent(event, details: details)
        }

        stateLock.lock()
        activeLink = link
        stateLock.unlock()

        defer {
            link.close()
            stateLock.lock()
            activeLink = nil
            stateLock.unlock()
        }

        do {
            try link.handshake()
            snapshot.linkReady = true
            onSnapshot(snapshot)

            let startTime = CFAbsoluteTimeGetCurrent()
            let deadline: CFAbsoluteTime? = overallDeadline ?? (
                configuration.durationSeconds > 0
                    ? startTime + configuration.durationSeconds
                    : nil
            )

            var activeSentences = Set<UInt16>()
            var lastSent: [UInt16: CFAbsoluteTime] = [:]
            var minIntervals: [UInt16: TimeInterval] = [:]
            var sawLocationStopped = false

            while !isCancelled() {
                let now = CFAbsoluteTimeGetCurrent()
                if let deadline, now >= deadline {
                    break
                }

                var pollSlice: TimeInterval = 0.25
                if configuration.mode == .send,
                   snapshot.identified,
                   snapshot.authenticated,
                   !activeSentences.isEmpty {
                    let nextDue = activeSentences.map { id -> CFAbsoluteTime in
                        let last = lastSent[id] ?? -.infinity
                        let required = max(configuration.intervalSeconds, minIntervals[id] ?? 0.25)
                        return last.isFinite ? (last + required) : now
                    }.min() ?? (now + 0.25)
                    pollSlice = min(pollSlice, max(0.01, nextDue - now))
                }
                if let deadline {
                    pollSlice = min(pollSlice, max(0.01, deadline - now))
                }

                if let message = try link.receive(timeout: pollSlice) {
                    let fields = try RLIAP2Parameter.parseParameters(from: message.body)
                    emitEvent("message", details: [
                        "identifier": String(format: "0x%04x", message.identifier),
                        "parameters": fields.map { ["id": Int($0.identifier), "bytes": $0.data.count] },
                    ])

                    switch message.identifier {
                    case 0x1D00: // StartIdentification
                        let idMsg = try NMEAGenerator.identificationMessage()
                        try link.send(idMsg)

                    case 0x1D02: // IdentificationAccepted
                        snapshot.identified = true
                        onSnapshot(snapshot)
                        emitEvent("identification_accepted")

                    case 0x1D03: // IdentificationRejected
                        let rejectedIds = fields.map { Int($0.identifier) }
                        throw IAP2LinkError.protocolError("Identification rejected: \(rejectedIds)")

                    case 0xAA00: // RequestAuthenticationCertificate
                        let certBody = RLIAP2Parameter.encode(0, data: mfiSigner.certificateContainerData)
                        try link.send(RLIAP2Message(identifier: 0xAA01, body: certBody))

                    case 0xAA02: // RequestAuthenticationChallengeResponse
                        let challenges = fields.filter { $0.identifier == 0 }.map(\.data)
                        guard challenges.count == 1 else {
                            throw IAP2LinkError.protocolError("Invalid authentication challenge parameters")
                        }
                        let signature = try mfiSigner.signChallenge(challenges[0])
                        let sigBody = RLIAP2Parameter.encode(0, data: signature)
                        try link.send(RLIAP2Message(identifier: 0xAA03, body: sigBody))

                    case 0xAA05: // AuthenticationSucceeded
                        snapshot.authenticated = true
                        snapshot.lastError = nil
                        onSnapshot(snapshot)
                        emitEvent("authentication_succeeded")

                    case 0xAA04: // AuthenticationFailed
                        throw IAP2LinkError.protocolError("Accessory authentication failed (0xAA04)")

                    case 0xFFFA: // StartLocationInformation
                        activeSentences = Set(
                            fields
                                .filter { ($0.identifier == 1 || $0.identifier == 2) && $0.data.isEmpty }
                                .map(\.identifier)
                        )
                        minIntervals.removeAll()
                        var minIntervalsMsLog: [String: Int] = [:]
                        for field in fields where (field.identifier == 0x8001 || field.identifier == 0x8002) && field.data.count == 4 {
                            let ms = field.data.withUnsafeBytes { ptr -> UInt32 in
                                let raw = ptr.load(as: UInt32.self)
                                return UInt32(bigEndian: raw)
                            }
                            let sid = field.identifier - 0x8000
                            minIntervals[sid] = max(0.2, Double(ms) / 1000.0)
                            minIntervalsMsLog["\(sid)"] = Int(ms)
                        }
                        lastSent.removeAll()
                        snapshot.activeSentences = activeSentences.sorted()
                        onSnapshot(snapshot)
                        emitEvent("location_requested", details: [
                            "sentences": snapshot.activeSentences.map(Int.init),
                            "min_intervals_ms": minIntervalsMsLog,
                        ])
                        if sawLocationStopped {
                            sawLocationStopped = false
                            onSubscriptionRestarted?()
                        }

                    case 0xFFFC: // StopLocationInformation
                        sawLocationStopped = true
                        activeSentences.removeAll()
                        snapshot.activeSentences = []
                        onSnapshot(snapshot)
                        emitEvent("location_stopped")

                    default:
                        break
                    }
                }

                if configuration.mode == .send,
                   snapshot.identified,
                   snapshot.authenticated,
                   !activeSentences.isEmpty,
                   !isCancelled() {
                    let tickNow = CFAbsoluteTimeGetCurrent()
                    let target = locationBox.get()
                    let due = activeSentences.sorted().filter { id in
                        let last = lastSent[id] ?? -.infinity
                        let required = max(configuration.intervalSeconds, minIntervals[id] ?? 0.25)
                        return tickNow - last >= required
                    }
                    if !due.isEmpty {
                        let sentenceMap = try NMEAGenerator.locationSentences(for: target)
                        let outgoing = due.compactMap { sentenceMap[$0] }
                        let locMsg = try NMEAGenerator.locationMessage(sentences: outgoing)
                        try link.send(locMsg)

                        for id in due {
                            lastSent[id] = tickNow
                        }
                        snapshot.packetsAcknowledged += 1
                        snapshot.lastError = nil
                        onSnapshot(snapshot)

                        if snapshot.packetsAcknowledged == 1 || snapshot.packetsAcknowledged % 10 == 0 {
                            emitEvent("location_link_acknowledged", details: [
                                "count": snapshot.packetsAcknowledged,
                                "lat": String(format: "%.6f", target.latitude),
                                "lon": String(format: "%.6f", target.longitude),
                            ])
                        }
                    }
                }
            }

            emitEvent("finished", details: [
                "identified": snapshot.identified,
                "authenticated": snapshot.authenticated,
                "location_packets_acknowledged": snapshot.packetsAcknowledged,
            ])
            if !keepRunningOnExit {
                snapshot.isRunning = false
                onSnapshot(snapshot)
            }
            return .completed(packetCount: snapshot.packetsAcknowledged)
        } catch {
            if isCancelled() {
                emitEvent("stopped", details: ["reason": "user_cancelled"])
                if !keepRunningOnExit {
                    snapshot.isRunning = false
                    onSnapshot(snapshot)
                }
                return .completed(packetCount: snapshot.packetsAcknowledged)
            }
            let message = error.localizedDescription
            let isFatal = message.contains("0xAA04") || message.contains("Identification rejected")
            if isFatal || !keepRunningOnExit {
                snapshot.lastError = message
                emitEvent("error", details: ["detail": message], isError: true)
                snapshot.isRunning = false
                onSnapshot(snapshot)
                return isFatal ? .fatalError(message) : .recoverableError(
                    message,
                    didSendPackets: snapshot.packetsAcknowledged > initialPacketCount,
                    packetCount: snapshot.packetsAcknowledged
                )
            }
            return .recoverableError(
                message,
                didSendPackets: snapshot.packetsAcknowledged > initialPacketCount,
                packetCount: snapshot.packetsAcknowledged
            )
        }
    }
}
