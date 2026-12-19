import Foundation

public struct ProcessNode: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    public let executable: String
    public let argv: [String]
    public let cwd: String?

    public init(
        pid: Int32,
        ppid: Int32,
        name: String,
        executable: String,
        argv: [String],
        cwd: String? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.executable = executable
        self.argv = argv
        self.cwd = cwd
    }
}

public struct TouchRequester: Equatable, Hashable, Codable, Sendable {
    public enum SourceKind: String, Codable, Sendable {
        case ssh
        case gitCommit
        case gpg
        case browser
        case app
        case unknown
    }

    public let title: String
    public let detail: String?
    public let agent: String?
    public let sourceKind: SourceKind

    public init(
        title: String,
        detail: String? = nil,
        agent: String? = nil,
        sourceKind: SourceKind = .unknown
    ) {
        self.title = title
        self.detail = detail
        self.agent = agent
        self.sourceKind = sourceKind
    }
}

public struct GitSignContext: Equatable, Sendable {
    public let repoName: String
    public let commitSubject: String?

    public init(repoName: String, commitSubject: String?) {
        self.repoName = repoName
        self.commitSubject = commitSubject
    }
}

public enum RequesterResolver {
    private static let agentNames: [String: String] = [
        "claude": "Claude Code",
        "codex": "Codex",
        "gemini": "Gemini CLI",
        "agy": "Antigravity",
        "Antigravity": "Antigravity",
        "t3": "T3 Code",
        "t3-code": "T3 Code",
        "T3 Code": "T3 Code",
        "copilot": "Copilot CLI",
        "cursor-agent": "Cursor",
        "Cursor": "Cursor",
        "Windsurf": "Windsurf",
        "opencode": "OpenCode",
        "aider": "Aider",
        "amp": "Amp",
        "goose": "Goose",
        "pi": "Pi",
    ]

    private static let interpreters: Set<String> = ["node", "bun", "deno", "ruby", "perl"]

    private static let browserApps: Set<String> = [
        "Google Chrome",
        "Safari",
        "Firefox",
        "Arc",
        "Brave Browser",
        "Dia",
        "Zen",
        "Orion",
        "Microsoft Edge",
        "Vivaldi",
    ]

    /// OpenSSH flags that consume the following argv token.
    private static let sshFlagsWithArg: Set<Character> = [
        "B", "b", "c", "D", "E", "e", "F", "I", "i", "J", "L", "l",
        "m", "O", "o", "P", "p", "Q", "R", "S", "W", "w",
    ]

    public static func resolve(
        chain: [ProcessNode],
        gitContext: (String) -> GitSignContext? = { _ in nil }
    ) -> TouchRequester? {
        guard !chain.isEmpty else { return nil }
        let agent = detectAgent(in: chain)

        // 1. Git commit / tag signing via ssh-keygen -Y sign
        if let keygen = chain.first(where: { isSSHKeygenSign($0) }) {
            let cwd = keygen.cwd ?? chain.first(where: { $0.name == "git" })?.cwd
            if let cwd, let ctx = gitContext(cwd) {
                let title = ctx.commitSubject ?? "Sign commit"
                return TouchRequester(
                    title: title,
                    detail: "git · \(ctx.repoName)",
                    agent: agent,
                    sourceKind: .gitCommit
                )
            }
            return TouchRequester(
                title: "Sign with SSH key",
                detail: "ssh-keygen",
                agent: agent,
                sourceKind: .gitCommit
            )
        }

        // 2. OpenSSH connection (ssh -> ssh-sk-helper, or direct ssh)
        if let sshNode = chain.first(where: { isSSHBinary($0) }),
           let parsed = parseSSHCommand(argv: sshNode.argv)
        {
            if let remote = parsed.remoteCommand {
                let compact = summarizeRemoteCommand(remote)
                return TouchRequester(
                    title: parsed.destination,
                    detail: compact,
                    agent: agent,
                    sourceKind: .ssh
                )
            }
            return TouchRequester(
                title: parsed.destination,
                detail: "ssh",
                agent: agent,
                sourceKind: .ssh
            )
        }

        // 3. OpenPGP / GPG signing or decryption
        if let gpgNode = chain.first(where: { $0.name == "gpg" || $0.name == "gpg2" }) {
            if let gitNode = chain.first(where: { $0.name == "git" }),
               let cwd = gitNode.cwd ?? gpgNode.cwd,
               let ctx = gitContext(cwd)
            {
                return TouchRequester(
                    title: ctx.commitSubject ?? "Sign commit",
                    detail: "gpg · \(ctx.repoName)",
                    agent: agent,
                    sourceKind: .gpg
                )
            }
            let action = gpgAction(argv: gpgNode.argv)
            return TouchRequester(
                title: action,
                detail: "gpg",
                agent: agent,
                sourceKind: .gpg
            )
        }

        // 4. macOS .app bundle (browsers, 1Password, terminal, etc.)
        for node in chain {
            if let app = appBundleName(from: node.executable) {
                let kind: TouchRequester.SourceKind = browserApps.contains(app) ? .browser : .app
                let detail = kind == .browser ? "WebAuthn" : node.name
                return TouchRequester(
                    title: app,
                    detail: detail == app ? nil : detail,
                    agent: agent,
                    sourceKind: kind
                )
            }
        }

        // 5. Fallback to leaf process <- parent
        let leaf = chain[0].name
        let parent = chain.count > 1 ? chain[1].name : nil
        return TouchRequester(
            title: leaf,
            detail: parent.map { "from \($0)" },
            agent: agent,
            sourceKind: .unknown
        )
    }

    public static func detectAgent(in chain: [ProcessNode]) -> String? {
        for node in chain {
            if let match = agentName(executable: node.executable, argv: node.argv) {
                return match
            }
        }
        return nil
    }

    public static func agentName(executable: String, argv: [String]) -> String? {
        let components = argv.prefix(2).map { ($0 as NSString).lastPathComponent }
        let firstIsInterpreter = components.first.map {
            interpreters.contains($0) || $0.hasPrefix("python")
        } ?? false
        let app = appBundleName(from: executable)

        var candidates: [String] = []
        if let first = components.first {
            candidates.append(first)
        }
        if firstIsInterpreter, components.count > 1 {
            candidates.append(components[1])
        }
        if let app {
            candidates.append(app)
        }
        let execName = (executable as NSString).lastPathComponent
        if !execName.isEmpty {
            candidates.append(execName)
        }

        for candidate in candidates {
            if let label = agentNames[candidate] {
                return label
            }
        }
        return nil
    }

    public static func appBundleName(from executablePath: String) -> String? {
        executablePath
            .split(separator: "/")
            .first { $0.hasSuffix(".app") }
            .map { String($0.dropLast(4)) }
    }

    public static func parseSSHCommand(argv: [String]) -> (destination: String, remoteCommand: String?)? {
        guard argv.count >= 2 else { return nil }
        var index = 1
        var userOverride: String?

        while index < argv.count {
            let arg = argv[index]
            if arg == "--" {
                index += 1
                break
            }
            if arg.hasPrefix("-"), arg.count > 1 {
                let flags = Array(arg.dropFirst())
                var consumedNext = false
                for (offset, flag) in flags.enumerated() {
                    if sshFlagsWithArg.contains(flag) {
                        if offset == flags.count - 1 {
                            if flag == "l", index + 1 < argv.count {
                                userOverride = argv[index + 1]
                            }
                            index += 1
                            consumedNext = true
                        } else if flag == "l" {
                            userOverride = String(flags[(offset + 1)...])
                        }
                        break
                    }
                }
                _ = consumedNext
                index += 1
                continue
            }
            break
        }

        guard index < argv.count else { return nil }
        var destination = argv[index]
        if destination.hasPrefix("ssh://") {
            destination = String(destination.dropFirst("ssh://".count))
        }
        if let userOverride, !destination.contains("@") {
            destination = "\(userOverride)@\(destination)"
        }
        let rest = argv[(index + 1)...].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (destination, rest.isEmpty ? nil : rest)
    }

    public static func extractCommitSubject(from message: String) -> String? {
        for rawLine in message.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.count > 72 {
                return String(line.prefix(71)) + "…"
            }
            return line
        }
        return nil
    }

    /// Parses `"pid 1742, ssh-sk-helper"` from IORegistry `IOUserClientCreator`.
    public static func parseCreatorPID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return Int32(digits)
    }

    private static func isSSHKeygenSign(_ node: ProcessNode) -> Bool {
        let base = (node.executable as NSString).lastPathComponent
        guard node.name == "ssh-keygen" || base == "ssh-keygen" else { return false }
        return node.argv.contains("sign")
    }

    private static func isSSHBinary(_ node: ProcessNode) -> Bool {
        let base = (node.executable as NSString).lastPathComponent
        return node.name == "ssh" || base == "ssh"
    }

    private static func gpgAction(argv: [String]) -> String {
        if argv.contains("--decrypt") || argv.contains("-d") { return "Decrypt with OpenPGP" }
        if argv.contains("--sign") || argv.contains("--clearsign") || argv.contains("--detach-sign")
            || argv.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("s") })
        {
            return "Sign with OpenPGP"
        }
        return "OpenPGP operation"
    }

    private static func summarizeRemoteCommand(_ remote: String) -> String {
        if remote.hasPrefix("git-upload-pack") {
            let repo = remote.dropFirst("git-upload-pack".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            return "git fetch · \(repo)"
        }
        if remote.hasPrefix("git-receive-pack") {
            let repo = remote.dropFirst("git-receive-pack".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            return "git push · \(repo)"
        }
        return remote.count > 56 ? String(remote.prefix(55)) + "…" : remote
    }
}
