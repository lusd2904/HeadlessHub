import Foundation
import Darwin

public final class PortAllocator: PortAllocating, Sendable {
    private let reservations = PortReservations()

    public init() {}

    public func isPortAvailable(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    public func allocatePort(preferred: Int?, range: ClosedRange<Int>, excluding: Set<Int>) throws -> Int {
        guard (1...65535).contains(range.lowerBound), (1...65535).contains(range.upperBound) else {
            throw PortAllocatorError.invalidRange(start: range.lowerBound, end: range.upperBound)
        }
        return try reservations.lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            reservations.expirations = reservations.expirations.filter { $0.value > now }
            if let preferred {
                guard (1...65535).contains(preferred) else { throw PortAllocatorError.invalidPort(preferred) }
                guard !excluding.contains(preferred), reservations.expirations[preferred] == nil,
                      isPortAvailable(preferred) else { throw PortAllocatorError.preferredPortUnavailable(preferred) }
                reservations.expirations[preferred] = now + 10
                return preferred
            }
            for port in range where !excluding.contains(port) && reservations.expirations[port] == nil {
                if isPortAvailable(port) {
                    reservations.expirations[port] = now + 10
                    return port
                }
            }
            throw PortAllocatorError.noAvailablePort(start: range.lowerBound, end: range.upperBound)
        }
    }

    /// Release an allocation that will no longer be used, for example after a failed launch.
    public func releasePort(_ port: Int) {
        reservations.lock.withLock { _ = reservations.expirations.removeValue(forKey: port) }
    }
}

/// Every access to expirations is protected by lock; the public service stores only immutable state.
private final class PortReservations: @unchecked Sendable {
    let lock = NSLock()
    var expirations: [Int: TimeInterval] = [:]
}
