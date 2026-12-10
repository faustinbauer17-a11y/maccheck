import Foundation

// Security & Malware check: raw data and the parsers that read it.
//
// MacCheck has no virus database of its own and never claims to. Finding and removing known Mac
// malware is the job of XProtect, which is built into macOS and runs on its own. This check:
//   • confirms the built-in protections are switched on and XProtect's data is recent;
//   • looks at what starts automatically (launch agents and daemons) and at installed apps,
//     and points out the signs that deserve a closer look: broken or missing code signatures,
//     programs hidden in unusual places, startup items that run scripts.
// Everything is read-only. Nothing is quarantined, deleted, unloaded or changed.

/// A launch agent or daemon: something macOS starts automatically.
public struct StartupItem: Codable, Sendable, Equatable, Hashable {
    public enum Scope: String, Codable, Sendable {
        /// ~/Library/LaunchAgents — starts when this user logs in.
        case userAgent
        /// /Library/LaunchAgents — starts for every user at login.
        case globalAgent
        /// /Library/LaunchDaemons — starts at boot, runs as root.
        case daemon

        public var title: String {
            switch self {
            case .userAgent: return "Starts at your login"
            case .globalAgent: return "Starts at every login"
            case .daemon: return "Starts with the Mac (as administrator)"
            }
        }
    }

    /// The `Label` from the plist, or the file name if missing.
    public var label: String
    /// Path of the .plist (home folder shown as `~`).
    public var plistPath: String
    public var scope: Scope
    /// The program it runs (`Program`, or the first `ProgramArguments` entry). Home shown as `~`.
    public var programPath: String?
    /// When the program is a script interpreter, the script it is given (if any).
    public var scriptPath: String?
    /// Whether the program file exists.
    public var programExists: Bool
    public var signature: Reading<SignatureStatus>
    /// The plist couldn't be parsed.
    public var unreadable: Bool

    public init(label: String, plistPath: String, scope: Scope, programPath: String?, scriptPath: String? = nil,
                programExists: Bool, signature: Reading<SignatureStatus>, unreadable: Bool = false) {
        self.label = label
        self.plistPath = plistPath
        self.scope = scope
        self.programPath = programPath
        self.scriptPath = scriptPath
        self.programExists = programExists
        self.signature = signature
        self.unreadable = unreadable
    }

    public static func == (a: StartupItem, b: StartupItem) -> Bool { a.plistPath == b.plistPath && a.label == b.label }
    public func hash(into h: inout Hasher) { h.combine(plistPath); h.combine(label) }
}

/// One installed app's code signature (quick check of the executable, no network).
public struct AppSignatureEntry: Codable, Sendable, Equatable {
    public var name: String
    /// Home shown as `~`.
    public var path: String
    public var signature: Reading<SignatureStatus>
    public var isQuarantined: Bool?

    public init(name: String, path: String, signature: Reading<SignatureStatus>, isQuarantined: Bool? = nil) {
        self.name = name
        self.path = path
        self.signature = signature
        self.isQuarantined = isQuarantined
    }
}

public struct AppSignatureScan: Codable, Sendable, Equatable {
    public var apps: [AppSignatureEntry]
    /// Apps found but not checked because the time budget ran out.
    public var notChecked: Int

    public init(apps: [AppSignatureEntry], notChecked: Int = 0) {
        self.apps = apps
        self.notChecked = notChecked
    }
}

public struct SecuritySnapshot: Codable, Sendable, Equatable {
    /// Gatekeeper ("assessments enabled").
    public var gatekeeperEnabled: Reading<Bool>
    /// System Integrity Protection.
    public var sipEnabled: Reading<Bool>
    public var fileVaultOn: Reading<Bool>
    public var firewallOn: Reading<Bool>
    /// XProtect's malware definitions: version and when they were last installed.
    public var xprotectVersion: Reading<String>
    public var xprotectUpdated: Reading<Date>
    /// XProtect Remediator (the part that scans for and removes known malware in the background).
    public var remediatorVersion: Reading<String>
    /// "Install Security Responses and system files" in Software Update. Nil inside = not changed from the default.
    public var securityResponsesSetting: Reading<Bool?>
    public var startupItems: Reading<[StartupItem]>
    public var apps: Reading<AppSignatureScan>

    public init(gatekeeperEnabled: Reading<Bool> = .notCollected, sipEnabled: Reading<Bool> = .notCollected,
                fileVaultOn: Reading<Bool> = .notCollected, firewallOn: Reading<Bool> = .notCollected,
                xprotectVersion: Reading<String> = .notCollected, xprotectUpdated: Reading<Date> = .notCollected,
                remediatorVersion: Reading<String> = .notCollected,
                securityResponsesSetting: Reading<Bool?> = .notCollected,
                startupItems: Reading<[StartupItem]> = .notCollected, apps: Reading<AppSignatureScan> = .notCollected) {
        self.gatekeeperEnabled = gatekeeperEnabled
        self.sipEnabled = sipEnabled
        self.fileVaultOn = fileVaultOn
        self.firewallOn = firewallOn
        self.xprotectVersion = xprotectVersion
        self.xprotectUpdated = xprotectUpdated
        self.remediatorVersion = remediatorVersion
        self.securityResponsesSetting = securityResponsesSetting
        self.startupItems = startupItems
        self.apps = apps
    }
}

// MARK: - Parsers (pure, unit-tested)

public enum SecurityParsers {
    /// `spctl --status` → "assessments enabled" / "assessments disabled".
    public static func gatekeeper(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("assessments enabled") { return true }
        if s.contains("assessments disabled") { return false }
        return nil
    }

    /// `csrutil status` → "System Integrity Protection status: enabled." (or "disabled.", or "unknown (Custom Configuration)").
    public static func sip(_ output: String) -> Bool? {
        let s = output.lowercased()
        guard let r = s.range(of: "system integrity protection status:") else { return nil }
        let rest = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("enabled") { return true }
        if rest.hasPrefix("disabled") { return false }
        // "unknown (Custom Configuration)" means parts are switched off.
        if rest.hasPrefix("unknown") { return false }
        return nil
    }

    /// `fdesetup status` → "FileVault is On." / "FileVault is Off."
    public static func fileVault(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("filevault is on") { return true }
        if s.contains("filevault is off") { return false }
        return nil
    }

    /// `socketfilterfw --getglobalstate` → "Firewall is enabled. (State = 1)" / "Firewall is disabled. (State = 0)".
    /// "blocking all" (State = 2) also counts as on.
    public static func firewall(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("state = 0") || s.contains("firewall is disabled") { return false }
        if s.contains("state = 1") || s.contains("state = 2") || s.contains("firewall is enabled")
            || s.contains("blocking all") { return true }
        return nil
    }

    /// A bundle's `CFBundleShortVersionString` (falls back to `CFBundleVersion`).
    public static func bundleVersion(plistData: Data) -> String? {
        guard let dict = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any] else { return nil }
        return (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String)
    }

    /// Reads `ConfigDataInstall` from com.apple.SoftwareUpdate. Returns nil inside when the key is absent (default).
    public static func securityResponses(plistData: Data?) -> Bool?? {
        guard let data = plistData else { return .some(nil) }
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        if let b = dict["ConfigDataInstall"] as? Bool { return .some(b) }
        if let n = dict["ConfigDataInstall"] as? NSNumber { return .some(n.boolValue) }
        return .some(nil)
    }

    public struct LaunchPlist: Equatable {
        public var label: String?
        public var program: String?
        public var arguments: [String]
    }

    /// The parts of a launchd plist MacCheck looks at.
    public static func launchPlist(_ data: Data) -> LaunchPlist? {
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let args = (dict["ProgramArguments"] as? [Any])?.compactMap { $0 as? String } ?? []
        return LaunchPlist(label: dict["Label"] as? String, program: (dict["Program"] as? String) ?? args.first, arguments: args)
    }

    /// Script interpreters. A startup item that runs one of these is really running a script.
    public static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "python", "python3", "python2", "perl", "ruby",
        "osascript", "node", "php", "env",
    ]

    public static func isInterpreter(_ path: String) -> Bool {
        interpreters.contains((path as NSString).lastPathComponent.lowercased())
    }

    /// For `/bin/bash -c …` or `/usr/bin/python3 /path/script.py`: the first argument that looks like a file path.
    public static func scriptArgument(_ arguments: [String]) -> String? {
        arguments.dropFirst().first { $0.hasPrefix("/") || $0.hasPrefix("~") }
    }

    /// Locations where legitimate software rarely puts programs that start automatically.
    public static func unusualLocation(_ path: String) -> String? {
        let lower = path.lowercased()
        if lower.hasPrefix("/tmp/") || lower.hasPrefix("/private/tmp/") || lower.hasPrefix("/var/tmp/")
            || lower.hasPrefix("/private/var/tmp/") || lower.hasPrefix("/private/var/folders/") {
            return "a temporary folder"
        }
        if lower.hasPrefix("/users/shared/") { return "the shared Users folder" }
        let components = path.split(separator: "/")
        if components.dropLast().contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) {
            return "a hidden folder"
        }
        if let last = components.last, last.hasPrefix(".") { return "a hidden file" }
        return nil
    }

    /// Replaces the home folder prefix with `~` so paths don't carry the account name.
    public static func tildify(_ path: String, home: String) -> String {
        guard !home.isEmpty, home != "/" else { return path }
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }
}
