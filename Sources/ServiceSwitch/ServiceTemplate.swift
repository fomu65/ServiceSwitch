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
                if field.required { return "Fill in \(field.label)." }
                continue
            }
            if ["local", "remote"].contains(field.id), Self.port(value) == nil {
                return "\(field.label) must be between 1 and 65,535."
            }
            if field.id == "instance", value.split(separator: ":").count != 3 {
                return "Enter the instance connection name as project:region:instance."
            }
            if ["host", "workload", "script", "target", "instance"].contains(field.id)
                || (field.id == "destination" && id == "ssh-local") {
                if Self.operand(value) == nil { return "Check the value for \(field.label)." }
            }
        }
        return nil
    }

    func awsLogin(values: [String: String]) -> String? {
        guard id == "aws", let profile = values["profile"], !profile.isEmpty else { return nil }
        return "aws sso login --profile \(Launcher.quote(profile))"
    }

    private static let ssh = [
        "ssh", "-N", "-S", "none", "-o", "ForkAfterAuthentication=no", "-o", "BatchMode=yes",
        "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30"
    ]
    private static let localPort = TemplateField(id: "local", label: "Local port", placeholder: "15432")
    private static let remotePort = TemplateField(id: "remote", label: "Destination port", placeholder: "5432")

    static let library: [Self] = [
        Self(id: "ssh-config", name: "SSH from Config",
             guidance: "Use a host alias with forwarding already configured. This uses SSH key or agent authentication.",
             fields: [.init(id: "host", label: "SSH host alias", placeholder: "work-tunnel")]) { values in
            guard let host = operand(values["host"]) else { return nil }
            return ssh + ["--", host]
        },
        Self(id: "ssh-local", name: "SSH Local Tunnel",
             guidance: "The local listener is bound to 127.0.0.1. This uses SSH key or agent authentication.",
             fields: [.init(id: "host", label: "Bastion", placeholder: "user@bastion"), localPort,
                      .init(id: "destination", label: "Destination host", placeholder: "internal-host"), remotePort]) { values in
            guard let host = operand(values["host"]), let destination = operand(values["destination"]),
                  let local = port(values["local"]), let remote = port(values["remote"]) else { return nil }
            let target = destination.contains(":") && !destination.hasPrefix("[") ? "[\(destination)]" : destination
            return ssh + ["-L", "127.0.0.1:\(local):\(target):\(remote)", "--", host]
        },
        Self(id: "kubernetes", name: "Kubernetes Port Forward",
             fields: [.init(id: "context", label: "Context (optional)", placeholder: "Current context", required: false),
                      .init(id: "namespace", label: "Namespace (optional)", placeholder: "Current namespace", required: false),
                      .init(id: "workload", label: "Workload", placeholder: "service/my-service"), localPort, remotePort]) { values in
            guard let target = operand(values["workload"]), let local = port(values["local"]),
                  let remote = port(values["remote"]) else { return nil }
            return ["kubectl"] + option("--context", values["context"]) + option("--namespace", values["namespace"])
                + ["port-forward", "--address=127.0.0.1", "--", target, "\(local):\(remote)"]
        },
        Self(id: "compose", name: "Docker Compose", usesProjectFolder: true,
             fields: [.init(id: "file", label: "Compose file (optional)", placeholder: "compose.yaml", required: false),
                      .init(id: "profile", label: "Profile (optional)", required: false)]) { values in
            ["docker", "compose"] + option("--file", values["file"]) + option("--profile", values["profile"]) + ["up"]
        },
        Self(id: "javascript", name: "JavaScript Development Server", usesProjectFolder: true,
             fields: [.init(id: "manager", label: "Package manager", initial: "npm", choices: ["npm", "pnpm", "yarn", "bun"]),
                      .init(id: "script", label: "Script", initial: "dev")]) { values in
            guard let manager = values["manager"], ["npm", "pnpm", "yarn", "bun"].contains(manager),
                  let script = operand(values["script"]) else { return nil }
            return [manager, "run", script]
        },
        Self(id: "static", name: "Python Static File Server", usesProjectFolder: true,
             fields: [.init(id: "local", label: "Local port", initial: "8000")]) { values in
            guard let local = port(values["local"]) else { return nil }
            return ["python3", "-m", "http.server", local, "--bind", "127.0.0.1"]
        },
        Self(id: "aws", name: "AWS SSM Port Forward",
             guidance: "Requires the AWS CLI and Session Manager plugin. Leave destination host blank to forward to a port on the managed target.",
             fields: [.init(id: "profile", label: "AWS profile (optional)", placeholder: "Default profile", required: false),
                      .init(id: "region", label: "Region (optional)", placeholder: "Configured region", required: false),
                      .init(id: "target", label: "Managed target", placeholder: "i-0123456789abcdef0"),
                      .init(id: "destination", label: "Destination host (optional)", required: false), localPort, remotePort]) { values in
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
        Self(id: "cloud-sql", name: "Google Cloud SQL Auth Proxy",
             guidance: "Requires Cloud SQL Auth Proxy v2 and Google Cloud credentials.",
             fields: [.init(id: "instance", label: "Instance connection name", placeholder: "project:region:instance"),
                      localPort]) { values in
            guard let instance = operand(values["instance"]), instance.split(separator: ":").count == 3,
                  let local = port(values["local"]) else { return nil }
            return ["cloud-sql-proxy", "--address=127.0.0.1", "--port=\(local)", "--", instance]
        },
        Self(id: "django", name: "Django Development Server", usesProjectFolder: true) { _ in
            ["python3", "manage.py", "runserver"]
        },
        Self(id: "rails", name: "Rails Development Server", usesProjectFolder: true) { _ in
            ["bin/rails", "server"]
        },
        Self(id: "wrangler", name: "Cloudflare Workers Development Server", usesProjectFolder: true) { _ in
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
