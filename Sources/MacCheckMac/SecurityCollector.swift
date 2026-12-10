#if os(macOS)
import Foundation
import Security
import MacCheckCore

/// Reads what the Security & Malware check needs. Read-only throughout:
/// - status queries via fixed-argument Apple tools (spctl/csrutil/fdesetup/socketfilterfw `--status`-style verbs);
/// - bundle Info.plists and launchd plists (world-readable files, no Full Disk Access);
/// - code signatures via the Security framework (reads the executable, never runs it).
/// Nothing is unloaded, quarantined, deleted or changed.
enum SecurityCollector {
    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }
    static func tilde(_ p: String) -> String { SecurityParsers.tildify(p, home: home) }

    static func collect() -> SecuritySnapshot {
        let started = Date()
        var s = SecuritySnapshot()
        s.gatekeeperEnabled = status(.spctl, ["--status"], parse: SecurityParsers.gatekeeper, name: "spctl --status")
        s.sipEnabled = status(.csrutil, ["status"], parse: SecurityParsers.sip, name: "csrutil status")
        s.fileVaultOn = status(.fdesetup, ["status"], parse: SecurityParsers.fileVault, name: "fdesetup status")
        s.firewallOn = status(.socketfilterfw, ["--getglobalstate"], parse: SecurityParsers.firewall, name: "Application Firewall")
        readXProtect(into: &s)
        s.securityResponsesSetting = securityResponses()
        s.startupItems = .value(startupItems(), source: .files("LaunchAgents / LaunchDaemons folders"))
        // Keep the whole check comfortably inside the scan's per-check deadline.
        let budget = max(3, 15 - Date().timeIntervalSince(started))
        s.apps = .value(appSignatures(budgetSeconds: budget), source: .api("Security framework (quick signature check)"))
        return s
    }

    // MARK: Status tools

    private static func status(_ tool: BoundedTool.Tool, _ args: [String], parse: (String) -> Bool?, name: String) -> Reading<Bool> {
        do {
            let data = try BoundedTool.run(tool, args, timeout: 4, maxOutputBytes: 16 * 1024, acceptAnyExit: true, includeStderr: true)
            if let v = parse(String(decoding: data, as: UTF8.self)) { return .value(v, source: .tool(name)) }
            return .unavailable(reason: "\(name) gave an answer MacCheck didn't recognise.")
        } catch {
            return .unavailable(reason: "\(name) couldn't be run: \(error).")
        }
    }

    // MARK: XProtect

    private static func readXProtect(into s: inout SecuritySnapshot) {
        // Newer macOS keeps updated definitions under /private/var/protected; older ones in /Library/Apple.
        let bundles = ["/private/var/protected/xprotect/XProtect.bundle",
                       "/Library/Apple/System/Library/CoreServices/XProtect.bundle"]
        var best: (version: String, date: Date?, path: String)?
        for b in bundles {
            let plist = b + "/Contents/Info.plist"
            guard let data = FileManager.default.contents(atPath: plist),
                  let version = SecurityParsers.bundleVersion(plistData: data) else { continue }
            let date = (try? FileManager.default.attributesOfItem(atPath: plist))?[.modificationDate] as? Date
            if let cur = best {
                let newer = version.compare(cur.version, options: .numeric) == .orderedDescending
                if newer { best = (version, date, b) }
            } else {
                best = (version, date, b)
            }
        }
        if let best {
            s.xprotectVersion = .value(best.version, source: .files("XProtect.bundle"))
            s.xprotectUpdated = best.date.map { .value($0, source: .files("XProtect.bundle (file date)")) }
                ?? .unavailable(reason: "The definitions' install date couldn't be read.")
        } else {
            s.xprotectVersion = .unavailable(reason: "XProtect's definitions weren't found where macOS normally keeps them.")
            s.xprotectUpdated = .unavailable(reason: "XProtect's definitions weren't found.")
        }
        let remediator = "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/Info.plist"
        if let data = FileManager.default.contents(atPath: remediator), let v = SecurityParsers.bundleVersion(plistData: data) {
            s.remediatorVersion = .value(v, source: .files("XProtect.app"))
        } else {
            s.remediatorVersion = .unavailable(reason: "XProtect Remediator wasn't found.")
        }
    }

    private static func securityResponses() -> Reading<Bool?> {
        let path = "/Library/Preferences/com.apple.SoftwareUpdate.plist"
        let data = FileManager.default.contents(atPath: path)
        guard let parsed = SecurityParsers.securityResponses(plistData: data) else {
            return .unavailable(reason: "Software Update's settings file couldn't be read.")
        }
        return .value(parsed, source: .files("com.apple.SoftwareUpdate settings"))
    }

    // MARK: Startup items

    private static func startupItems() -> [StartupItem] {
        let dirs: [(String, StartupItem.Scope)] = [
            (home + "/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .daemon),
        ]
        let fm = FileManager.default
        var out: [StartupItem] = []
        for (dir, scope) in dirs {
            // Hidden files included on purpose: a hidden launch item is itself a warning sign.
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names.sorted() where name.hasSuffix(".plist") {
                let plistPath = dir + "/" + name
                let fallbackLabel = String(name.dropLast(".plist".count))
                // Bounded read: launchd plists are tiny.
                guard let handle = FileHandle(forReadingAtPath: plistPath) else { continue }
                let data = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
                try? handle.close()
                guard let plist = SecurityParsers.launchPlist(data) else {
                    out.append(StartupItem(label: fallbackLabel, plistPath: tilde(plistPath), scope: scope, programPath: nil,
                                           programExists: false, signature: .notCollected, unreadable: true))
                    continue
                }
                let label = plist.label ?? fallbackLabel
                guard var program = plist.program, !program.isEmpty else {
                    out.append(StartupItem(label: label, plistPath: tilde(plistPath), scope: scope, programPath: nil,
                                           programExists: false, signature: .notCollected))
                    continue
                }
                if program.hasPrefix("~/") { program = home + program.dropFirst(1) }
                var script = SecurityParsers.isInterpreter(program) ? SecurityParsers.scriptArgument(plist.arguments) : nil
                if let s = script, s.hasPrefix("~/") { script = home + s.dropFirst(1) }
                let exists = fm.isExecutableFile(atPath: program) || fm.fileExists(atPath: program)
                out.append(StartupItem(label: label, plistPath: tilde(plistPath), scope: scope, programPath: tilde(program),
                                       scriptPath: script.map(tilde), programExists: exists,
                                       signature: exists ? quickSignature(URL(fileURLWithPath: program))
                                                         : .unavailable(reason: "Program not found.")))
            }
        }
        return out
    }

    // MARK: Apps

    private static func appSignatures(budgetSeconds: Double) -> AppSignatureScan {
        let fm = FileManager.default
        let ownPath = Bundle.main.bundleURL.standardizedFileURL.path
        var bundles: [URL] = []
        for root in ["/Applications", "/Applications/Utilities", home + "/Applications"] {
            guard let items = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    bundles.append(item)
                } else if root == "/Applications", item.lastPathComponent != "Utilities",
                          (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    for sub in (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    where sub.pathExtension == "app" { bundles.append(sub) }
                }
            }
        }
        bundles = bundles.filter { $0.standardizedFileURL.path != ownPath }

        let deadline = Date().addingTimeInterval(budgetSeconds)
        var entries: [AppSignatureEntry] = []
        var notChecked = 0
        for url in bundles {
            guard Date() < deadline else { notChecked += 1; continue }
            let path = url.standardizedFileURL.path
            let quarantined = getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0
            entries.append(AppSignatureEntry(name: url.deletingPathExtension().lastPathComponent, path: tilde(path),
                                             signature: quickSignature(url), isQuarantined: quarantined))
        }
        return AppSignatureScan(apps: entries, notChecked: notChecked)
    }

    /// Signature of an app bundle or a single program. Checks the executable's code against its signature
    /// but skips the (slow) full resource hash, so a large app takes milliseconds. No network access.
    static func quickSignature(_ url: URL) -> Reading<SignatureStatus> {
        let src = DataSource.api("Security framework (SecStaticCode)")
        var codeRef: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &codeRef) == errSecSuccess, let code = codeRef else {
            return .unavailable(reason: "The signature couldn't be read.")
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSDoNotValidateResources))
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, nil)
        if status == OSStatus(errSecCSUnsigned) { return .value(.unsigned, source: src) }
        if status != errSecSuccess {
            let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
            return .value(.invalid(reason: message), source: src)
        }
        var infoRef: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef)
        let info = infoRef as? [String: Any] ?? [:]
        let codeFlags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        if codeFlags & 0x2 != 0 { return .value(.adHoc, source: src) } // kSecCodeSignatureAdhoc
        var req: SecRequirement?
        var apple = false
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let r = req {
            apple = SecStaticCodeCheckValidity(code, flags, r) == errSecSuccess
        }
        return .value(.valid(notarized: nil, teamIdentifier: info[kSecCodeInfoTeamIdentifier as String] as? String,
                             isAppleSigned: apple), source: src)
    }
}
#endif
