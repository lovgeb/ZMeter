import Foundation
import Network
import ZMeterCore

/// Live lifecycle status of the opt-in loopback HTTP/MCP server.
enum LocalAPIServerStatus: Equatable, Sendable {
    case stopped
    case starting(port: Int)
    case listening(port: Int)
    case portConflict(port: Int)
    case failed(port: Int, message: String)

    var activePort: Int? {
        switch self {
        case let .listening(port):
            port
        case .stopped, .starting, .portConflict, .failed:
            nil
        }
    }
}

/// Opt-in, read-only HTTP/1.1 & Streamable HTTP MCP listener bound strictly to IPv4 `127.0.0.1`.
/// Socket accept, read, parse, timeout, and send lifecycle stay on the serial control queue, while
/// request routing and response serialization run on a concurrent worker queue without blocking `@MainActor`.
final class LoopbackHTTPServer: @unchecked Sendable {
    private static let maxConcurrentConnections = 32

    private let stateBox: LocalAPIStateBox
    private let responseCache: LocalAPIResponseCache
    private let portFileURL: URL
    private let onStatusChange: @Sendable (LocalAPIServerStatus) -> Void
    private let transport: LoopbackHTTPTransport

    private var configuredPort: Int?
    private var didWritePortFile = false

    init(
        stateBox: LocalAPIStateBox,
        responseCache: LocalAPIResponseCache = LocalAPIResponseCache(),
        portFileURL: URL = LocalAPIPortFile.defaultURL,
        onStatusChange: @escaping @Sendable (LocalAPIServerStatus) -> Void
    ) {
        self.stateBox = stateBox
        self.responseCache = responseCache
        self.portFileURL = portFileURL
        self.onStatusChange = onStatusChange
        transport = LoopbackHTTPTransport(
            configuration: .init(
                queueLabel: "com.zmeter.local-api",
                maxConcurrentConnections: Self.maxConcurrentConnections,
                requestTimeoutSeconds: LocalAPIHTTPConstants.requestTimeoutSeconds,
                workerQueueLabel: "com.zmeter.local-api.worker"
            )
        )
    }

    func start(port rawPort: Int) {
        let port = QuotaDisplaySettings.sanitizeLocalAPIPort(rawPort)
        transport.queue.async { [weak self] in
            self?.startOnQueue(port: port)
        }
    }

    func stop() {
        transport.stop { [weak self] in
            self?.finishStopOnQueue(notify: true)
        }
    }

    /// Synchronous shutdown used during `applicationWillTerminate` to ensure the listener
    /// and port discovery file are cleaned up before process exit.
    func stopSynchronously() {
        transport.stopSynchronously {
            finishStopOnQueue(notify: true)
        }
    }

    private func startOnQueue(port: Int) {
        transport.stopOnQueue()
        finishStopOnQueue(notify: false)
        configuredPort = port
        onStatusChange(.starting(port: port))

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            onStatusChange(.failed(port: port, message: "Invalid port \(port)."))
            return
        }

        let stateBox = stateBox
        let responseCache = responseCache
        let handlers = LoopbackHTTPTransport.Handlers(
            onReady: { [weak self] boundPort in
                self?.handleReady(boundPort: boundPort ?? port)
            },
            onFailure: { [weak self] error in
                self?.handleListenerError(error, port: port)
            },
            onRequest: { request in
                let response = LocalAPIRouter.handle(
                    request,
                    stateBox: stateBox,
                    cache: responseCache,
                    expectedPort: port
                )
                return LoopbackHTTPResponsePayload(response)
            }
        )
        transport.startOnQueue(port: nwPort, handlers: handlers)
    }

    private func finishStopOnQueue(notify: Bool) {
        configuredPort = nil
        if didWritePortFile {
            LocalAPIPortFile.remove(at: portFileURL)
            didWritePortFile = false
        }
        if notify {
            onStatusChange(.stopped)
        }
    }

    private func handleReady(boundPort: Int) {
        configuredPort = boundPort
        do {
            try LocalAPIPortFile.write(port: boundPort, to: portFileURL)
            didWritePortFile = true
        } catch {
            ZMeterLogger.shared.warning(
                "Failed to write local API port file: \(error.localizedDescription)",
                category: "local-api",
                stage: "port-file"
            )
        }
        onStatusChange(.listening(port: boundPort))
    }

    private func handleListenerError(_ error: Error, port: Int) {
        finishStopOnQueue(notify: false)
        if Self.isAddressInUse(error) {
            onStatusChange(.portConflict(port: port))
            return
        }
        onStatusChange(.failed(port: port, message: ZMeterLogger.redact(error.localizedDescription)))
    }

    private static func isAddressInUse(_ error: Error) -> Bool {
        if case let NWError.posix(code) = error {
            return code == .EADDRINUSE
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.EADDRINUSE.rawValue)
    }
}
