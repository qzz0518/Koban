import AppKit
import Foundation
import Network
import Synchronization

/// The one WebSocket to TradingView, kept open for as long as the app runs.
///
/// It reconnects on its own: with backoff (1 s doubling to 30 s) after a
/// failure, at once when the network changes or the Mac wakes, and when it has
/// heard nothing for 45 s (TradingView sends a heartbeat every few seconds, so
/// silence means a dead socket that never reported an error). Everything that
/// lives on the server — quote and chart sessions — dies with the socket, so
/// `onOpen` runs after every connect for the owner to set its sessions up again.
@MainActor
final class Socket {
    var onOpen: () -> Void = {}
    var onMessage: (String, [Any]) -> Void = { _, _ in }
    /// Off-main typed message sink: when set, framing, heartbeat replies, and JSON
    /// decoding stay completely off `@MainActor`.
    var onTypedMessage: (@Sendable (Wire.Message) -> Void)?
    /// Session id used by `onTypedMessage` to skip asset-metadata decoding on live quote ticks.
    var quoteSession: String = ""
    /// The socket went away; every request waiting on it should give up.
    var onDrop: () -> Void = {}
    var onState: (Market.Connection) -> Void = { _ in }

    private static let url = URL(string: "wss://data.tradingview.com/socket.io/websocket?type=chart")!
    private static let silenceLimitNs: UInt64 = 45_000_000_000

    private final class AtomicTimestamp: Sendable {
        private let raw: Atomic<UInt64>
        init(_ initial: UInt64) { self.raw = Atomic(initial) }
        func store(_ v: UInt64) { raw.store(v, ordering: .relaxed) }
        func load() -> UInt64 { raw.load(ordering: .relaxed) }
    }

    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var failures = 0
    private let lastHeardNs = AtomicTimestamp(DispatchTime.now().uptimeNanoseconds)
    private var retry: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var monitor: NWPathMonitor?
    private var pathSeen = false
    private var started = false

    /// True while a socket exists, connected or still opening; sends queue until it opens.
    var isOpen: Bool { task != nil }

    func start() {
        guard !started else { return }
        started = true
        connect()

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.pathChanged(satisfied: satisfied) }
        }
        monitor.start(queue: .global(qos: .utility))
        self.monitor = monitor

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnect() }
        }

        // Check every 15 s (instead of 5 s) to reduce background idle wakeups 3x while staying well under the 45 s limit.
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, self.task != nil else { continue }
                let now = DispatchTime.now().uptimeNanoseconds
                let heard = self.lastHeardNs.load()
                if now > heard && (now - heard) > Self.silenceLimitNs { self.drop() }
            }
        }
    }

    func send(_ method: String, _ params: [Any]) {
        task?.send(.string(Wire.encode(method, params))) { _ in }
    }

    /// Closes the socket and stops reconnecting (TradingView switched off as a source).
    func stop() {
        guard started else { return }
        started = false
        retry?.cancel()
        retry = nil
        watchdog?.cancel()
        watchdog = nil
        monitor?.cancel()
        monitor = nil
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    /// Drops the current socket, if any, and opens a new one right away.
    func reconnect() {
        guard started else { return }
        failures = 0
        close()
        connect()
    }

    private func connect() {
        retry?.cancel()
        retry = nil
        var request = URLRequest(url: Self.url)
        request.setValue("https://www.tradingview.com", forHTTPHeaderField: "Origin")
        let task = HTTP.session.webSocketTask(with: request)
        generation += 1
        self.task = task
        lastHeardNs.store(DispatchTime.now().uptimeNanoseconds)
        onState(failures == 0 ? .connecting : .offline)
        task.resume()
        // Queued by URLSession until the handshake completes.
        send("set_auth_token", ["unauthorized_user_token"])
        onOpen()
        let typedSink = onTypedMessage
        let qSession = quoteSession
        let gen = generation
        let lastHeard = lastHeardNs
        Task.detached(priority: .utility) { [weak self] in
            await Self.receiveLoop(
                socket: self,
                task: task,
                generation: gen,
                lastHeardNs: lastHeard,
                quoteSession: qSession,
                typedSink: typedSink
            )
        }
    }

    private nonisolated static func receiveLoop(
        socket: Socket?,
        task: URLSessionWebSocketTask,
        generation: Int,
        lastHeardNs: AtomicTimestamp,
        quoteSession: String,
        typedSink: (@Sendable (Wire.Message) -> Void)?
    ) async {
        var first = true
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                await MainActor.run {
                    guard let socket, socket.generation == generation else { return }
                    socket.drop()
                }
                return
            }
            lastHeardNs.store(DispatchTime.now().uptimeNanoseconds)
            if first {
                first = false
                let alive = await MainActor.run { () -> Bool in
                    guard let socket, socket.generation == generation else { return false }
                    socket.failures = 0
                    socket.onState(.live)
                    return true
                }
                if !alive { return }
            }
            guard case .string(let text) = message else { continue }
            if let typedSink {
                Wire.forEachPayload(in: text) { payload in
                    if Wire.isHeartbeat(payload) {
                        task.send(.string(Wire.frame(payload))) { _ in }
                    } else if let decoded = Wire.decodeMessage(payload, quoteSession: quoteSession) {
                        typedSink(decoded)
                    }
                }
            } else {
                // Legacy untyped callback path (used by Socket unit/live tests).
                var batch: [(String, [Any])] = []
                Wire.forEachPayload(in: text) { payload in
                    if Wire.isHeartbeat(payload) {
                        task.send(.string(Wire.frame(payload))) { _ in }
                    } else if let decoded = Wire.decode(String(payload)) {
                        batch.append(decoded)
                    }
                }
                if !batch.isEmpty {
                    nonisolated(unsafe) let messages = batch
                    let alive = await MainActor.run { () -> Bool in
                        guard let socket, socket.generation == generation else { return false }
                        for (method, params) in messages {
                            socket.onMessage(method, params)
                        }
                        return true
                    }
                    if !alive { return }
                }
            }
        }
    }

    private func close() {
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        onDrop()
    }

    /// The socket failed or fell silent: retry with backoff.
    private func drop() {
        close()
        failures += 1
        onState(.offline)
        let delay = min(30, pow(2, Double(failures - 1)))
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.task == nil else { return }
            self.connect()
        }
    }

    private func pathChanged(satisfied: Bool) {
        // The monitor reports the current path as soon as it starts; that is not a change.
        guard pathSeen else { pathSeen = true; return }
        // Without a network, keep the backoff retries going rather than trusting
        // the monitor to report the way back.
        if satisfied { reconnect() } else if task != nil { drop() }
    }
}
