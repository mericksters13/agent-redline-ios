#if os(macOS)
import Darwin
import Foundation

/// Read-only command probes used by setup and doctor.
///
/// Does not use shell interpolation or print command output.
enum CommandOutput {
    /// Captures at most 64 KiB by default while the child runs.
    ///
    /// A failed or timed-out probe returns nil.
    /// The child gets this process's environment unless `environment` replaces it.
    /// Blocking: used from synchronous CLI commands or the existing Claude readiness check queue.
    static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: TimeInterval = 10,
        environment: [String: String]? = nil,
        maximumBytes: Int = 65_536,
        input: Data? = nil,
        directory: URL? = nil,
        complete: ((Data) -> Bool)? = nil
    ) -> String? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // Assigning nil would start the child with no environment at all, and `claude auth status`
        // finds its sign-in through HOME and USER.
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let request = input.map { _ in Pipe() }
        if let request { process.standardInput = request } else { process.standardInput = FileHandle.nullDevice }
        if let directory { process.currentDirectoryURL = directory }
        defer { try? request?.fileHandleForWriting.close() }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        defer { try? pipe.fileHandleForReading.close() }
        do {
            if let request {
                // Bound requests to one pipe write before launching the reader.
                guard let input, input.count <= PIPE_BUF else { return nil }
                try request.fileHandleForWriting.write(contentsOf: input)
            }
            try process.run()
        } catch {
            return nil
        }
        // No separate reader is left waiting on a pipe inherited by a descendant of the child.
        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 16_384)
        func drain() {
            // A child flooding stdout cannot keep us here past the timeout.
            for _ in 0..<16 {
                let count = read(descriptor, &bytes, bytes.count)
                guard count > 0 else { return }
                let kept = min(count, max(maximumBytes - output.count, 0))
                output.append(contentsOf: bytes.prefix(kept))
            }
        }
        let deadline = ContinuousClock.now + .milliseconds(Int(max(timeout, 0) * 1000))
        var finished = false
        while true {
            let count = output.count
            drain()
            if !finished, count != output.count, complete?(output) == true {
                try? request?.fileHandleForWriting.close()
                finished = true
            }
            if exited.wait(timeout: .now() + 0.01) == .success { break }
            if ContinuousClock.now >= deadline {
                process.terminate()
                if exited.wait(timeout: .now() + 0.2) != .success, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 0.2)
                }
                return nil
            }
        }
        drain()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output, as: UTF8.self)
    }
}
#endif
