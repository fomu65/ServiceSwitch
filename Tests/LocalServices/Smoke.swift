import Foundation

private struct Scenario: Decodable {
    let name: String
    let template: String?
    let values: [String: String]?
    let command: String?
    let sshConfig: String?
    let folder: String
    let url: URL?
    let quickTunnel: Bool?
    let postgresApplication: String?
    let expected: String
    let timeout: Double?
}

@main
struct Smoke {
    @MainActor
    static func main() async {
        do {
            let scenario = try JSONDecoder().decode(Scenario.self, from: FileHandle.standardInput.readDataToEndOfFile())
            try await run(scenario)
            print("PASS \(scenario.name)")
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    private static func run(_ scenario: Scenario) async throws {
        let folder = URL(fileURLWithPath: scenario.folder)
        var command = scenario.command
        if let template = scenario.template {
            command = ServiceTemplate.library.first { $0.id == template }?.command(values: scenario.values ?? [:])
        }
        guard var command else { throw failure("Missing or invalid command for \(scenario.name)") }
        if let sshConfig = scenario.sshConfig {
            guard command.hasPrefix("ssh ") else { throw failure("Expected an SSH command") }
            command = "ssh -F \(Launcher.quote(sshConfig)) " + command.dropFirst(4)
        }

        let service = Service(name: scenario.name, command: command, directory: folder.path)
        let storage = folder.deletingLastPathComponent().appending(path: "settings-\(UUID())")
        let services = Services(folder: storage)
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                services.terminate()
                exit(128 + number)
            }
            source.resume()
            return source
        }
        defer {
            signals.forEach { $0.cancel() }
            services.terminate()
        }
        guard services.save(service), Services(folder: storage).entries == [service] else {
            throw failure("Could not save \(scenario.name)")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var testURL = scenario.url
        var tunnelAddress: String?
        services.toggle(service)
        do {
            try await wait(seconds: scenario.timeout ?? 15) {
                guard services.state(service).isActive else {
                    throw failure(services.state(service).label)
                }
                if let application = scenario.postgresApplication {
                    return try postgresSessionExists(application)
                }
                if testURL == nil, scenario.quickTunnel == true,
                   let log = try? String(contentsOf: services.log(service), encoding: .utf8),
                   let range = log.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com\b"#, options: .regularExpression) {
                    testURL = URL(string: String(log[range]))
                }
                guard let testURL else { return false }
                if scenario.quickTunnel == true {
                    return await quickTunnelServesFixture(testURL, expected: scenario.expected, session: session,
                                                          address: &tunnelAddress)
                }
                guard let (data, response) = try? await session.data(from: testURL),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
                return String(decoding: data, as: UTF8.self).contains(scenario.expected)
            }
            services.toggle(service)
            try await wait(seconds: 15) {
                guard services.state(service) == .off else { return false }
                if let application = scenario.postgresApplication {
                    return try !postgresSessionExists(application)
                }
                guard let testURL else { return false }
                if scenario.quickTunnel == true {
                    return await !quickTunnelServesFixture(testURL, expected: scenario.expected, session: session,
                                                           address: &tunnelAddress)
                }
                do {
                    _ = try await session.data(from: testURL)
                    return false
                } catch {
                    return true
                }
            }
        } catch {
            let log = (try? String(contentsOf: services.log(service), encoding: .utf8)) ?? ""
            throw failure("\(scenario.name): \(error.localizedDescription)\n\(log.suffix(3000))")
        }
    }

    private static func quickTunnelServesFixture(_ url: URL, expected: String, session: URLSession,
                                                  address: inout String?) async -> Bool {
        guard let host = url.host else { return false }
        if address == nil {
            do {
                let (data, response) = try await session.data(from: url)
                return (response as? HTTPURLResponse)?.statusCode == 200
                    && String(decoding: data, as: UTF8.self).contains(expected)
            } catch let error as URLError where [.cannotFindHost, .dnsLookupFailed].contains(error.code) {
                let records = capture("/usr/bin/dig", ["+short", "+time=2", "+tries=1", host, "A"])
                address = records?.split(whereSeparator: \.isNewline).map(String.init).first { candidate in
                    var ipv4 = in_addr()
                    return inet_pton(AF_INET, candidate, &ipv4) == 1
                }
            } catch {
                return false
            }
        }
        guard let address else { return false }
        let body = capture("/usr/bin/curl", ["--fail", "--silent", "--max-time", "5", "--max-filesize", "131072",
                                             "--resolve", "\(host):443:\(address)", url.absoluteString])
        return body?.contains(expected) == true
    }

    private static func capture(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func postgresSessionExists(_ application: String) throws -> Bool {
        guard application.hasPrefix("serviceswitch-"),
              application.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              let binary = ProcessInfo.processInfo.environment["SERVICESWITCH_PSQL"] else {
            throw failure("Missing or invalid PostgreSQL probe settings")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-XAtw", "-c",
            "SELECT EXISTS (SELECT FROM pg_stat_activity WHERE application_name = '\(application)')"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw failure("PostgreSQL verification query failed") }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "t"
    }

    private static func wait(seconds: Double, until check: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if try await check() { return }
            try await Task.sleep(nanoseconds: 150_000_000)
        } while Date() < deadline
        throw failure("Timed out waiting for the expected service state")
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "ServiceSwitch smoke test", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
