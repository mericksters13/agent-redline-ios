#if os(macOS)
import Darwin
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import RedlineTool

struct VerificationRenderTests {
    private let temporary = TemporaryFolder("VerificationRenderTests")
    private var output: URL { temporary.url.appending(component: "fixture.png") }

    private func png(_ width: Int, _ height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private let stats = #"{"ok":true,"pid":42,"fixtures":["Card"],"screen":[390,844,47,34]}"#

    /// Reply to a real local connection and record every command, including unexpected retries.
    private func run(_ device: String, replies: [String]) throws -> (error: String?, requests: [[String: Any]]) {
        try FileManager.default.createDirectory(at: temporary.url, withIntermediateDirectories: true)
        let render = VerificationRender(
            fixture: "Card",
            output: output,
            dark: true,
            settle: 125,
            idiom: device == "ipad" ? "auto" : "phone",
            device: device
        )
        let port = try VerificationRender.availablePort()
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(status == 0 && listen(listener, 1) == 0)
        let finished = DispatchSemaphore(value: 0)
        let problem = Mutex<String?>(nil)
        DispatchQueue.global().async {
            defer { finished.signal() }
            do {
                try render.capture(port: port, pid: 42)
            } catch {
                problem.withLock { $0 = error.localizedDescription }
            }
        }
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try #require(poll(&ready, 1, 5000) > 0)
        let client = accept(listener, nil, nil)
        try #require(client >= 0)
        defer { close(client) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let handle = FileHandle(fileDescriptor: client, closeOnDealloc: false)
        var requests: [[String: Any]] = []
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while requests.count <= replies.count {
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { break }
            pending.append(contentsOf: buffer.prefix(n))
            guard pending.last == 10 else { continue }
            requests.append(try #require(try JSONSerialization.jsonObject(with: pending) as? [String: Any]))
            pending.removeAll()
            guard requests.count <= replies.count else { break }
            let line = Data((replies[requests.count - 1] + "\n").utf8)
            try handle.write(contentsOf: line.prefix(4))
            try handle.write(contentsOf: line.dropFirst(4))
        }
        try #require(finished.wait(timeout: .now() + 5) == .success)
        return (problem.withLock { $0 }, requests)
    }

    @Test(arguments: ["iphone-small", "iphone", "iphone-max", "ipad"])
    func capturesRegisteredFixtureAtRequestedSize(device: String) throws {
        let (width, height, top, bottom) =
            switch device {
            case "iphone-small": (375, 667, 20, 0)
            case "iphone": (402, 874, 62, 34)
            case "iphone-max": (440, 956, 62, 34)
            default: (820, 1180, 24, 20)
            }
        let image = try png(width * 2, height * 2)
        try VerificationRender.validatePNG(image)
        let reply = #"{"ok":true,"fixture":"Card","png":"\#(image.base64EncodedString())"}"#
        let result = try run(device, replies: [stats, reply])
        #expect(result.error == nil)
        #expect(result.requests.compactMap { $0["cmd"] as? String } == ["stats", "render"])
        let request = try #require(result.requests.last)
        #expect(request["fixture"] as? String == "Card")
        #expect(request["style"] as? String == "dark")
        #expect(request["image"] as? Bool == true)
        #expect(request["settleMs"] as? Double == 125)
        #expect(request["idiom"] as? String == (device == "ipad" ? nil : "phone"))
        #expect(request["width"] as? Int == width)
        #expect(request["height"] as? Int == height)
        #expect(request["safeTop"] as? Int == top)
        #expect(request["safeBottom"] as? Int == bottom)
        #expect(try Data(contentsOf: output) == image)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.url.path) == ["fixture.png"])
    }

    @Test func rejectsWrongAppOrMissingFixtureBeforeRender() throws {
        for reply in [
            #"{"ok":true,"pid":43,"fixtures":["Card"]}"#,
            #"{"ok":true,"fixtures":["Card"]}"#,
            #"{"ok":true,"pid":42,"fixtures":["Other"]}"#,
            #"{"ok":false,"pid":42,"fixtures":["Card"],"error":"failed"}"#,
            "{",
        ] {
            let result = try run("iphone", replies: [reply])
            #expect(result.error != nil)
            #expect(result.requests.compactMap { $0["cmd"] as? String } == ["stats"])
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func invalidRendersLeavePreviousOutputUntouched() throws {
        let small = try png(4, 4)
        #expect(throws: RunProblem.self) { try VerificationRender.validatePNG(small.prefix(10)) }
        try FileManager.default.createDirectory(at: temporary.url, withIntermediateDirectories: true)
        try small.write(to: output)
        let valid = try png(804, 1748).base64EncodedString()
        for reply in [
            #"{"ok":true,"fixture":"Card","png":"\#(small.base64EncodedString())"}"#,
            #"{"ok":true,"fixture":"Other","png":"\#(valid)"}"#,
            #"{"ok":false,"fixture":"Card","png":"\#(valid)","error":"failed"}"#,
            #"{"ok":true,"fixture":"Card","png":"ZGF0YQ=="}"#,
            #"{"ok":true,"fixture":"Card","png":"!"}"#,
        ] {
            let result = try run("iphone", replies: [stats, reply])
            #expect(result.error != nil)
            #expect(result.requests.count == 2)
            #expect(try Data(contentsOf: output) == small)
        }
    }
}
#endif
