import ApplicationServices
import Foundation

/// The XPC helper performs AX operations. Starting in 27.3, the unscoped
/// AXIsProcessTrusted() can also mean access to just one app.
enum SystemControlAccess {
    static func isGranted() -> Bool {
        check(prompt: false)
    }

    static func request() {
        _ = check(prompt: true)
    }

    /// Use the same scope for the request and every subsequent preflight.
    /// The result of a prompt is only a snapshot, never a future grant.
    static func check(prompt: Bool,
                      probe: (CFDictionary) -> Bool = { AXIsProcessTrustedWithOptions($0) }) -> Bool {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
        }
        return probe(options as CFDictionary)
    }
}
