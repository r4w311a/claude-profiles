import Darwin
import Foundation

enum LaunchCheck {
    private static var verdicts: [String: Bool] = [:]
    private static let lock = NSLock()

    static func allows(app: URL) -> Bool {
        let macOS = app.appendingPathComponent("Contents/MacOS")
        let binary = macOS.appendingPathComponent("Claude")
        let key = cacheKey(for: binary)
        if let key, let verdict = cached(key) { return verdict }

        let verdict = startsSuspended(macOS.appendingPathComponent(ProfileApps.launcherName)) && printsVersion(binary)
        if let key { store(verdict, for: key) }
        return verdict
    }

    static func printsVersion(_ binary: URL, timeout: TimeInterval = 15) -> Bool {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-profiles-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let process = Process()
        let output = Pipe()
        process.executableURL = binary
        process.arguments = ["--user-data-dir=\(scratch.path)", "--version"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }

        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let version = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationReason == .exit && process.terminationStatus == 0 && !version.isEmpty
    }

    static func startsSuspended(_ executable: URL) -> Bool {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED))

        let path = executable.path
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, nil, &attributes, arguments, environ) == 0 else { return false }

        var status: Int32 = 0
        for _ in 0..<6 {
            usleep(50_000)
            if waitpid(pid, &status, WNOHANG) == pid { return false }
        }
        kill(pid, SIGKILL)
        waitpid(pid, &status, 0)
        return true
    }

    private static func cacheKey(for binary: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: binary.path),
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return "\(binary.path)|\(modified.timeIntervalSince1970)|\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    private static func cached(_ key: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return verdicts[key]
    }

    private static func store(_ verdict: Bool, for key: String) {
        lock.lock()
        verdicts[key] = verdict
        lock.unlock()
    }
}
