import Foundation

struct TemplateField: Identifiable {
    let id: String
    let label: String
    var placeholder = ""
    var initial = ""
    var choices: [String] = []
    var required = true
}

struct ServiceTemplate: Identifiable {
    let id: String
    let name: String
    var guidance: String? = nil
    var usesProjectFolder = false
    var fields: [TemplateField] = []
    let arguments: ([String: String]) -> [String]?

    func command(values: [String: String]) -> String? {
        arguments(values)?.map { argument in
            let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./:@+-=")
            return !argument.isEmpty && argument.unicodeScalars.allSatisfy { safe.contains($0) }
                ? argument : Launcher.quote(argument)
        }.joined(separator: " ")
    }

    func validationMessage(values: [String: String]) -> String? {
        for field in fields {
            let value = values[field.id] ?? ""
            if value.isEmpty {
                if field.required { return L10n.format("Fill in %@.", field.label) }
                continue
            }
            if ["local", "remote"].contains(field.id), Self.port(value) == nil {
                return L10n.format("%@ must be between 1 and 65,535.", field.label)
            }
            if field.id == "instance", value.split(separator: ":").count != 3 {
                return L10n.text("Enter the instance connection name as project:region:instance.")
            }
            if ["host", "workload", "script", "target", "instance"].contains(field.id)
                || (field.id == "destination" && id == "ssh-local") {
                if Self.operand(value) == nil { return L10n.format("Check the value for %@.", field.label) }
            }
        }
        return nil
    }

    func awsLogin(values: [String: String]) -> String? {
        guard id == "aws", let profile = values["profile"], !profile.isEmpty else { return nil }
        return "aws sso login --profile \(Launcher.quote(profile))"
    }

    private static let ssh = [
        "/usr/bin/ssh", "-N", "-S", "none", "-o", "ForkAfterAuthentication=no", "-o", "BatchMode=yes",
        "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30"
    ]
    private static let sshConfig = TemplateField(
        id: "ssh-config-file", label: L10n.text("SSH config file (optional)"),
        placeholder: "/path/to/config", required: false
    )

    private static func sshCommand(_ values: [String: String]) -> [String] {
        guard let config = values[sshConfig.id], !config.isEmpty else { return ssh }
        return ssh + ["-F", config]
    }

    private static let localPort = TemplateField(id: "local", label: L10n.text("Local port"), placeholder: "15432")
    private static let remotePort = TemplateField(id: "remote", label: L10n.text("Destination port"), placeholder: "5432")

    static var available: [Self] {
        ServiceSwitchEdition.isLite ? library.filter { ["static", "ssh-local"].contains($0.id) } : library
    }

    static let library: [Self] = [
        Self(id: "ssh-config", name: L10n.text("SSH from Config"),
             guidance: L10n.text("Use a host alias with forwarding already configured. This uses SSH key or agent authentication."),
             fields: [.init(id: "host", label: L10n.text("SSH host alias"), placeholder: "work-tunnel"), sshConfig]) { values in
            guard let host = operand(values["host"]) else { return nil }
            return sshCommand(values) + ["--", host]
        },
        Self(id: "ssh-local", name: L10n.text("SSH Local Tunnel"),
             guidance: L10n.text("The local listener is bound to 127.0.0.1. This uses SSH key or agent authentication."),
             fields: [.init(id: "host", label: L10n.text("Bastion"), placeholder: "user@bastion"), localPort,
                      .init(id: "destination", label: L10n.text("Destination host"), placeholder: "internal-host"), remotePort] + (ServiceSwitchEdition.isLite
                      ? [.init(id: "ssh-port", label: L10n.text("SSH port"), initial: "22")]
                      : [sshConfig])) { values in
            guard let host = operand(values["host"]), let destination = operand(values["destination"]),
                  let local = port(values["local"]), let remote = port(values["remote"]) else { return nil }
            if ServiceSwitchEdition.isLite {
                let command = ["serviceswitch-ssh-local", host, local, destination, remote, values["ssh-port"] ?? "22"]
                return LiteSSHTunnel(command: command.joined(separator: " ")) == nil ? nil : command
            }
            let target = destination.contains(":") && !destination.hasPrefix("[") ? "[\(destination)]" : destination
            return sshCommand(values) + ["-L", "127.0.0.1:\(local):\(target):\(remote)", "--", host]
        },
        Self(id: "kubernetes", name: L10n.text("Kubernetes Port Forward"),
             fields: [.init(id: "context", label: L10n.text("Context (optional)"), placeholder: L10n.text("Current context"), required: false),
                      .init(id: "namespace", label: L10n.text("Namespace (optional)"), placeholder: L10n.text("Current namespace"), required: false),
                      .init(id: "workload", label: L10n.text("Workload"), placeholder: "service/my-service"), localPort, remotePort]) { values in
            guard let target = operand(values["workload"]), let local = port(values["local"]),
                  let remote = port(values["remote"]) else { return nil }
            return ["kubectl"] + option("--context", values["context"]) + option("--namespace", values["namespace"])
                + ["port-forward", "--address=127.0.0.1", "--", target, "\(local):\(remote)"]
        },
        Self(id: "compose", name: L10n.text("Docker Compose"), usesProjectFolder: true,
             fields: [.init(id: "file", label: L10n.text("Compose file (optional)"), placeholder: "compose.yaml", required: false),
                      .init(id: "profile", label: L10n.text("Profile (optional)"), required: false)]) { values in
            ["docker", "compose"] + option("--file", values["file"]) + option("--profile", values["profile"]) + ["up"]
        },
        Self(id: "javascript", name: L10n.text("JavaScript Development Server"), usesProjectFolder: true,
             fields: [.init(id: "manager", label: L10n.text("Package manager"), initial: "npm", choices: ["npm", "pnpm", "yarn", "bun"]),
                      .init(id: "script", label: L10n.text("Script"), initial: "dev")]) { values in
            guard let manager = values["manager"], ["npm", "pnpm", "yarn", "bun"].contains(manager),
                  let script = operand(values["script"]) else { return nil }
            return [manager, "run", script]
        },
        Self(id: "static", name: L10n.text("Static File Server"), usesProjectFolder: true,
             fields: [.init(id: "local", label: L10n.text("Local port"), initial: "8000")]) { values in
            guard let local = port(values["local"]) else { return nil }
            return ["serviceswitch-static-server", local]
        },
        Self(id: "aws", name: L10n.text("AWS SSM Port Forward"),
             guidance: L10n.text("Requires the AWS CLI and Session Manager plugin. Leave destination host blank to forward to a port on the managed target."),
             fields: [.init(id: "profile", label: L10n.text("AWS profile (optional)"), placeholder: L10n.text("Default profile"), required: false),
                      .init(id: "region", label: L10n.text("Region (optional)"), placeholder: L10n.text("Configured region"), required: false),
                      .init(id: "target", label: L10n.text("Managed target"), placeholder: "i-0123456789abcdef0"),
                      .init(id: "destination", label: L10n.text("Destination host (optional)"), required: false), localPort, remotePort]) { values in
            guard let target = operand(values["target"]), let local = port(values["local"]),
                  let remote = port(values["remote"]) else { return nil }
            var parameters = ["localPortNumber": [local], "portNumber": [remote]]
            if let destination = values["destination"], !destination.isEmpty {
                parameters["host"] = [destination]
            }
            let document = parameters["host"] == nil
                ? "AWS-StartPortForwardingSession" : "AWS-StartPortForwardingSessionToRemoteHost"
            guard let json = try? JSONSerialization.data(withJSONObject: parameters, options: .sortedKeys) else { return nil }
            return ["aws"] + option("--profile", values["profile"]) + option("--region", values["region"])
                + ["ssm", "start-session", "--target", target, "--document-name", document,
                   "--parameters", String(decoding: json, as: UTF8.self)]
        },
        Self(id: "cloud-sql", name: L10n.text("Google Cloud SQL Auth Proxy"),
             guidance: L10n.text("Requires Cloud SQL Auth Proxy v2 and Google Cloud credentials."),
             fields: [.init(id: "instance", label: L10n.text("Instance connection name"), placeholder: "project:region:instance"),
                      localPort]) { values in
            guard let instance = operand(values["instance"]), instance.split(separator: ":").count == 3,
                  let local = port(values["local"]) else { return nil }
            return ["cloud-sql-proxy", "--address=127.0.0.1", "--port=\(local)", "--", instance]
        },
        Self(id: "django", name: L10n.text("Django Development Server"), usesProjectFolder: true) { _ in
            ["python3", "manage.py", "runserver"]
        },
        Self(id: "rails", name: L10n.text("Rails Development Server"), usesProjectFolder: true) { _ in
            ["bin/rails", "server"]
        },
        Self(id: "wrangler", name: L10n.text("Cloudflare Workers Development Server"), usesProjectFolder: true) { _ in
            ["npx", "wrangler", "dev"]
        }
    ]

    private static func operand(_ value: String?) -> String? {
        guard let value, !value.isEmpty, !value.hasPrefix("-"),
              !value.contains(where: \.isWhitespace) else { return nil }
        return value
    }

    private static func port(_ value: String?) -> String? {
        guard let value, let number = UInt16(value), number > 0 else { return nil }
        return String(number)
    }

    private static func option(_ flag: String, _ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return ["\(flag)=\(value)"]
    }
}
