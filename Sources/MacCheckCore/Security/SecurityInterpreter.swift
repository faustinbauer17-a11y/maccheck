import Foundation

extension SettingsLinks {
    public static let security = SystemSettingsLink(title: "Open Privacy & Security", path: "System Settings → Privacy & Security → Security",
                                                    url: "x-apple.systempreferences:com.apple.preference.security")
    public static let fileVault = SystemSettingsLink(title: "Open FileVault settings", path: "System Settings → Privacy & Security → FileVault",
                                                     url: "x-apple.systempreferences:com.apple.preference.security?FileVault")
    public static let firewall = SystemSettingsLink(title: "Open Firewall settings", path: "System Settings → Network → Firewall",
                                                    url: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")
}

extension Interpret {
    /// XProtect's definitions normally update every few weeks. Older than this is worth a look.
    public static let xprotectStaleDays = 60
    /// Keep the findings list readable on a Mac with many flagged items.
    static let maxItemFindings = 15

    public static func security(_ s: SecuritySnapshot, now: Date = Date(), started: Date = Date(),
                                isSample: Bool = false) -> CheckResult {
        var b = ResultBuilder(id: "security", area: .security, title: DiagnosticArea.security.title, started: started, isSample: isSample)
        b.limit("MacCheck has no virus database of its own. Finding and removing known Mac malware is done by XProtect, which is built into macOS and runs automatically; MacCheck checks that it is on and up to date.")
        b.limit("A valid signature means an app comes from an identified developer and hasn't been changed since it was signed. It does not prove the app is harmless.")
        b.limit("Browser extensions, configuration profiles and login items added in System Settings aren't inspected: reading them needs permissions MacCheck doesn't ask for.")
        b.limit("MacCheck never deletes, quarantines, unloads or disables anything. It only reads and reports.")

        protections(s, now: now, into: &b)
        startupItems(s.startupItems, into: &b)
        apps(s.apps, into: &b)

        let concerns = b.findings.contains { $0.kind == .problem || $0.kind == .warning }
        if !concerns && (s.startupItems.value != nil || s.apps.value != nil) {
            b.finding("security.clean", .fact, "No signs of malware found",
                      "Nothing MacCheck looks at stood out: protections are on, and startup items and apps are signed and in normal places. This is a check for warning signs, not a guarantee.")
        }
        return b.build(summary: concerns ? nil : "Built-in protections are on and nothing suspicious stood out.")
    }

    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: d)
    }

    // MARK: Built-in protections

    private static func protections(_ s: SecuritySnapshot, now: Date, into b: inout ResultBuilder) {
        b.add(s.xprotectVersion, key: "security.xprotect", label: "XProtect (malware definitions)", evidence: .reportedBySystem) { "Version \($0)" }
        b.add(s.xprotectUpdated, key: "security.xprotectUpdated", label: "XProtect last updated",
              numeric: { $0.timeIntervalSince1970 }) { shortDate($0) }
        b.add(s.remediatorVersion, key: "security.remediator", label: "XProtect Remediator", evidence: .reportedBySystem,
              reportUnavailable: false) { "Version \($0)" }

        if let updated = s.xprotectUpdated.value {
            let days = Int(now.timeIntervalSince(updated) / 86_400)
            if days > xprotectStaleDays {
                b.finding("security.xprotect.stale", .warning, "Malware definitions are \(days) days old",
                          "Apple usually updates XProtect every few weeks. Old definitions can miss newer malware. This often means updates are paused or the Mac hasn't been online for a while.",
                          advice: ["Open Software Update and install any available updates.",
                                   "Make sure \"Install Security Responses and system files\" is on (Software Update → Automatic Updates ⓘ)."],
                          links: [SettingsLinks.softwareUpdate])
            }
        }

        b.add(s.gatekeeperEnabled, key: "security.gatekeeper", label: "Gatekeeper", evidence: .reportedBySystem) { $0 ? "On" : "Off" }
        if s.gatekeeperEnabled.value == false {
            b.finding("security.gatekeeper.off", .problem, "Gatekeeper is turned off",
                      "Gatekeeper checks downloaded apps before they open. With it off, any app can run without a check — a common way malware gets in.",
                      evidence: .reportedBySystem,
                      advice: ["In Privacy & Security, under \"Allow applications from\", choose \"App Store & Known Developers\"."],
                      links: [SettingsLinks.security])
        }

        b.add(s.sipEnabled, key: "security.sip", label: "System Integrity Protection", evidence: .reportedBySystem) { $0 ? "On" : "Off or partly off" }
        if s.sipEnabled.value == false {
            b.finding("security.sip.off", .problem, "System Integrity Protection is off",
                      "SIP stops anything, even with an administrator password, from changing protected parts of macOS. It is on unless someone switched it off on purpose from macOS Recovery.",
                      evidence: .reportedBySystem,
                      advice: ["If you didn't turn it off yourself, ask someone you trust or Apple Support to turn it back on. It can only be changed from macOS Recovery."])
        }

        switch s.securityResponsesSetting {
        case let .value(setting, src):
            let display = setting.map { $0 ? "On" : "Off" } ?? "On (macOS default)"
            b.add(.value(display, source: src), key: "security.responses", label: "Automatic security responses") { $0 }
            if setting == false {
                b.finding("security.responses.off", .warning, "Automatic security responses are off",
                          "\"Install Security Responses and system files\" is what keeps XProtect's malware definitions current.",
                          advice: ["Software Update → Automatic Updates (ⓘ) → turn on \"Install Security Responses and system files\"."],
                          links: [SettingsLinks.softwareUpdate])
            }
        case let .unavailable(reason):
            b.finding("security.responses.unavailable", .unavailable, "Automatic security responses: not available", reason)
        }

        b.add(s.fileVaultOn, key: "security.filevault", label: "FileVault (disk encryption)", evidence: .reportedBySystem) { $0 ? "On" : "Off" }
        if s.fileVaultOn.value == false {
            b.finding("security.filevault.off", .warning, "FileVault is off",
                      "Not related to viruses, but without FileVault anyone who takes this Mac can read its files by starting it from another disk.",
                      evidence: .reportedBySystem,
                      advice: ["Turn on FileVault and keep the recovery key somewhere safe (not on this Mac)."],
                      links: [SettingsLinks.fileVault])
        }

        b.add(s.firewallOn, key: "security.firewall", label: "Firewall", evidence: .reportedBySystem, reportUnavailable: false) { $0 ? "On" : "Off" }
        if s.firewallOn.value == false {
            b.finding("security.firewall.off", .fact, "Firewall is off",
                      "That's the macOS default and is fine on a home network behind a router. Turning it on adds protection on public Wi-Fi.",
                      evidence: .reportedBySystem, links: [SettingsLinks.firewall])
        }
    }

    // MARK: Startup items

    private static func startupItems(_ reading: Reading<[StartupItem]>, into b: inout ResultBuilder) {
        guard case let .value(items, src) = reading else {
            b.add(reading, key: "security.startupItems", label: "Startup items") { _ in "" }
            return
        }
        var flagged = 0
        var trusted: [String] = []
        var leftovers: [String] = []
        var emitted = 0

        func emit(_ id: String, _ kind: FindingKind, _ title: String, _ detail: String, confidence: Confidence? = nil) {
            flagged += 1
            guard emitted < maxItemFindings else { return }
            emitted += 1
            b.finding(id, kind, title, detail, confidence: confidence,
                      advice: ["If you don't recognise it, look up the name or ask someone you trust before removing anything.",
                               "Most startup items can be switched off in Login Items & Extensions (\"Allow in the Background\")."],
                      links: [SettingsLinks.loginItems])
        }

        for item in items {
            let where_ = "\(item.scope.title). Settings file: \(item.plistPath)"
            if item.unreadable {
                emit("security.startup.unreadable.\(item.plistPath)", .warning, "Startup item can't be read: \(item.label)",
                     "The settings file isn't a valid launch item. \(where_)")
                continue
            }
            guard let program = item.programPath else {
                emit("security.startup.noprogram.\(item.plistPath)", .warning, "Startup item with no program: \(item.label)",
                     "It doesn't say which program it runs. \(where_)")
                continue
            }
            if !item.programExists {
                leftovers.append(item.label)
                continue
            }
            if let place = SecurityParsers.unusualLocation(item.scriptPath ?? program) {
                emit("security.startup.location.\(item.plistPath)", .warning, "Startup item runs from \(place): \(item.label)",
                     "It runs \(item.scriptPath ?? program). Normal apps don't install startup programs there; adware and malware often do. \(where_)",
                     confidence: .medium)
                continue
            }
            if case let .value(sig, _) = item.signature {
                switch sig {
                case let .invalid(reason):
                    emit("security.startup.invalid.\(item.plistPath)", .problem, "Startup item with a broken signature: \(item.label)",
                         "The program \(program) has a signature that doesn't match its contents (\(reason)). It was changed after signing or is damaged. \(where_)",
                         confidence: .medium)
                    continue
                case .unsigned, .adHoc:
                    if SecurityParsers.isInterpreter(program) {
                        let script = item.scriptPath.map { " the script \($0)" } ?? " a script"
                        emit("security.startup.script.\(item.plistPath)", .warning, "Startup item runs a script: \(item.label)",
                             "It uses \((program as NSString).lastPathComponent) to run\(script). Scripts have no signature, so macOS can't confirm who made it. Some legitimate tools do this; so does a lot of adware. \(where_)",
                             confidence: .low)
                    } else {
                        emit("security.startup.unsigned.\(item.plistPath)", .warning, "Startup item from an unidentified developer: \(item.label)",
                             "The program \(program) isn't signed by an identified developer. That's not proof of anything bad, but it's worth knowing what it is. \(where_)",
                             confidence: .low)
                    }
                    continue
                case let .valid(_, team, apple):
                    if SecurityParsers.isInterpreter(program) && !apple {
                        // A signed interpreter outside the system: unusual but not alarming.
                        trusted.append(item.label)
                    } else if SecurityParsers.isInterpreter(program) {
                        let script = item.scriptPath.map { " the script \($0)" } ?? " a script"
                        emit("security.startup.script.\(item.plistPath)", .warning, "Startup item runs a script: \(item.label)",
                             "It uses the system's \((program as NSString).lastPathComponent) to run\(script). Scripts have no signature, so macOS can't confirm who made it. Some legitimate tools do this; so does a lot of adware. \(where_)",
                             confidence: .low)
                    } else {
                        trusted.append(team.map { "\(item.label) (\($0))" } ?? item.label)
                    }
                }
            } else {
                trusted.append(item.label + " (signature not checked)")
            }
        }

        b.add(.value(items.count, source: src), key: "security.startupItems", label: "Startup items (launch agents & daemons)",
              numeric: { Double($0) }) { n in flagged == 0 ? "\(n)" : "\(n) · \(flagged) worth a look" }
        if flagged > emitted {
            b.finding("security.startup.more", .warning, "\(flagged - emitted) more startup items worth a look",
                      "Only the first \(emitted) are listed. Export the report or check Login Items & Extensions for the rest.",
                      links: [SettingsLinks.loginItems])
        }
        if !trusted.isEmpty {
            b.finding("security.startup.trusted", .fact, "\(trusted.count) startup item\(trusted.count == 1 ? "" : "s") from identified developers",
                      trusted.sorted().joined(separator: ", "))
        }
        if !leftovers.isEmpty {
            b.finding("security.startup.leftovers", .fact, "\(leftovers.count) leftover startup item\(leftovers.count == 1 ? "" : "s")",
                      "These point to programs that are no longer installed, usually left behind by apps that were removed. They do nothing: \(leftovers.sorted().joined(separator: ", ")).")
        }
    }

    // MARK: Apps

    private static func apps(_ reading: Reading<AppSignatureScan>, into b: inout ResultBuilder) {
        guard case let .value(scan, src) = reading else {
            b.add(reading, key: "security.apps", label: "Installed apps") { _ in "" }
            return
        }
        var valid = 0
        var adHoc: [String] = []
        var unsigned: [String] = []
        var unchecked = 0
        var emitted = 0
        for app in scan.apps {
            switch app.signature {
            case let .value(sig, _):
                switch sig {
                case .valid: valid += 1
                case .adHoc: adHoc.append(app.name)
                case .unsigned: unsigned.append(app.name)
                case let .invalid(reason):
                    guard emitted < maxItemFindings else { continue }
                    emitted += 1
                    b.finding("security.app.invalid.\(app.path)", .problem, "App with a broken signature: \(app.name)",
                              "\(app.path) has a code signature that doesn't match its contents (\(reason)). It was modified after the developer signed it, or it is damaged. Tampered copies of real apps are a common way Mac malware spreads.",
                              confidence: .medium,
                              advice: ["Don't open it. Delete it and download a fresh copy from the developer's own website or the App Store."])
                }
            case .unavailable:
                unchecked += 1
            }
        }
        let total = scan.apps.count + scan.notChecked
        b.add(.value(total, source: src), key: "security.apps", label: "Apps checked", numeric: { Double($0) }) { _ in
            "\(scan.apps.count - unchecked) of \(total) · \(valid) from identified developers"
        }
        if !unsigned.isEmpty {
            b.finding("security.apps.unsigned", .warning, "\(unsigned.count) unsigned app\(unsigned.count == 1 ? "" : "s")",
                      "No code signature at all: \(unsigned.sorted().joined(separator: ", ")). Normal apps from the App Store or a developer's website are signed.",
                      confidence: .low,
                      advice: ["If you don't know where an app came from, don't open it until you've checked."])
        }
        if !adHoc.isEmpty {
            b.finding("security.apps.adhoc", .warning, "\(adHoc.count) app\(adHoc.count == 1 ? "" : "s") without a developer identity",
                      "Signed without a developer ID (\"ad-hoc\"): \(adHoc.sorted().joined(separator: ", ")). Common for open-source and home-built apps; also how many malicious apps are signed.",
                      confidence: .low,
                      advice: ["Keep the ones you installed on purpose; remove the ones you don't recognise."])
        }
        if scan.notChecked > 0 || unchecked > 0 {
            b.finding("security.apps.partial", .fact, "\(scan.notChecked + unchecked) app\(scan.notChecked + unchecked == 1 ? "" : "s") not checked",
                      "MacCheck keeps this check short; the remaining apps ran out of time or their signature couldn't be read. Run the check again to cover more.")
        }
    }
}
