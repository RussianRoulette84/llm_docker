// Awake — "Never sleep while LLM-Docker works": while any session is busy, macOS
// is asked not to sleep from being idle (the display may still turn off).
// Released the moment nothing is busy, when switched off, and on quit.
// A closed MacBook lid still sleeps — macOS gives apps no way to block that.
import Foundation
import IOKit.pwr_mgt

final class Awake {
    static let shared = Awake()
    private var assertion: IOPMAssertionID = 0
    private(set) var holding = false
    private(set) var reason = ""

    func update(_ sessions: [Session]) {
        let busy = sessions.filter(\.busy)
        if Prefs.neverSleep, !busy.isEmpty {
            hold(Set(busy.map(\.project)).sorted().joined(separator: ", "))
        } else {
            release()
        }
    }

    private func hold(_ projects: String) {
        reason = projects
        guard !holding else { return }
        let status = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "LLM Docker: Claude or OpenCode is working" as CFString, &assertion)
        if status == kIOReturnSuccess {
            holding = true
            Log.info("awake", "keeping the Mac awake (\(projects) busy)")
        } else {
            Log.error("awake", "IOPMAssertionCreateWithName failed (\(status))")
        }
    }

    func release() {
        reason = ""
        guard holding else { return }
        let status = IOPMAssertionRelease(assertion)
        holding = false
        if status == kIOReturnSuccess {
            Log.info("awake", "released — the Mac may sleep again")
        } else {
            Log.error("awake", "IOPMAssertionRelease failed (\(status))")
        }
    }
}
