import Darwin
import Foundation

/// The port and key are fixed-width slots in the bundled WebAssembly module.
struct LocalPair: Sendable {
    let port: String
    let key: String

    private enum Failure: LocalizedError {
        case invalid, unavailable, timedOut, badReply, noPort

        var errorDescription: String? {
            switch self {
            case .invalid: "Coffee’s saved port or pairing key is invalid."
            case .unavailable: "Couldn’t connect to the Coffee helper on this Mac."
            case .timedOut: "The Coffee helper didn’t respond in time."
            case .badReply: "Couldn’t verify the Coffee helper’s session status."
            case .noPort: "Couldn’t allocate a local port for Coffee."
            }
        }
    }

    init(port: String, key: String) throws {
        guard port.utf8.count == 5, port.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt16(port), number >= 10_000,
              key.utf8.count == 64,
              key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure.invalid }
        self.port = port
        self.key = key
    }

    private static let addressSize = socklen_t(MemoryLayout<sockaddr_in>.size)

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(addressSize)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        return address
    }

    static func fresh() throws -> LocalPair {
        var random = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        // Let the OS select an unused ephemeral port. Retry if a custom port
        // range produces fewer than five digits, which would change the slot size.
        for _ in 0..<8 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure.noPort }
            defer { close(fd) }
            var address = loopback(0)
            var size = addressSize
            let bound = withUnsafeMutablePointer(to: &address) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, addressSize) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            guard bound else { throw Failure.noPort }
            let number = UInt16(bigEndian: address.sin_port)
            if number >= 10_000 { return try LocalPair(port: String(number), key: key) }
        }
        throw Failure.noPort
    }

    /// Only the helper's loopback socket receives the key. No URL loader, proxy
    /// settings, DNS resolution or redirect handling participates in this request.
    struct Health: Decodable {
        let managed: String
        let version: String?
        let reserved: String?
    }

    func managed() throws -> Bool { try health().managed == "on" }

    func reserveIdle() throws {
        let status = try health()
        guard status.managed == "off" else { throw Failure.unavailable }
        // Legacy helpers predate the lease. Their last idle check is retained
        // only for an explicit upgrade to the first updater-enabled version.
        if status.version != nil {
            let claim = try health(reserve: true)
            guard claim.reserved == "yes" && claim.managed == "off" else { throw Failure.unavailable }
        }
    }

    func health(reserve: Bool = false) throws -> Health {
        guard let number = UInt16(port) else { throw Failure.invalid }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        var flag: Int32 = 1
        let intSize = socklen_t(MemoryLayout<Int32>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, intSize) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }

        // One monotonic budget covers connection, writes and all response bytes.
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        func wait(_ events: Int32) throws {
            var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
            while true {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { throw Failure.timedOut }
                let ms = Int32((deadline - now + 999_999) / 1_000_000)
                let ready = poll(&descriptor, 1, ms)
                if ready > 0 { return }
                if ready == 0 { throw Failure.timedOut }
                if errno != EINTR { throw Failure.unavailable }
            }
        }

        var address = Self.loopback(number)
        let result = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, Self.addressSize)
            }
        }
        if result < 0 {
            guard errno == EINPROGRESS else { throw Failure.unavailable }
            try wait(POLLOUT)
            var error: Int32 = 0
            var size = intSize
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0
            else { throw Failure.unavailable }
        }

        let operation = reserve ? "POST /reserve-update" : "GET /status"
        let request = "\(operation) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
            + "X-Coffee-Key: \(key)\r\nConnection: close\r\n\r\n"
        try Data(request.utf8).withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(POLLOUT)
                let sent = send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if sent < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard sent > 0 else { throw Failure.unavailable }
                offset += sent
            }
        }

        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try wait(POLLIN)
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0 else { throw Failure.unavailable }
            if n == 0 { break }
            guard reply.count + n <= 65_536 else { throw Failure.badReply }
            reply.append(buffer, count: n)
        }
        return try Self.parse(reply)
    }

    private static func parse(_ reply: Data) throws -> Health {
        guard let split = reply.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: reply[..<split.lowerBound], encoding: .ascii)
        else { throw Failure.badReply }
        let lines = head.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0] == "HTTP/1.1" || status[0] == "HTTP/1.0",
              status[1] == "200" else { throw Failure.badReply }
        let body = reply[split.upperBound...]
        var lengthSeen = false
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw Failure.badReply }
            switch parts[0].lowercased() {
            case "transfer-encoding": throw Failure.badReply
            case "content-length":
                guard !lengthSeen, Int(parts[1].trimmingCharacters(in: .whitespaces)) == body.count
                else { throw Failure.badReply }
                lengthSeen = true
            default: break
            }
        }
        guard let status = try? JSONDecoder().decode(Health.self, from: body),
              status.managed == "on" || status.managed == "off" else { throw Failure.badReply }
        return status
    }
}
