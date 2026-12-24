import ApplicationServices
import Foundation

// Inject the AX probe: no real permission checks, prompts or input events.
@main enum SystemControlAccessChecks {
    static func main() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        var calls = 0
        for prompt in [false, true, false, false] {
            let granted = SystemControlAccess.check(prompt: prompt) { options in
                let values = options as NSDictionary
                precondition(values[promptKey] as? Bool == prompt)
                if #available(macOS 27.3, *) {
                    let key = kAXTrustedCheckOptionTargetBundleIdentifier as String
                    precondition(values[key] as? String == kAXTrustedCheckTargetAllApplications as String)
                    precondition(values.count == 2)
                } else {
                    precondition(values.count == 1)
                }
                calls += 1
                // Partial access, asynchronous request, full grant, then revocation.
                return calls == 3
            }
            precondition(granted == (calls == 3))
        }
        precondition(calls == 4)
        print("PASS control scope: explicit request, passive checks, partial grant and revocation")
    }
}
