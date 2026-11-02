# Sanitized Source Export

Export date: 2026-11-02
Source: main, commit 3057ffa85b52bb42e0e24cef7ac141f6c998864c

This folder is a source snapshot without Git history or remote configuration.
Uncommitted development changes from the original checkout are not included.

- Removed the embedded API credential, including its obfuscated byte array.
- Removed activation-code verification and built-in credential fallback.
- API access requires credentials supplied by the user in Settings.
- Replaced company branding, bundle identifiers, and internal prompt examples.
- Removed the company contact address and email log-reporting control.
- Removed branded icons, personal Xcode settings, and session migration notes.
- No recordings, transcripts, runtime settings, or Keychain contents are exported.

The neutral bundle identifier is org.example.meeting-copilot. Set your own
identifier and app icon before distributing an application built from this copy.
Public third-party service names and dependency URLs are retained.

Validation: macOS Debug build and unit tests passed (24 passed, 1 skipped,
0 failed). Source scanning found no remaining original company/person names,
embedded API key, activation code, or original repository URL. Build products
and test logs are outside this source folder and are not included in the ZIP.
