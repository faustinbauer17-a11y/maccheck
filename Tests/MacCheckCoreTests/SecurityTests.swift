import XCTest
@testable import MacCheckCore

private let src = DataSource("Test", kind: .fake)
private func v<T>(_ x: T) -> Reading<T> { .value(x, source: src) }
private let devID = SignatureStatus.valid(notarized: nil, teamIdentifier: "TEAM123456", isAppleSigned: false)
private let appleSigned = SignatureStatus.valid(notarized: nil, teamIdentifier: nil, isAppleSigned: true)
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func healthy(startup: [StartupItem] = [], apps: [AppSignatureEntry] = []) -> SecuritySnapshot {
    SecuritySnapshot(gatekeeperEnabled: v(true), sipEnabled: v(true), fileVaultOn: v(true), firewallOn: v(true),
                     xprotectVersion: v("5300"), xprotectUpdated: v(now.addingTimeInterval(-10 * 86_400)),
                     remediatorVersion: v("152"), securityResponsesSetting: v(nil),
                     startupItems: v(startup), apps: v(AppSignatureScan(apps: apps)))
}

private func item(_ label: String, program: String?, exists: Bool = true, sig: SignatureStatus? = devID,
                  script: String? = nil) -> StartupItem {
    StartupItem(label: label, plistPath: "/Library/LaunchAgents/\(label).plist", scope: .globalAgent, programPath: program,
                scriptPath: script, programExists: exists, signature: sig.map { v($0) } ?? .unavailable(reason: "x"))
}

final class SecurityParserTests: XCTestCase {
    func testStatusToolOutputs() {
        XCTAssertEqual(SecurityParsers.gatekeeper("assessments enabled\n"), true)
        XCTAssertEqual(SecurityParsers.gatekeeper("assessments disabled\n"), false)
        XCTAssertNil(SecurityParsers.gatekeeper("spctl: error"))

        XCTAssertEqual(SecurityParsers.sip("System Integrity Protection status: enabled.\n"), true)
        XCTAssertEqual(SecurityParsers.sip("System Integrity Protection status: disabled.\n"), false)
        XCTAssertEqual(SecurityParsers.sip("System Integrity Protection status: unknown (Custom Configuration).\n"), false)
        XCTAssertNil(SecurityParsers.sip("garbage"))

        XCTAssertEqual(SecurityParsers.fileVault("FileVault is On.\n"), true)
        XCTAssertEqual(SecurityParsers.fileVault("FileVault is Off.\n"), false)

        XCTAssertEqual(SecurityParsers.firewall("Firewall is enabled. (State = 1)"), true)
        XCTAssertEqual(SecurityParsers.firewall("Firewall is disabled. (State = 0)"), false)
        XCTAssertEqual(SecurityParsers.firewall("Firewall is blocking all non-essential incoming connections. (State = 2)"), true)
    }

    func testLaunchPlistAndScriptDetection() throws {
        let dict: [String: Any] = ["Label": "com.x.agent", "ProgramArguments": ["/bin/bash", "/Users/Shared/.x/run.sh"], "RunAtLoad": true]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        let p = try XCTUnwrap(SecurityParsers.launchPlist(data))
        XCTAssertEqual(p.label, "com.x.agent")
        XCTAssertEqual(p.program, "/bin/bash")
        XCTAssertTrue(SecurityParsers.isInterpreter(p.program!))
        XCTAssertEqual(SecurityParsers.scriptArgument(p.arguments), "/Users/Shared/.x/run.sh")
        XCTAssertNil(SecurityParsers.launchPlist(Data("not a plist".utf8)))
    }

    func testUnusualLocations() {
        XCTAssertEqual(SecurityParsers.unusualLocation("/tmp/a"), "a temporary folder")
        XCTAssertEqual(SecurityParsers.unusualLocation("/Users/Shared/x/run"), "the shared Users folder")
        XCTAssertEqual(SecurityParsers.unusualLocation("~/Library/Application Support/.hidden/agent"), "a hidden folder")
        XCTAssertEqual(SecurityParsers.unusualLocation("~/Library/.agent"), "a hidden file")
        XCTAssertNil(SecurityParsers.unusualLocation("/Applications/Zoom.app/Contents/MacOS/zoom"))
        XCTAssertNil(SecurityParsers.unusualLocation("/Library/Application Support/Vendor/helper"))
    }

    func testTildifyAndSecurityResponses() throws {
        XCTAssertEqual(SecurityParsers.tildify("/Users/sam/Library/LaunchAgents/a.plist", home: "/Users/sam"), "~/Library/LaunchAgents/a.plist")
        XCTAssertEqual(SecurityParsers.tildify("/Users/samuel/x", home: "/Users/sam"), "/Users/samuel/x")
        let off = try PropertyListSerialization.data(fromPropertyList: ["ConfigDataInstall": false], format: .xml, options: 0)
        XCTAssertEqual(SecurityParsers.securityResponses(plistData: off), .some(false))
        let unset = try PropertyListSerialization.data(fromPropertyList: ["Other": 1], format: .xml, options: 0)
        XCTAssertEqual(SecurityParsers.securityResponses(plistData: unset), .some(nil))
        XCTAssertEqual(SecurityParsers.securityResponses(plistData: nil), .some(nil))
    }
}

final class SecurityInterpretationTests: XCTestCase {
    func testHealthyMacIsOKAndSaysItIsNotAGuarantee() {
        let r = Interpret.security(healthy(startup: [item("com.vendor.updater", program: "/Applications/V.app/Contents/MacOS/u")],
                                           apps: [AppSignatureEntry(name: "V", path: "/Applications/V.app", signature: v(devID))]),
                                   now: now)
        XCTAssertEqual(r.area, .security)
        XCTAssertEqual(r.status, .ok)
        let clean = r.findings.first { $0.id == "security.clean" }
        XCTAssertNotNil(clean)
        XCTAssertTrue(clean!.detail.contains("not a guarantee"))
        XCTAssertTrue(r.limitations.contains { $0.contains("no virus database") })
        XCTAssertTrue(r.findings.contains { $0.id == "security.startup.trusted" && $0.detail.contains("TEAM123456") })
    }

    func testDisabledProtectionsAreProblems() {
        var s = healthy()
        s.gatekeeperEnabled = v(false)
        s.sipEnabled = v(false)
        let r = Interpret.security(s, now: now)
        XCTAssertEqual(r.status, .problem)
        XCTAssertTrue(r.findings.contains { $0.id == "security.gatekeeper.off" && $0.kind == .problem })
        XCTAssertTrue(r.findings.contains { $0.id == "security.sip.off" && $0.kind == .problem })
        XCTAssertFalse(r.findings.contains { $0.id == "security.clean" })
    }

    func testStaleDefinitionsAndResponsesOffWarn() {
        var s = healthy()
        s.xprotectUpdated = v(now.addingTimeInterval(-120 * 86_400))
        s.securityResponsesSetting = v(false)
        let r = Interpret.security(s, now: now)
        XCTAssertEqual(r.status, .warning)
        XCTAssertTrue(r.findings.contains { $0.id == "security.xprotect.stale" })
        XCTAssertTrue(r.findings.contains { $0.id == "security.responses.off" })
    }

    func testFirewallOffIsOnlyAFact() {
        var s = healthy()
        s.firewallOn = v(false)
        let r = Interpret.security(s, now: now)
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.findings.first { $0.id == "security.firewall.off" }?.kind, .fact)
    }

    func testSuspiciousStartupItems() {
        let items = [
            item("com.hidden", program: "~/Library/Application Support/.x/agent"),
            item("com.script", program: "/bin/bash", sig: appleSigned, script: "/Library/Application Support/X/run.sh"),
            item("com.broken", program: "/Library/X/helper", sig: .invalid(reason: "modified")),
            item("com.unsigned", program: "/Library/X/tool", sig: .unsigned),
            item("com.gone", program: "/Applications/Removed.app/x", exists: false, sig: nil),
        ]
        let r = Interpret.security(healthy(startup: items), now: now)
        XCTAssertEqual(r.status, .problem)
        let byID = Dictionary(r.findings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID["security.startup.location./Library/LaunchAgents/com.hidden.plist"]?.kind, .warning)
        XCTAssertEqual(byID["security.startup.script./Library/LaunchAgents/com.script.plist"]?.kind, .warning)
        XCTAssertEqual(byID["security.startup.invalid./Library/LaunchAgents/com.broken.plist"]?.kind, .problem)
        XCTAssertEqual(byID["security.startup.unsigned./Library/LaunchAgents/com.unsigned.plist"]?.kind, .warning)
        XCTAssertEqual(byID["security.startup.leftovers"]?.kind, .fact, "a missing program is a harmless leftover")
        XCTAssertEqual(r.measurement("security.startupItems")?.display, "5 · 4 worth a look")
        // Every flagged item points at Login Items settings and never suggests MacCheck removes it.
        for f in r.findings where f.id.hasPrefix("security.startup.") && f.kind == .warning {
            XCTAssertTrue(f.links.contains(SettingsLinks.loginItems))
        }
    }

    func testAppSignatures() {
        let apps = [
            AppSignatureEntry(name: "Good", path: "/Applications/Good.app", signature: v(devID)),
            AppSignatureEntry(name: "Tampered", path: "/Applications/Tampered.app", signature: v(.invalid(reason: "a sealed resource is missing or invalid"))),
            AppSignatureEntry(name: "Bare", path: "/Applications/Bare.app", signature: v(.unsigned)),
            AppSignatureEntry(name: "Homebrew", path: "/Applications/Homebrew.app", signature: v(.adHoc)),
        ]
        var s = healthy(apps: apps)
        s.apps = v(AppSignatureScan(apps: apps, notChecked: 3))
        let r = Interpret.security(s, now: now)
        XCTAssertEqual(r.status, .problem)
        XCTAssertTrue(r.findings.contains { $0.id == "security.app.invalid./Applications/Tampered.app" && $0.kind == .problem })
        XCTAssertTrue(r.findings.contains { $0.id == "security.apps.unsigned" && $0.detail.contains("Bare") })
        XCTAssertTrue(r.findings.contains { $0.id == "security.apps.adhoc" && $0.detail.contains("Homebrew") })
        XCTAssertTrue(r.findings.contains { $0.id == "security.apps.partial" })
        XCTAssertEqual(r.measurement("security.apps")?.display, "4 of 7 · 1 from identified developers")
    }

    func testNothingReadableIsUnavailableNotOK() {
        let r = Interpret.security(SecuritySnapshot(), now: now)
        XCTAssertEqual(r.status, .unavailable)
        XCTAssertFalse(r.findings.contains { $0.id == "security.clean" })
    }

    func testFindingCountIsCapped() {
        let many = (0..<40).map { item("com.u\($0)", program: "/Library/X/t\($0)", sig: .unsigned) }
        let r = Interpret.security(healthy(startup: many), now: now)
        XCTAssertEqual(r.findings.filter { $0.id.hasPrefix("security.startup.unsigned.") }.count, Interpret.maxItemFindings)
        XCTAssertTrue(r.findings.contains { $0.id == "security.startup.more" })
    }

    func testSampleScanIncludesSecurityAndIsLabelledSample() async {
        let report = await ScanOrchestrator(collectors: SampleData.collectors(delaySeconds: 0), areas: [.security]).run()
        let r = try? XCTUnwrap(report.result(for: .security))
        XCTAssertEqual(r?.status, .ok)
        XCTAssertTrue(r?.isSampleData ?? false)
    }
}
