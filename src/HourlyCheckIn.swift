import Foundation
import Darwin

struct CheckInSchedule: Codable {
    static let interval: TimeInterval = 60 * 60

    var accountIDs: [UUID] = []
    var nextRun: Date?
    var results: [UUID: CheckInResult] = [:]

    mutating func enable(for ids: [UUID], at now: Date) {
        accountIDs = ids
        results = results.filter { ids.contains($0.key) }
        nextRun = now.addingTimeInterval(Self.interval)
    }

    func isDue(at now: Date) -> Bool {
        nextRun.map { $0 <= now } ?? false
    }

    mutating func begin(at now: Date) {
        // Schedule from the actual start so sleep and app downtime never queue a burst.
        if nextRun != nil { nextRun = now.addingTimeInterval(Self.interval) }
    }
}

struct CheckInResult: Codable {
    enum Status: String, Codable, Equatable {
        case succeeded, unavailable, signInRequired, workspaceMismatch
        case desktopUnavailable, unsupported, rateLimited, timedOut, failed

        var title: String {
            switch self {
            case .succeeded: return "Succeeded"
            case .unavailable: return "Account unavailable"
            case .signInRequired: return "Reauthenticate in CodexBar"
            case .workspaceMismatch: return "Account or workspace changed"
            case .desktopUnavailable: return "Signed Codex desktop app unavailable"
            case .unsupported: return "Update the Codex desktop app"
            case .rateLimited: return "Usage limit reached"
            case .timedOut: return "Timed out"
            case .failed: return "Request failed"
            }
        }
    }

    let status: Status
    let date: Date
}

struct CheckInAccount: Decodable {
    let id: UUID
    let email: String
    let workspaceAccountID: String?
    let workspaceLabel: String?
    let managedHomePath: String

    var label: String {
        guard let workspaceLabel, !workspaceLabel.isEmpty else { return email }
        return "\(email) · \(workspaceLabel)"
    }
}

struct CheckInAccounts {
    let applicationSupport: URL

    private struct Registry: Decodable {
        let accounts: [CheckInAccount]
    }

    func load() -> [CheckInAccount]? {
        let registry = applicationSupport.appendingPathComponent("CodexBar/managed-codex-accounts.json")
        guard let data = privateFile(registry),
              let accounts = try? JSONDecoder().decode(Registry.self, from: data).accounts,
              Set(accounts.map(\.id)).count == accounts.count else { return nil }
        return accounts
    }

    func checkedHome(for account: CheckInAccount) -> (URL?, CheckInResult.Status) {
        let root = applicationSupport.appendingPathComponent("CodexBar/managed-codex-homes", isDirectory: true)
        guard account.managedHomePath.hasPrefix("/"),
              let properties = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              properties.isDirectory == true, properties.isSymbolicLink == false else {
            return (nil, .unavailable)
        }
        let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true).standardizedFileURL
        let resolved = home.resolvingSymlinksInPath()
        guard home.deletingLastPathComponent().path == root.standardizedFileURL.path,
              resolved.deletingLastPathComponent().path == root.resolvingSymlinksInPath().path,
              let properties = try? home.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              properties.isDirectory == true, properties.isSymbolicLink == false else {
            return (nil, .unavailable)
        }
        guard let data = privateFile(resolved.appendingPathComponent("auth.json")),
              let auth = try? JSONDecoder().decode(CheckInAuth.self, from: data),
              auth.mode == "chatgpt", auth.apiKey?.isEmpty != false,
              let tokens = auth.tokens, let claims = tokens.identity,
              let email = claims.email, !email.isEmpty else { return (nil, .signInRequired) }
        // The registry can select a different workspace from the native login in this home.
        guard !account.email.isEmpty, email.caseInsensitiveCompare(account.email) == .orderedSame,
              let workspace = account.workspaceAccountID, !workspace.isEmpty,
              tokens.accountID == workspace else { return (nil, .workspaceMismatch) }
        return (resolved, .succeeded)
    }

    private func privateFile(_ url: URL) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = 1024 * 1024
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}

private struct CheckInAuth: Decodable {
    struct Tokens: Decodable {
        let idToken: String
        let accountID: String?
        enum CodingKeys: String, CodingKey {
            case idToken = "id_token"
            case accountID = "account_id"
        }

        struct Identity: Decodable { let email: String? }

        var identity: Identity? {
            let segments = idToken.split(separator: ".")
            guard segments.count == 3 else { return nil }
            var payload = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            guard let data = Data(base64Encoded: payload) else { return nil }
            // Match local metadata only. Codex authenticates and refreshes the saved login.
            return try? JSONDecoder().decode(Identity.self, from: data)
        }
    }

    let mode: String?
    let apiKey: String?
    let tokens: Tokens?
    enum CodingKeys: String, CodingKey {
        case mode = "auth_mode"
        case apiKey = "OPENAI_API_KEY"
        case tokens
    }
}

enum CheckInRunner {
    static let arguments = [
        "exec", "--json", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
        "--sandbox", "read-only", "-c", "approval_policy=\"never\"",
        "-c", "model_provider=\"openai\"", "-c", "cli_auth_credentials_store=\"file\"",
        "-c", "web_search=\"disabled\"", "--disable", "shell_tool", "--disable", "unified_exec",
        "--disable", "apps", "--disable", "hooks", "--disable", "plugins", "hi",
    ]

    static func run(accountID: UUID, accounts: CheckInAccounts, using host: HostInstallation) -> CheckInResult.Status? {
        guard !Task.isCancelled else { return nil }
        guard let account = accounts.load()?.first(where: { $0.id == accountID }) else { return .unavailable }
        let (home, status) = accounts.checkedHome(for: account)
        guard let home else { return status }
        guard HostInstallation.isTrustedExecutable(host.executableURL) else { return .desktopUnavailable }
        return execute(host.executableURL, home: home)
    }

    // Takes an executable argument so tests can exercise subprocess behavior without a model request.
    static func execute(_ executable: URL, home: URL, timeout: TimeInterval = 60) -> CheckInResult.Status? {
        guard !Task.isCancelled else { return nil }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("codex-check-in-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: directory) }
            let diagnostic = directory.appendingPathComponent("diagnostic")
            guard fm.createFile(atPath: diagnostic.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return .failed }
            let output = try FileHandle(forUpdating: diagnostic)
            defer { try? output.close() }

            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = validationEnvironment(ProcessInfo.processInfo.environment, codexHome: home)
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            try process.run()

            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while process.isRunning, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                process.terminate()
                let stop = ProcessInfo.processInfo.systemUptime + 1
                while process.isRunning, ProcessInfo.processInfo.systemUptime < stop { Thread.sleep(forTimeInterval: 0.05) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                return Task.isCancelled ? nil : .timedOut
            }
            guard !Task.isCancelled else { return nil }
            let length = try output.seekToEnd()
            try output.seek(toOffset: length > 65_536 ? length - 65_536 : 0)
            let data = try output.read(upToCount: 65_536) ?? Data()
            return classify(exitCode: process.terminationStatus, output: data)
        } catch {
            return .failed
        }
    }

    static func classify(exitCode: Int32, output: Data) -> CheckInResult.Status {
        let diagnostic = String(decoding: output, as: UTF8.self).lowercased()
        if exitCode == 0, diagnostic.split(separator: "\n").contains(where: { line in
            guard let event = try? JSONDecoder().decode(CheckInEvent.self, from: Data(line.utf8)) else { return false }
            return event.type == "turn.completed"
        }) { return .succeeded }
        if diagnostic.contains("usage limit") || diagnostic.contains("rate limit") || diagnostic.contains("429 too many requests") {
            return .rateLimited
        }
        if diagnostic.contains("not logged in") || diagnostic.contains("401 unauthorized") ||
            diagnostic.contains("please run `codex login`") || diagnostic.contains("refresh token") {
            return .signInRequired
        }
        if diagnostic.contains("unexpected argument") || diagnostic.contains("unknown feature") { return .unsupported }
        return .failed
    }

    private struct CheckInEvent: Decodable { let type: String }
}
