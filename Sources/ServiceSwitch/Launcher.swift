import Darwin
import Foundation
import os

enum Launcher {
    final class OutputCapture: Sendable {
        private let limit: Int

        init(limit: Int = 12_288) { self.limit = limit }

        private let completed = OSAllocatedUnfairLock(initialState: false)

        var isComplete: Bool { completed.withLock { $0 } }

        func finish() { completed.withLock { $0 = true } }
        private let bytes = OSAllocatedUnfairLock(initialState: Data())

        func append(_ data: Data) {
            bytes.withLock {
                $0.append(data)
                if $0.count > limit { $0.removeFirst($0.count - limit) }
            }
        }

        var text: String {
            bytes.withLock { String(decoding: $0, as: UTF8.self) }
        }
    }

    private static let maximumLogBytes = 1_048_576

    static func start(command: String, directory: String, log: URL, secret: String? = nil,
                      capture: OutputCapture? = nil) throws -> pid_t {
        let shell = "/bin/zsh"
        let arguments = [shell, "-lc", "cd -- \"$1\" || exit; command_text=$(<&9); exec 9<&-; eval \"$command_text\"",
                         "ServiceSwitch", directory]
        let commandFile = try makePrivateFile(beside: log, prefix: "command")
        defer { commandFile.handle.closeFile() }
        try check(unlink(commandFile.url.path) == 0 ? 0 : errno)
        try commandFile.handle.write(contentsOf: Data(command.utf8))
        try commandFile.handle.seek(toOffset: 0)
        let commandFD = fcntl(commandFile.handle.fileDescriptor, F_DUPFD_CLOEXEC, 10)
        guard commandFD >= 0 else { throw posixError(errno) }
        defer { close(commandFD) }

        return try startProcess(arguments, commandFD: commandFD, log: log, secret: secret, capture: capture)
    }

    static func startSSH(arguments: [String], log: URL, capture: OutputCapture?) throws -> pid_t {
        try startProcess(["/usr/bin/ssh"] + arguments, commandFD: nil, log: log, secret: nil, capture: capture)
    }

    private static func startProcess(_ arguments: [String], commandFD: Int32?,
                                     log: URL, secret: String?, capture: OutputCapture?) throws -> pid_t {
        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }

        if let info = try existingFileInfo(log), !isPrivateRegularFile(info) {
            throw posixError(EACCES)
        }
        let logFile = try makePrivateFile(beside: log, prefix: "log")
        defer { try? FileManager.default.removeItem(at: logFile.url) }
        try check(rename(logFile.url.path, log.path) == 0 ? 0 : errno)
        let output = Pipe()
        defer { output.fileHandleForWriting.closeFile() }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO))
        if let commandFD { try check(posix_spawn_file_actions_adddup2(&actions, commandFD, 9)) }

        var environment = ProcessInfo.processInfo.environment
        environment["SERVICESWITCH_SECRET"] = secret
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }

        var pid: pid_t = 0
        try check(posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp))
        DispatchQueue.global(qos: .utility).async {
            defer { capture?.finish() }
            drain(output.fileHandleForReading, to: logFile.handle, secret: secret, capture: capture)
        }
        return pid
    }

    static func isOwnedRegularFile(_ url: URL) -> Bool {
        guard let info = try? existingFileInfo(url) else { return false }
        return isPrivateRegularFile(info)
    }

    private static func existingFileInfo(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw posixError(errno)
    }

    private static func isPrivateRegularFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() && info.st_nlink == 1
    }

    private static func makePrivateFile(beside url: URL, prefix: String) throws -> (url: URL, handle: FileHandle) {
        var path = Array(url.deletingLastPathComponent().appending(path: ".\(prefix)-XXXXXX").path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw posixError(errno) }
        return (URL(fileURLWithPath: String(cString: path)), FileHandle(fileDescriptor: fd, closeOnDealloc: true))
    }

    private static func drain(_ input: FileHandle, to output: FileHandle, secret: String?, capture: OutputCapture?) {
        defer {
            input.closeFile()
            output.closeFile()
        }
        let pattern = secret.map { Data($0.utf8) } ?? Data()
        let notice = Data(("\n[" + L10n.text("ServiceSwitch log limit reached") + "]\n").utf8)
        var budget = maximumLogBytes - notice.count
        var pending = Data()

        func append(_ data: Data) {
            guard !data.isEmpty else { return }
            capture?.append(data)
            guard budget > 0 else { return }
            let count = min(budget, data.count)
            let written = data.prefix(count)
            try? output.write(contentsOf: written)
            budget -= count
            if budget == 0 { try? output.write(contentsOf: notice) }
        }

        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(input.fileDescriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            guard budget > 0 || capture != nil else { continue }
            let chunk = Data(buffer.prefix(count))
            if pattern.isEmpty {
                append(chunk)
                continue
            }
            pending.append(chunk)
            while let match = pending.range(of: pattern) {
                append(pending.prefix(upTo: match.lowerBound))
                append(Data("[REDACTED]".utf8))
                pending.removeSubrange(pending.startIndex..<match.upperBound)
            }
            let safeCount = max(0, pending.count - pattern.count + 1)
            append(pending.prefix(safeCount))
            pending.removeFirst(safeCount)
        }
        append(pending)
    }

    static func check(_ code: Int32) throws {
        if code != 0 { throw posixError(code) }
    }

    private static func posixError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
