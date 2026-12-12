**Fixed in 0.3.1:** running Security & Malware on its own did nothing after updating from 0.2.0 — the result was dropped because the last saved full check didn't have a security section yet. It now shows, and stays after restarting the app.

**New in 0.3.0 — Security & Malware check.** A seventh test (also part of Check Computer) that confirms macOS's built-in malware protection (XProtect) is present and recently updated, that Gatekeeper and System Integrity Protection are on, and reports FileVault, the firewall and automatic security responses. It also looks at everything that starts automatically and at the code signatures of installed apps, and points out warning signs: broken or missing signatures, programs in hidden or temporary folders, startup items that run scripts. MacCheck isn't an antivirus and has no virus database of its own (removing known malware is XProtect's job); it never deletes, quarantines or disables anything.

**Install:** download `MacCheck.dmg`, open it, drag MacCheck into Applications, then open it from Applications. No Terminal needed.

The first time, macOS says it can't verify the developer (the app is free and not notarized). Click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway** next to MacCheck. This allows MacCheck only.

Requires macOS 14 or later on an Apple Silicon Mac. MacCheck is read-only: no telemetry, no upload, and the one change it can make always asks first and is reversible.

`MacCheck.dmg.sha256` holds the file's SHA-256 checksum, so you can confirm the download is intact.
