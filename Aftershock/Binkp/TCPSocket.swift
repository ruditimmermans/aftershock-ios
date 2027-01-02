//
//  TCPSocket.swift
//  Aftershock
//
//  TCP socket transport for Binkp supporting IPv6 & IPv4 (via Network.framework NWConnection
//  on Apple platforms with RFC 8305 Happy Eyeballs, NAT64/DNS64, and bracketed IPv6 literals,
//  plus a POSIX BSD socket fallback on non-Apple platforms), timeouts, and cancellation.
//

import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum BinkpTransportError: Error, LocalizedError {
    case dnsResolutionFailed(host: String, details: String)
    case connectionFailed(host: String, port: Int, details: String)
    case timeout
    case connectionClosed
    case cancelled
    case protocolError(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .dnsResolutionFailed(let host, let details):
            return String(format: NSLocalizedString("Cannot resolve host '%@': %@", comment: ""), host, details)
        case .connectionFailed(let host, let port, let details):
            return String(format: NSLocalizedString("Failed to connect to %@:%d — %@", comment: ""), host, port, details)
        case .timeout:
            return NSLocalizedString("Connection timed out", comment: "")
        case .connectionClosed:
            return NSLocalizedString("Remote host closed the connection", comment: "")
        case .cancelled:
            return NSLocalizedString("Poll cancelled by user", comment: "")
        case .protocolError(let msg):
            return String(format: NSLocalizedString("Binkp protocol error: %@", comment: ""), msg)
        case .ioError(let msg):
            return String(format: NSLocalizedString("Socket I/O error: %@", comment: ""), msg)
        }
    }
}

/// Abstract transport interface used by `BinkpClient` (enables unit testing with mock servers).
public protocol BinkpTransport: AnyObject {
    func connect(host: String, port: Int, timeout: TimeInterval) throws
    func connect(host: String, port: Int, timeout: TimeInterval, allowIPv6: Bool) throws
    func writeFrame(_ frame: BinkpFrame, timeout: TimeInterval) throws
    func readFrame(timeout: TimeInterval) throws -> BinkpFrame
    func hasReadableData(timeoutMs: Int32) throws -> Bool
    func close()
    func cancel()
}

public extension BinkpTransport {
    func connect(host: String, port: Int, timeout: TimeInterval, allowIPv6: Bool) throws {
        try connect(host: host, port: port, timeout: timeout)
    }
}

/// TCP socket implementation of `BinkpTransport` supporting IPv6 and IPv4.
public final class BinkpTCPSocket: BinkpTransport {

    public let ipv6Enabled: Bool

    public struct ParsedEndpoint: Equatable {
        public let connectHost: String
        public let displayHost: String
        public let port: Int
    }

    /// Normalizes a hostname, IPv4 address, bare IPv6 literal (`2001:db8::1`, `fe80::1%en0`),
    /// bracketed IPv6 literal (`[2001:db8::1]`), or `host:port` / `[ipv6]:port` target.
    public static func parseEndpoint(host: String, defaultPort: Int) -> ParsedEndpoint? {
        guard (1...65535).contains(defaultPort) else { return nil }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }

        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let insideStart = trimmed.index(after: trimmed.startIndex)
            let inside = String(trimmed[insideStart..<closeIdx])
            guard !inside.isEmpty, inside.contains(":"), !inside.contains("["), isIPv6Literal(inside) else {
                return nil
            }
            let remainder = trimmed[trimmed.index(after: closeIdx)...]
            if remainder.isEmpty {
                return ParsedEndpoint(connectHost: inside, displayHost: "[\(inside)]", port: defaultPort)
            }
            guard remainder.hasPrefix(":") else { return nil }
            let portStr = String(remainder.dropFirst())
            guard !portStr.isEmpty,
                  portStr.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsedPort = Int(portStr),
                  (1...65535).contains(parsedPort) else {
                return nil
            }
            return ParsedEndpoint(connectHost: inside, displayHost: "[\(inside)]", port: parsedPort)
        }

        if trimmed.contains("[") || trimmed.contains("]") {
            return nil
        }

        let colonCount = trimmed.reduce(0) { $0 + ($1 == ":" ? 1 : 0) }
        if colonCount == 0 {
            return ParsedEndpoint(connectHost: trimmed, displayHost: trimmed, port: defaultPort)
        } else if colonCount == 1 {
            guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
            let hostPart = String(trimmed[..<colonIdx])
            let portPart = String(trimmed[trimmed.index(after: colonIdx)...])
            guard !hostPart.isEmpty,
                  !portPart.isEmpty,
                  portPart.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let parsedPort = Int(portPart),
                  (1...65535).contains(parsedPort) else {
                return nil
            }
            return ParsedEndpoint(connectHost: hostPart, displayHost: hostPart, port: parsedPort)
        } else {
            guard isIPv6Literal(trimmed) else { return nil }
            return ParsedEndpoint(connectHost: trimmed, displayHost: "[\(trimmed)]", port: defaultPort)
        }
    }

    /// Formats a host and port cleanly for logs/alerts (wrapping bare IPv6 literals in brackets).
    public static func resolveDisplayEndpoint(host: String, port: Int) -> (host: String, port: Int) {
        if let parsed = parseEndpoint(host: host, defaultPort: port) {
            return (parsed.displayHost, parsed.port)
        }
        return (host.trimmingCharacters(in: .whitespacesAndNewlines), port)
    }

    /// Returns true if the supplied host string represents an IPv6 address literal.
    public static func isIPv6Literal(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare: String
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            bare = String(trimmed.dropFirst().dropLast())
        } else {
            bare = trimmed
        }
        guard !bare.isEmpty else { return false }

        let parts = bare.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        let base: String
        if parts.count == 2 {
            let scope = parts[1]
            guard !scope.isEmpty, scope.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                return false
            }
            base = String(parts[0])
        } else {
            base = bare
        }

        #if canImport(Network)
        if IPv6Address(bare) != nil {
            return true
        }
        #endif
        var addr = in6_addr()
        return base.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    private func errnoString(_ code: Int32) -> String {
        if let ptr = strerror(code) {
            return String(cString: ptr)
        }
        return "errno \(code)"
    }

    private func remainingMilliseconds(untilUptime deadline: TimeInterval) -> Int32 {
        let remainingSec = deadline - ProcessInfo.processInfo.systemUptime
        if !remainingSec.isFinite || remainingSec <= 0 {
            return 0
        }
        let ms = remainingSec * 1000.0
        if ms >= Double(Int32.max) {
            return Int32.max
        }
        return Int32(ms)
    }

    public func writeFrame(_ frame: BinkpFrame, timeout: TimeInterval) throws {
        let encoded = frame.encode()
        try writeAll(encoded, timeout: timeout)
    }

    public func readFrame(timeout: TimeInterval) throws -> BinkpFrame {
        let headerBytes = try readExact(count: 2, timeout: timeout)
        guard let header = BinkpFrame.decodeHeader(headerBytes) else {
            throw BinkpTransportError.protocolError(NSLocalizedString("Invalid frame header", comment: ""))
        }
        let payload = header.length > 0 ? try readExact(count: header.length, timeout: timeout) : Data()
        guard let frame = BinkpFrame.decode(isCommand: header.isCommand, payload: payload) else {
            throw BinkpTransportError.protocolError(NSLocalizedString("Unknown or empty Binkp command frame", comment: ""))
        }
        return frame
    }

    public func connect(host: String, port: Int, timeout: TimeInterval) throws {
        try connect(host: host, port: port, timeout: timeout, allowIPv6: ipv6Enabled)
    }

    #if canImport(Network)

    private final class PendingSendState {
        var completed = false
        var error: NWError?
    }

    private let networkQueue = DispatchQueue(label: "com.asvcorp.Aftershock.BinkpSocket")
    private let condition = NSCondition()
    private var connection: NWConnection?
    private var connectionGeneration: UInt64 = 0
    private var cancelledFlag = false
    private var closedFlag = false
    private var isReady = false
    private var connectError: BinkpTransportError?
    private var lastWaitingError: NWError?
    private var lastPathWasLocalNetworkDenied = false
    private var readBuffer = Data()
    private var readOffset = 0
    private var eofReached = false
    private var streamError: BinkpTransportError?

    public init(ipv6Enabled: Bool = true) {
        self.ipv6Enabled = ipv6Enabled
    }

    deinit {
        close()
    }

    public func cancel() {
        condition.lock()
        cancelledFlag = true
        let currentConn = connection
        condition.broadcast()
        condition.unlock()

        currentConn?.forceCancel()
    }

    public func close() {
        condition.lock()
        closedFlag = true
        connectionGeneration &+= 1
        let currentConn = connection
        connection = nil
        readBuffer.removeAll(keepingCapacity: false)
        readOffset = 0
        eofReached = false
        condition.broadcast()
        condition.unlock()

        currentConn?.cancel()
    }

    public func connect(host: String, port: Int, timeout: TimeInterval, allowIPv6: Bool) throws {
        guard let endpoint = BinkpTCPSocket.parseEndpoint(host: host, defaultPort: port),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else {
            throw BinkpTransportError.connectionFailed(
                host: host,
                port: port,
                details: NSLocalizedString("unable to establish TCP connection", comment: "")
            )
        }

        if !allowIPv6 && BinkpTCPSocket.isIPv6Literal(endpoint.connectHost) {
            throw BinkpTransportError.connectionFailed(
                host: endpoint.displayHost,
                port: endpoint.port,
                details: NSLocalizedString("IPv6 connections are disabled in Settings", comment: "")
            )
        }

        close()

        let parsedIPv6 = IPv6Address(endpoint.connectHost)
        let isTargetIPv6 = (parsedIPv6 != nil) || BinkpTCPSocket.isIPv6Literal(endpoint.connectHost)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        if let ipOptions = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            if !allowIPv6 {
                ipOptions.version = .v4
            } else if isTargetIPv6, !(parsedIPv6?.isIPv4Mapped ?? false) {
                ipOptions.version = .v6
            } else {
                ipOptions.version = .any
            }
        }

        let nwHost: NWEndpoint.Host
        if let ipv6 = parsedIPv6 {
            nwHost = .ipv6(ipv6)
        } else if let ipv4 = IPv4Address(endpoint.connectHost) {
            nwHost = .ipv4(ipv4)
        } else {
            nwHost = NWEndpoint.Host(endpoint.connectHost)
        }
        let conn = NWConnection(host: nwHost, port: nwPort, using: parameters)

        condition.lock()
        cancelledFlag = false
        closedFlag = false
        isReady = false
        connectError = nil
        lastWaitingError = nil
        lastPathWasLocalNetworkDenied = false
        readBuffer.removeAll(keepingCapacity: false)
        readOffset = 0
        eofReached = false
        streamError = nil
        connectionGeneration &+= 1
        let gen = connectionGeneration
        self.connection = conn
        condition.unlock()

        conn.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.connectionGeneration == gen else { return }
            if #available(iOS 14.2, *) {
                self.lastPathWasLocalNetworkDenied = (path.unsatisfiedReason == .localNetworkDenied)
            }
        }

        conn.stateUpdateHandler = { [weak self] newState in
            guard let self = self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard self.connectionGeneration == gen else { return }

            switch newState {
            case .ready:
                self.isReady = true
                self.lastWaitingError = nil
                self.lastPathWasLocalNetworkDenied = false
                self.condition.broadcast()

            case .waiting(let error):
                self.lastWaitingError = error
                if #available(iOS 14.2, *) {
                    if let path = conn.currentPath {
                        self.lastPathWasLocalNetworkDenied = (path.unsatisfiedReason == .localNetworkDenied)
                    }
                }
                if let terminal = self.terminalErrorIfUnrecoverableWaiting(
                    error,
                    connection: conn,
                    displayHost: endpoint.displayHost,
                    port: endpoint.port
                ) {
                    self.connectError = terminal
                    self.condition.broadcast()
                }

            case .failed(let error):
                if !self.isReady && self.connectError == nil {
                    var localNetworkDenied = self.lastPathWasLocalNetworkDenied
                    if #available(iOS 14.2, *) {
                        localNetworkDenied = localNetworkDenied || (conn.currentPath?.unsatisfiedReason == .localNetworkDenied)
                    }
                    if localNetworkDenied {
                        self.connectError = .connectionFailed(
                            host: endpoint.displayHost,
                            port: endpoint.port,
                            details: NSLocalizedString("Local network access denied — allow Local Network in iOS Settings", comment: "")
                        )
                    } else {
                        self.connectError = self.mapConnectError(
                            error,
                            host: endpoint.displayHost,
                            port: endpoint.port
                        )
                    }
                }
                self.eofReached = true
                if self.streamError == nil {
                    self.streamError = self.mapIOError(error)
                }
                self.condition.broadcast()

            case .cancelled:
                self.eofReached = true
                if !self.isReady && self.connectError == nil {
                    self.connectError = self.cancelledFlag
                        ? BinkpTransportError.cancelled
                        : BinkpTransportError.connectionClosed
                }
                self.condition.broadcast()

            case .setup, .preparing:
                break

            @unknown default:
                break
            }
        }

        scheduleReceive(conn, generation: gen)
        conn.start(queue: networkQueue)

        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)

        condition.lock()
        while !isReady {
            if cancelledFlag {
                condition.unlock()
                cancel()
                throw BinkpTransportError.cancelled
            }
            if let err = connectError {
                condition.unlock()
                close()
                throw err
            }
            if closedFlag || connectionGeneration != gen {
                condition.unlock()
                throw BinkpTransportError.connectionClosed
            }

            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                let err: BinkpTransportError
                if lastPathWasLocalNetworkDenied {
                    err = .connectionFailed(
                        host: endpoint.displayHost,
                        port: endpoint.port,
                        details: NSLocalizedString("Local network access denied — allow Local Network in iOS Settings", comment: "")
                    )
                } else if let waitingErr = lastWaitingError {
                    err = mapConnectError(waitingErr, host: endpoint.displayHost, port: endpoint.port)
                } else {
                    err = .connectionFailed(
                        host: endpoint.displayHost,
                        port: endpoint.port,
                        details: NSLocalizedString("timed out", comment: "")
                    )
                }
                condition.unlock()
                close()
                throw err
            }

            condition.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.25)))
        }
        if cancelledFlag {
            condition.unlock()
            cancel()
            throw BinkpTransportError.cancelled
        }
        condition.unlock()
    }

    public func hasReadableData(timeoutMs: Int32) throws -> Bool {
        condition.lock()
        defer { condition.unlock() }

        if cancelledFlag { throw BinkpTransportError.cancelled }
        if closedFlag || connection == nil { throw BinkpTransportError.connectionClosed }

        if (readBuffer.count - readOffset) > 0 || eofReached || streamError != nil {
            return true
        }
        if timeoutMs <= 0 {
            return false
        }

        let deadline = ProcessInfo.processInfo.systemUptime + (TimeInterval(timeoutMs) / 1000.0)
        while true {
            if cancelledFlag { throw BinkpTransportError.cancelled }
            if closedFlag || connection == nil { throw BinkpTransportError.connectionClosed }
            if (readBuffer.count - readOffset) > 0 || eofReached || streamError != nil {
                return true
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                return false
            }
            condition.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.25)))
        }
    }

    private func scheduleReceive(_ conn: NWConnection, generation gen: UInt64) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var shouldContinue = false

            self.condition.lock()
            if self.connectionGeneration == gen && !self.closedFlag {
                if let data = data, !data.isEmpty {
                    self.readBuffer.append(data)
                }
                if isComplete {
                    self.eofReached = true
                }
                if let error = error {
                    self.streamError = self.mapIOError(error)
                }
                shouldContinue = !isComplete && error == nil && !self.cancelledFlag
                self.condition.broadcast()
            }
            self.condition.unlock()

            if shouldContinue {
                self.scheduleReceive(conn, generation: gen)
            }
        }
    }

    private func writeAll(_ data: Data, timeout: TimeInterval) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)

        condition.lock()
        if cancelledFlag {
            condition.unlock()
            throw BinkpTransportError.cancelled
        }
        guard !closedFlag, let conn = connection else {
            condition.unlock()
            throw BinkpTransportError.connectionClosed
        }
        if data.isEmpty {
            condition.unlock()
            return
        }
        let gen = connectionGeneration
        condition.unlock()

        let sendState = PendingSendState()
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            self.condition.lock()
            sendState.error = error
            sendState.completed = true
            self.condition.broadcast()
            self.condition.unlock()
        })

        condition.lock()
        defer { condition.unlock() }

        while !sendState.completed {
            if cancelledFlag {
                throw BinkpTransportError.cancelled
            }
            if closedFlag || connectionGeneration != gen {
                throw BinkpTransportError.connectionClosed
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                throw BinkpTransportError.timeout
            }
            condition.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.25)))
        }

        if cancelledFlag {
            throw BinkpTransportError.cancelled
        }
        if let error = sendState.error {
            throw mapIOError(error)
        }
    }

    private func readExact(count: Int, timeout: TimeInterval) throws -> Data {
        if count == 0 { return Data() }
        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)

        condition.lock()
        defer { condition.unlock() }

        while true {
            if cancelledFlag {
                throw BinkpTransportError.cancelled
            }
            if closedFlag {
                throw BinkpTransportError.connectionClosed
            }
            let available = readBuffer.count - readOffset
            if available >= count {
                let start = readBuffer.startIndex + readOffset
                let end = start + count
                let chunk = Data(readBuffer[start..<end])
                readOffset += count
                if readOffset == readBuffer.count {
                    readBuffer.removeAll(keepingCapacity: true)
                    readOffset = 0
                } else if readOffset >= 65536 {
                    readBuffer.removeSubrange(readBuffer.startIndex..<(readBuffer.startIndex + readOffset))
                    readOffset = 0
                }
                return chunk
            }
            if let err = streamError {
                throw err
            }
            if eofReached {
                throw BinkpTransportError.connectionClosed
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                throw BinkpTransportError.timeout
            }
            condition.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.25)))
        }
    }

    private func terminalErrorIfUnrecoverableWaiting(
        _ error: NWError,
        connection: NWConnection,
        displayHost: String,
        port: Int
    ) -> BinkpTransportError? {
        if #available(iOS 14.2, *) {
            if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                return nil
            }
        }

        let pathSatisfied = (connection.currentPath?.status ?? .satisfied) == .satisfied

        switch error {
        case .dns(let dnsCode):
            // -65570 = kDNSServiceErr_PolicyDenied (Local Network permission / policy wait)
            if dnsCode == -65570 {
                return nil
            }
            if pathSatisfied {
                return .dnsResolutionFailed(host: displayHost, details: nwErrorDetails(error))
            }
            return nil

        case .posix(let code):
            // Only fail fast during .waiting for active peer/loopback refusals on a satisfied path.
            // Path-unavailability errors (ENETUNREACH, EHOSTUNREACH, EADDRNOTAVAIL, ENETDOWN) can
            // occur transiently for IPv6 global unicast addresses on local subnets (Local Network
            // Privacy) or while Network.framework brings up an IPv6-capable path (such as cellular
            // when Wi-Fi is IPv4-only).
            if pathSatisfied && (code == .ECONNREFUSED || code == .ECONNRESET || code == .ECONNABORTED) {
                return .connectionFailed(host: displayHost, port: port, details: nwErrorDetails(error))
            }
            return nil

        default:
            return nil
        }
    }

    private func mapConnectError(_ error: NWError, host: String, port: Int) -> BinkpTransportError {
        switch error {
        case .dns:
            return .dnsResolutionFailed(host: host, details: nwErrorDetails(error))
        case .posix(let code):
            if code == .ECANCELED && cancelledFlag {
                return .cancelled
            }
            return .connectionFailed(host: host, port: port, details: nwErrorDetails(error))
        default:
            return .connectionFailed(host: host, port: port, details: nwErrorDetails(error))
        }
    }

    private func mapIOError(_ error: NWError) -> BinkpTransportError {
        if cancelledFlag {
            return .cancelled
        }
        switch error {
        case .posix(let code):
            if code == .ECANCELED {
                return .cancelled
            }
            if code == .ECONNRESET || code == .EPIPE || code == .ENOTCONN {
                return .connectionClosed
            }
            if code == .ETIMEDOUT {
                return .timeout
            }
            return .ioError(errnoString(code.rawValue))
        default:
            return .ioError(nwErrorDetails(error))
        }
    }

    private func nwErrorDetails(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            return errnoString(code.rawValue)
        case .dns(let dnsCode):
            if dnsCode == -65554, let gaiPtr = gai_strerror(EAI_NONAME) {
                return String(cString: gaiPtr)
            }
            let desc = error.localizedDescription
            if !desc.isEmpty && !desc.contains("NWError error") {
                return desc
            }
            return "DNS error \(dnsCode)"
        case .tls(let status):
            let desc = error.localizedDescription
            return desc.isEmpty ? "TLS error \(status)" : desc
        @unknown default:
            return error.localizedDescription
        }
    }

    #else

    private static let ignoreSigPipeOnce: Void = {
        _ = signal(SIGPIPE, SIG_IGN)
    }()

    private var fd: Int32 = -1
    private let lock = NSLock()
    private var cancelledFlag = false

    public init(ipv6Enabled: Bool = true) {
        self.ipv6Enabled = ipv6Enabled
        _ = BinkpTCPSocket.ignoreSigPipeOnce
    }

    deinit {
        close()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    public func cancel() {
        lock.lock()
        cancelledFlag = true
        let currentFd = fd
        lock.unlock()
        // Wake up any blocked poll/recv/send cleanly without closing the fd out from under active I/O.
        if currentFd >= 0 {
            _ = shutdown(currentFd, SHUT_RDWR)
        }
    }

    public func close() {
        lock.lock()
        let currentFd = fd
        fd = -1
        lock.unlock()
        if currentFd >= 0 {
            _ = DarwinClose(currentFd)
        }
    }

    public func connect(host: String, port: Int, timeout: TimeInterval, allowIPv6: Bool) throws {
        guard let endpoint = BinkpTCPSocket.parseEndpoint(host: host, defaultPort: port) else {
            throw BinkpTransportError.connectionFailed(
                host: host,
                port: port,
                details: NSLocalizedString("unable to establish TCP connection", comment: "")
            )
        }

        if !allowIPv6 && BinkpTCPSocket.isIPv6Literal(endpoint.connectHost) {
            throw BinkpTransportError.connectionFailed(
                host: endpoint.displayHost,
                port: endpoint.port,
                details: NSLocalizedString("IPv6 connections are disabled in Settings", comment: "")
            )
        }

        close()
        lock.lock()
        cancelledFlag = false
        lock.unlock()

        var hints = addrinfo()
        let isTargetIPv6 = BinkpTCPSocket.isIPv6Literal(endpoint.connectHost)
        hints.ai_family = isTargetIPv6 ? AF_INET6 : (allowIPv6 ? AF_UNSPEC : AF_INET)
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        hints.ai_protocol = Int32(IPPROTO_TCP)

        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(endpoint.connectHost, String(endpoint.port), &hints, &res)
        guard status == 0, let addrList = res else {
            let errText: String
            if let gaiPtr = gai_strerror(status) {
                errText = String(cString: gaiPtr)
            } else {
                errText = "status \(status)"
            }
            throw BinkpTransportError.dnsResolutionFailed(host: endpoint.displayHost, details: errText)
        }
        defer { freeaddrinfo(addrList) }

        var candidates: [UnsafeMutablePointer<addrinfo>] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = addrList
        while let current = cursor {
            candidates.append(current)
            cursor = current.pointee.ai_next
        }

        let overallDeadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)
        var lastErr = NSLocalizedString("unable to establish TCP connection", comment: "")

        for (index, current) in candidates.enumerated() {
            if isCancelled {
                throw BinkpTransportError.cancelled
            }
            let remainingOverall = overallDeadline - ProcessInfo.processInfo.systemUptime
            if remainingOverall <= 0 {
                break
            }

            let sock = socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            if sock < 0 {
                lastErr = errnoString(errno)
                continue
            }

            #if canImport(Darwin)
            var noSigPipe: Int32 = 1
            _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            #endif

            let origFlags = fcntl(sock, F_GETFL, 0)
            if origFlags >= 0 {
                _ = fcntl(sock, F_SETFL, origFlags | O_NONBLOCK)
            }

            let connectRes = DarwinConnect(sock, current.pointee.ai_addr, current.pointee.ai_addrlen)
            let connectErr = errno
            var connected = false

            if connectRes == 0 {
                connected = true
            } else if connectErr == EINPROGRESS {
                let remainingCandidates = max(1, candidates.count - index)
                let sliceTimeout = remainingCandidates > 1 ? min(remainingOverall, max(2.0, remainingOverall / Double(remainingCandidates))) : remainingOverall
                let attemptDeadline = ProcessInfo.processInfo.systemUptime + sliceTimeout
                while true {
                    if isCancelled {
                        _ = DarwinClose(sock)
                        throw BinkpTransportError.cancelled
                    }
                    let remainingMs = remainingMilliseconds(untilUptime: attemptDeadline)
                    if remainingMs == 0 {
                        lastErr = NSLocalizedString("timed out", comment: "")
                        break
                    }
                    var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
                    let pollRes = DarwinPoll(&pfd, 1, min(remainingMs, 250))
                    let pollErr = errno
                    if pollRes > 0 {
                        if (pfd.revents & Int16(POLLNVAL)) != 0 {
                            lastErr = NSLocalizedString("unable to establish TCP connection", comment: "")
                            break
                        }
                        var soError: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 {
                            if soError == 0 {
                                connected = true
                            } else {
                                lastErr = errnoString(soError)
                            }
                        } else {
                            lastErr = errnoString(errno)
                        }
                        break
                    } else if pollRes < 0 && pollErr != EINTR {
                        lastErr = errnoString(pollErr)
                        break
                    }
                }
            } else {
                lastErr = errnoString(connectErr)
            }

            if connected {
                if origFlags >= 0 {
                    _ = fcntl(sock, F_SETFL, origFlags)
                }
                lock.lock()
                if cancelledFlag {
                    lock.unlock()
                    _ = DarwinClose(sock)
                    throw BinkpTransportError.cancelled
                }
                self.fd = sock
                lock.unlock()
                return
            }

            _ = DarwinClose(sock)
        }

        throw BinkpTransportError.connectionFailed(host: endpoint.displayHost, port: endpoint.port, details: lastErr)
    }

    public func hasReadableData(timeoutMs: Int32) throws -> Bool {
        if isCancelled { throw BinkpTransportError.cancelled }
        let sock = currentSocket()
        guard sock >= 0 else { throw BinkpTransportError.connectionClosed }

        var pfd = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
        let res = DarwinPoll(&pfd, 1, timeoutMs)
        let pollErr = errno
        if res < 0 {
            if pollErr == EINTR { return false }
            if isCancelled { throw BinkpTransportError.cancelled }
            throw BinkpTransportError.ioError(errnoString(pollErr))
        }
        if (pfd.revents & Int16(POLLNVAL)) != 0 {
            throw BinkpTransportError.connectionClosed
        }
        return res > 0 && ((pfd.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0)
    }

    private func currentSocket() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    private func writeAll(_ data: Data, timeout: TimeInterval) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)
        var totalSent = 0

        try data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }

            while totalSent < data.count {
                if isCancelled { throw BinkpTransportError.cancelled }
                let sock = currentSocket()
                guard sock >= 0 else { throw BinkpTransportError.connectionClosed }

                let remainingMs = remainingMilliseconds(untilUptime: deadline)
                if remainingMs == 0 {
                    throw BinkpTransportError.timeout
                }

                var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
                let pollRes = DarwinPoll(&pfd, 1, min(remainingMs, 250))
                let pollErr = errno
                if pollRes == 0 {
                    continue
                } else if pollRes < 0 {
                    if pollErr == EINTR { continue }
                    if isCancelled { throw BinkpTransportError.cancelled }
                    throw BinkpTransportError.ioError(errnoString(pollErr))
                }
                if (pfd.revents & Int16(POLLNVAL)) != 0 {
                    throw BinkpTransportError.connectionClosed
                }

                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags: Int32 = Int32(MSG_NOSIGNAL)
                #endif

                let sent = DarwinSend(sock, base.advanced(by: totalSent), data.count - totalSent, flags)
                let sendErr = errno
                if sent > 0 {
                    totalSent += sent
                } else if sent == 0 {
                    throw BinkpTransportError.connectionClosed
                } else {
                    if sendErr == EINTR || sendErr == EAGAIN || sendErr == EWOULDBLOCK { continue }
                    if isCancelled { throw BinkpTransportError.cancelled }
                    throw BinkpTransportError.ioError(errnoString(sendErr))
                }
            }
        }
    }

    private func readExact(count: Int, timeout: TimeInterval) throws -> Data {
        if count == 0 { return Data() }
        let deadline = ProcessInfo.processInfo.systemUptime + max(1.0, timeout)
        var buffer = [UInt8](repeating: 0, count: count)
        var totalRead = 0

        while totalRead < count {
            if isCancelled { throw BinkpTransportError.cancelled }
            let sock = currentSocket()
            guard sock >= 0 else { throw BinkpTransportError.connectionClosed }

            let remainingMs = remainingMilliseconds(untilUptime: deadline)
            if remainingMs == 0 {
                throw BinkpTransportError.timeout
            }

            var pfd = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
            let pollRes = DarwinPoll(&pfd, 1, min(remainingMs, 250))
            let pollErr = errno
            if pollRes == 0 {
                continue
            } else if pollRes < 0 {
                if pollErr == EINTR { continue }
                if isCancelled { throw BinkpTransportError.cancelled }
                throw BinkpTransportError.ioError(errnoString(pollErr))
            }
            if (pfd.revents & Int16(POLLNVAL)) != 0 {
                throw BinkpTransportError.connectionClosed
            }

            let received: Int = buffer.withUnsafeMutableBytes { rawPtr in
                guard let base = rawPtr.baseAddress else { return -1 }
                return DarwinRecv(sock, base.advanced(by: totalRead), count - totalRead, 0)
            }
            let recvErr = errno

            if received > 0 {
                totalRead += received
            } else if received == 0 {
                throw BinkpTransportError.connectionClosed
            } else {
                if recvErr == EINTR || recvErr == EAGAIN || recvErr == EWOULDBLOCK { continue }
                if isCancelled { throw BinkpTransportError.cancelled }
                throw BinkpTransportError.ioError(errnoString(recvErr))
            }
        }

        return Data(buffer)
    }

    private func DarwinConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.connect(fd, addr, len)
        #else
        return Glibc.connect(fd, addr, len)
        #endif
    }

    private func DarwinClose(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #else
        return Glibc.close(fd)
        #endif
    }

    private func DarwinPoll(_ fds: UnsafeMutablePointer<pollfd>, _ nfds: nfds_t, _ timeout: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.poll(fds, nfds, timeout)
        #else
        return Glibc.poll(fds, nfds, timeout)
        #endif
    }

    private func DarwinSend(_ fd: Int32, _ buf: UnsafeRawPointer, _ len: Int, _ flags: Int32) -> Int {
        #if canImport(Darwin)
        return Darwin.send(fd, buf, len, flags)
        #else
        return Glibc.send(fd, buf, len, flags)
        #endif
    }

    private func DarwinRecv(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ len: Int, _ flags: Int32) -> Int {
        #if canImport(Darwin)
        return Darwin.recv(fd, buf, len, flags)
        #else
        return Glibc.recv(fd, buf, len, flags)
        #endif
    }

    #endif
}
