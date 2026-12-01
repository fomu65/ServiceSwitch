import Darwin
import Foundation
import Network
import UniformTypeIdentifiers

final class StaticFileServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ServiceSwitch.StaticFileServer")
    private let listener: NWListener
    private let root: Int32
    private let port: UInt16
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(directory: String, port: UInt16) throws {
        self.port = port
        let parameters = NWParameters.tcp
        guard let endpointPort = NWEndpoint.Port(rawValue: port), port != 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        listener = try NWListener(using: parameters)
        root = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    deinit { close(root) }

    func start() -> AsyncThrowingStream<Void, Error> {
        AsyncThrowingStream { events in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: events.yield(())
                case .failed(let error), .waiting(let error): events.finish(throwing: error)
                case .cancelled: events.finish()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 32 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak connection] in
            if let connection { self?.finish(connection) }
        }
        receiveRequest(connection, bytes: Data())
    }

    private func receiveRequest(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] chunk, _, done, error in
            guard let self, self.connections[ObjectIdentifier(connection)] != nil else { return }
            var request = bytes
            if let chunk { request.append(chunk) }
            if request.count > 8192 {
                self.respond(connection, status: "431 Request Header Fields Too Large")
            } else if let boundary = request.range(of: Data([13, 10, 13, 10])) {
                self.handle(connection, request: String(decoding: request[..<boundary.lowerBound], as: UTF8.self))
            } else if done || error != nil {
                self.finish(connection)
            } else {
                self.receiveRequest(connection, bytes: request)
            }
        }
    }

    private func handle(_ connection: NWConnection, request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]) else {
            respond(connection, status: "400 Bad Request")
            return
        }
        // Reject other hostnames so a remote page can't reach loopback via DNS rebinding.
        let hosts = lines.dropFirst().compactMap { line -> String? in
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, pair[0].lowercased() == "host" else { return nil }
            return pair[1].trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard hosts.count == 1, ["127.0.0.1:\(port)", "localhost:\(port)"].contains(hosts[0]) else {
            respond(connection, status: "400 Bad Request")
            return
        }
        guard parts[0] == "GET" || parts[0] == "HEAD" else {
            respond(connection, status: "405 Method Not Allowed", extra: "Allow: GET, HEAD\r\n")
            return
        }
        let target = parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard target.hasPrefix("/"), let path = target.removingPercentEncoding,
              !path.utf8.contains(0), let file = openFile(path) else {
            respond(connection, status: "404 Not Found")
            return
        }
        let mime = UTType(filenameExtension: (file.name as NSString).pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        respond(connection, status: "200 OK", extra: "Content-Type: \(mime)\r\n",
                length: file.size, body: parts[0] == "HEAD" ? nil : file.handle)
    }

    private func openFile(_ path: String) -> (handle: FileHandle, size: Int64, name: String)? {
        var parts = path.split(separator: "/").map(String.init)
        guard !parts.contains("."), !parts.contains("..") else { return nil }
        if parts.isEmpty || path.hasSuffix("/") { parts.append("index.html") }
        var current = dup(root)
        guard current >= 0 else { return nil }
        for (index, part) in parts.enumerated() {
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let next = openat(current, part, index == parts.count - 1 ? flags : flags | O_DIRECTORY)
            close(current)
            guard next >= 0 else { return nil }
            current = next
        }
        var info = stat()
        guard fstat(current, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(current)
            return nil
        }
        return (FileHandle(fileDescriptor: current, closeOnDealloc: true), info.st_size, parts[parts.count - 1])
    }

    private func respond(_ connection: NWConnection, status: String, extra: String = "",
                         length: Int64 = 0, body: FileHandle? = nil) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(length)\r\nConnection: close\r\n"
            + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\(extra)\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let body, error == nil { self.sendFile(body, remaining: length, to: connection) }
            else { self.finish(connection) }
        })
    }

    private func sendFile(_ file: FileHandle, remaining: Int64, to connection: NWConnection) {
        guard remaining > 0, connections[ObjectIdentifier(connection)] != nil,
              let chunk = try? file.read(upToCount: Int(min(remaining, 65_536))), !chunk.isEmpty else {
            finish(connection)
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error == nil { self.sendFile(file, remaining: remaining - Int64(chunk.count), to: connection) }
            else { self.finish(connection) }
        })
    }

    private func finish(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = nil
        connection.cancel()
    }
}
