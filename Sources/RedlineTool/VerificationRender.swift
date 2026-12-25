#if os(macOS)
import Darwin
import Foundation
import ImageIO

/// A registered SimlessKit fixture in a managed simulator.
struct VerificationRender {
    let fixture: String
    let output: URL
    let dark: Bool
    let settle: Double
    let idiom: String
    let device: String

    private struct Reply: Decodable {
        let ok: Bool
        let error: String?
        let pid: Int32?
        let fixtures: [String]?
        let fixture: String?
        let png: String?
    }

    static func availablePort() throws -> UInt16 {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw RunProblem("Cannot open a local render socket.") }
        defer { close(socket) }
        var address = loopback(0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, size) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard bound, address.sin_port != 0 else { throw RunProblem("Cannot allocate a local render port.") }
        return UInt16(bigEndian: address.sin_port)
    }

    func capture(port: UInt16, pid: Int32) throws {
        guard port > 0, pid > 0, output.isFileURL, !fixture.isEmpty, fixture.utf8.count <= 4096,
            (0...10_000).contains(settle), idiom == "auto" || (idiom == "phone" && device != "ipad")
        else { throw RunProblem("Invalid simulator fixture request.") }

        // Match the point dimensions and safe areas of the requested Simless canvas.
        let canvas: (width: Int, height: Int, top: Int, bottom: Int)
        switch device {
        case "iphone-small": canvas = (375, 667, 20, 0)
        case "iphone": canvas = (402, 874, 62, 34)
        case "iphone-max": canvas = (440, 956, 62, 34)
        case "ipad": canvas = (820, 1180, 24, 20)
        default: throw RunProblem("Unsupported fixture canvas.")
        }

        let socket = try Self.connect(port: port)
        defer { close(socket) }
        // Keep this connection after checking the PID. Another app could claim the port.
        let stats = try Self.exchange(["cmd": "stats"], on: socket, limit: 1 << 20, timeout: 5)
        guard stats.pid == pid else { throw RunProblem("The render server does not belong to the launched app.") }
        guard stats.fixtures?.contains(fixture) == true else {
            throw RunProblem("The simulator app did not register the requested fixture.")
        }

        var request: [String: Any] = [
            "cmd": "render", "fixture": fixture, "image": true, "style": dark ? "dark" : "light",
            "width": canvas.width, "height": canvas.height, "safeTop": canvas.top, "safeBottom": canvas.bottom,
        ]
        if idiom == "phone" { request["idiom"] = idiom }
        if settle > 0 { request["settleMs"] = settle }
        let reply = try Self.exchange(request, on: socket, limit: 32 << 20, timeout: 25)
        guard reply.fixture == fixture, let encoded = reply.png, let data = Data(base64Encoded: encoded)
        else { throw RunProblem("The simulator did not return the requested fixture image.") }
        let image = try Self.decodePNG(data)
        guard image.width == canvas.width * 2, image.height == canvas.height * 2 else {
            throw RunProblem("The simulator returned the wrong image dimensions.")
        }
        try data.write(to: output, options: .atomic)
    }

    static func validatePNG(_ data: Data) throws {
        _ = try decodePNG(data)
    }

    private static func decodePNG(_ data: Data) throws -> CGImage {
        guard data.count <= 24 << 20,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
            let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = size[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
            let height = size[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height),
            let image = CGImageSourceCreateImageAtIndex(
                source,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            ),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw RunProblem("The fixture did not produce a valid PNG image.") }
        return image
    }

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        return address
    }

    private static func wait(_ socket: Int32, for events: Int16, until deadline: TimeInterval) throws {
        var descriptor = pollfd(fd: socket, events: events, revents: 0)
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0, poll(&descriptor, 1, Int32(remaining * 1000)) > 0 else {
            throw RunProblem("The simulator render server did not respond in time.")
        }
    }

    /// Only retry a refused connection while the app starts its listener.
    private static func connect(port: UInt16) throws -> Int32 {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var address = loopback(port)
        let failed = RunProblem("Cannot connect to the simulator render server.")
        while ProcessInfo.processInfo.systemUptime < deadline {
            let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard socket >= 0 else { throw failed }
            do {
                var on: Int32 = 1
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard fcntl(socket, F_SETFL, O_NONBLOCK) == 0,
                    setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, size) == 0
                else { throw failed }
                let result = withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                var status = result == 0 ? 0 : errno
                if status == EINPROGRESS {
                    try wait(socket, for: Int16(POLLOUT), until: deadline)
                    guard getsockopt(socket, SOL_SOCKET, SO_ERROR, &status, &size) == 0 else { throw failed }
                }
                if status == 0 { return socket }
                guard status == ECONNREFUSED else { throw failed }
            } catch {
                close(socket)
                throw error
            }
            close(socket)
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw failed
    }

    private static func exchange(_ request: [String: Any], on socket: Int32, limit: Int, timeout: TimeInterval) throws
        -> Reply
    {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(10)
        try line.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(socket, for: Int16(POLLOUT), until: deadline)
                let n = send(socket, bytes.baseAddress?.advanced(by: offset), bytes.count - offset, 0)
                guard n > 0 else { throw RunProblem("Cannot send a simulator render request.") }
                offset += n
            }
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while data.count < limit {
            try wait(socket, for: Int16(POLLIN), until: deadline)
            let n = recv(socket, &buffer, min(buffer.count, limit - data.count), 0)
            guard n > 0 else { throw RunProblem("The simulator closed the render connection.") }
            data.append(contentsOf: buffer.prefix(n))
            guard buffer.prefix(n).contains(10) else { continue }
            guard data.last == 10, let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw RunProblem("Invalid reply from the simulator render server.")
            }
            guard reply.ok, reply.error == nil else {
                throw RunProblem("Simulator render failed. " + String((reply.error ?? "Unknown error.").prefix(512)))
            }
            return reply
        }
        throw RunProblem("The simulator render reply exceeded the size limit.")
    }
}
#endif
