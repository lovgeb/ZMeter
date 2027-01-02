import Foundation
#if canImport(Network)
    import Network
#elseif canImport(Glibc)
    import Glibc
#endif

/// Plain-language failure reasons surfaced by a bounded network proxy connectivity probe.
public enum NetworkProxyProbeFailure: Equatable, Sendable {
    case connectionRefused
    case timedOut(seconds: Int)
    case hostUnreachable
    case dnsResolutionFailed
    case invalidPort
    case cancelled
    case failed(String)

    public func localizedDescription(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .connectionRefused:
            L("Proxy unreachable: connection refused.", chinese: chinese)
        case let .timedOut(seconds):
            String(format: L("Proxy timed out after %d s.", chinese: chinese), max(1, seconds))
        case .hostUnreachable:
            L("Proxy unreachable: host could not be reached.", chinese: chinese)
        case .dnsResolutionFailed:
            L("Could not resolve proxy host.", chinese: chinese)
        case .invalidPort:
            L("Proxy URL must include a port between 1 and 65535.", chinese: chinese)
        case .cancelled:
            L("Proxy test cancelled.", chinese: chinese)
        case let .failed(reason):
            if reason.isEmpty {
                L("Proxy unreachable.", chinese: chinese)
            } else {
                String(format: L("Proxy unreachable: %@", chinese: chinese), reason)
            }
        }
    }
}

/// Outcome of a bounded TCP connectivity probe against a validated proxy endpoint.
public enum NetworkProxyProbeResult: Equatable, Sendable {
    case reachable(latencyMilliseconds: Int)
    case unreachable(NetworkProxyProbeFailure)
}

/// UI-facing probe/validation status for the General Settings network proxy editor.
public enum NetworkProxyProbeState: Equatable, Sendable {
    case idle
    case probing
    case reachable(latencyMilliseconds: Int)
    case failed(String)

    public var isProbing: Bool {
        if case .probing = self { return true }
        return false
    }

    public var isError: Bool {
        if case .failed = self { return true }
        return false
    }

    public func reachableLabel(chinese: Bool = prefersChinese) -> String? {
        guard case let .reachable(latencyMs) = self else { return nil }
        return String(format: L("Reachable · %d ms", chinese: chinese), max(1, latencyMs))
    }
}

/// Runs a bounded TCP connectivity probe against a parsed `NetworkProxyEndpoint`
/// without mutating global proxy state or persisting settings.
public enum NetworkProxyProbe {
    public static let defaultTimeout: TimeInterval = 3.0

    public static func probe(
        _ endpoint: NetworkProxyEndpoint,
        timeout: TimeInterval = defaultTimeout
    ) async -> NetworkProxyProbeResult {
        guard !Task.isCancelled else {
            return .unreachable(.cancelled)
        }
        guard (NetworkProxyConfiguration.minPort ... NetworkProxyConfiguration.maxPort).contains(endpoint.port) else {
            return .unreachable(.invalidPort)
        }
        let boundedTimeout = max(0.1, timeout)
        #if canImport(Network)
            return await probeWithNetworkFramework(endpoint, timeout: boundedTimeout)
        #elseif canImport(Glibc)
            return await probeWithPOSIXSockets(endpoint, timeout: boundedTimeout)
        #else
            _ = endpoint
            _ = boundedTimeout
            return .unreachable(.failed("Unsupported platform"))
        #endif
    }

    #if canImport(Network)
        private final class NWProbeCoordinator: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<NetworkProxyProbeResult, Never>?
            private var connection: NWConnection?
            private var timeoutWorkItem: DispatchWorkItem?
            private var finished = false

            func attach(
                continuation: CheckedContinuation<NetworkProxyProbeResult, Never>,
                connection: NWConnection,
                timeoutWorkItem: DispatchWorkItem
            ) {
                lock.lock()
                if finished {
                    lock.unlock()
                    timeoutWorkItem.cancel()
                    connection.cancel()
                    continuation.resume(returning: .unreachable(.cancelled))
                    return
                }
                self.continuation = continuation
                self.connection = connection
                self.timeoutWorkItem = timeoutWorkItem
                lock.unlock()
            }

            func finish(_ result: NetworkProxyProbeResult) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                let activeContinuation = continuation
                let activeConnection = connection
                let activeTimeout = timeoutWorkItem
                continuation = nil
                connection = nil
                timeoutWorkItem = nil
                lock.unlock()

                activeTimeout?.cancel()
                activeConnection?.stateUpdateHandler = nil
                activeConnection?.cancel()
                activeContinuation?.resume(returning: result)
            }
        }

        private static func probeWithNetworkFramework(
            _ endpoint: NetworkProxyEndpoint,
            timeout: TimeInterval
        ) async -> NetworkProxyProbeResult {
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else {
                return .unreachable(.invalidPort)
            }
            let host = NWEndpoint.Host(endpoint.host)
            let connection = NWConnection(host: host, port: nwPort, using: .tcp)
            let queue = DispatchQueue(label: "com.zmeter.proxy.probe", qos: .userInitiated)
            let coordinator = NWProbeCoordinator()
            let startedAt = DispatchTime.now().uptimeNanoseconds
            let timeoutSeconds = max(1, Int(timeout.rounded()))

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let timeoutWorkItem = DispatchWorkItem {
                        coordinator.finish(.unreachable(.timedOut(seconds: timeoutSeconds)))
                    }
                    coordinator.attach(
                        continuation: continuation,
                        connection: connection,
                        timeoutWorkItem: timeoutWorkItem
                    )
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- startedAt
                            let latencyMs = max(1, Int(elapsedNanos / 1_000_000))
                            coordinator.finish(.reachable(latencyMilliseconds: latencyMs))
                        case let .waiting(error), let .failed(error):
                            coordinator.finish(
                                .unreachable(classifyNWError(error, timeoutSeconds: timeoutSeconds))
                            )
                        case .cancelled:
                            coordinator.finish(.unreachable(.cancelled))
                        default:
                            break
                        }
                    }
                    queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)
                    connection.start(queue: queue)
                }
            } onCancel: {
                coordinator.finish(.unreachable(.cancelled))
            }
        }

        private static func classifyNWError(_ error: NWError, timeoutSeconds: Int) -> NetworkProxyProbeFailure {
            switch error {
            case let .posix(code):
                switch code {
                case .ECONNREFUSED:
                    .connectionRefused
                case .ETIMEDOUT:
                    .timedOut(seconds: timeoutSeconds)
                case .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN:
                    .hostUnreachable
                default:
                    .failed(error.localizedDescription)
                }
            case .dns:
                .dnsResolutionFailed
            case .tls:
                .failed(error.localizedDescription)
            @unknown default:
                .failed(error.localizedDescription)
            }
        }
    #elseif canImport(Glibc)
        private static func probeWithPOSIXSockets(
            _ endpoint: NetworkProxyEndpoint,
            timeout: TimeInterval
        ) async -> NetworkProxyProbeResult {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = runPOSIXProbe(endpoint: endpoint, timeout: timeout)
                    continuation.resume(returning: result)
                }
            }
        }

        private static func runPOSIXProbe(
            endpoint: NetworkProxyEndpoint,
            timeout: TimeInterval
        ) -> NetworkProxyProbeResult {
            let startedAt = DispatchTime.now().uptimeNanoseconds
            let timeoutSeconds = max(1, Int(timeout.rounded()))
            var hints = addrinfo()
            hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
            hints.ai_family = AF_UNSPEC

            var resultPtr: UnsafeMutablePointer<addrinfo>?
            let gaiStatus = getaddrinfo(endpoint.host, String(endpoint.port), &hints, &resultPtr)
            guard gaiStatus == 0, let firstAddr = resultPtr else {
                return .unreachable(.dnsResolutionFailed)
            }
            defer { freeaddrinfo(firstAddr) }

            let deadline = Date().addingTimeInterval(timeout)
            var lastFailure: NetworkProxyProbeFailure = .hostUnreachable
            var current: UnsafeMutablePointer<addrinfo>? = firstAddr

            while let info = current {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    return .unreachable(.timedOut(seconds: timeoutSeconds))
                }
                let socketFD = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
                if socketFD >= 0 {
                    let outcome = connectNonBlocking(
                        socketFD: socketFD,
                        info: info.pointee,
                        remaining: remaining,
                        timeoutSeconds: timeoutSeconds,
                        startedAt: startedAt
                    )
                    close(socketFD)
                    switch outcome {
                    case .reachable:
                        return outcome
                    case let .unreachable(failure):
                        lastFailure = failure
                    }
                }
                current = info.pointee.ai_next
            }
            return .unreachable(lastFailure)
        }

        private static func connectNonBlocking(
            socketFD: Int32,
            info: addrinfo,
            remaining: TimeInterval,
            timeoutSeconds: Int,
            startedAt: UInt64
        ) -> NetworkProxyProbeResult {
            let flags = fcntl(socketFD, F_GETFL, 0)
            _ = fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)

            let connectRC = connect(socketFD, info.ai_addr, info.ai_addrlen)
            if connectRC == 0 {
                let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- startedAt
                return .reachable(latencyMilliseconds: max(1, Int(elapsedNanos / 1_000_000)))
            }
            if errno != EINPROGRESS {
                return .unreachable(classifyPOSIXError(errno, timeoutSeconds: timeoutSeconds))
            }

            var pfd = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
            let timeoutMs = Int32(max(1, Int(remaining * 1000)))
            let pollRC = poll(&pfd, 1, timeoutMs)
            if pollRC == 0 {
                return .unreachable(.timedOut(seconds: timeoutSeconds))
            }
            if pollRC < 0 {
                return .unreachable(classifyPOSIXError(errno, timeoutSeconds: timeoutSeconds))
            }

            var sockErr: Int32 = 0
            var sockErrLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &sockErr, &sockErrLen)
            if sockErr == 0 {
                let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- startedAt
                return .reachable(latencyMilliseconds: max(1, Int(elapsedNanos / 1_000_000)))
            }
            return .unreachable(classifyPOSIXError(sockErr, timeoutSeconds: timeoutSeconds))
        }

        private static func classifyPOSIXError(_ code: Int32, timeoutSeconds: Int) -> NetworkProxyProbeFailure {
            switch code {
            case ECONNREFUSED:
                .connectionRefused
            case ETIMEDOUT:
                .timedOut(seconds: timeoutSeconds)
            case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN:
                .hostUnreachable
            default:
                .failed(String(cString: strerror(code)))
            }
        }
    #endif
}
