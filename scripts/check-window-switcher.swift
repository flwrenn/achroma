// Run in a logged-in session with Accessibility access for the terminal.
import AppKit
import ApplicationServices

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func wait(for condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(5)
    repeat {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    } while Date() < deadline
    return condition()
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func check(_ bundle: URL) async throws {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility access required") }
    guard let executable = Bundle(url: bundle)?.executableURL, executable.lastPathComponent == "Achroma" else {
        throw Failure("Expected an Achroma app bundle")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.arguments = ["--simulate"]
    let instance: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { app, error in
            if let app {
                continuation.resume(returning: app)
            } else {
                continuation.resume(throwing: error ?? Failure("Launch failed"))
            }
        }
    }
    defer { instance.terminate() }

    let pid = instance.processIdentifier
    let app = AXUIElementCreateApplication(pid)
    func mainWindow() -> AXUIElement? {
        (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.first {
            attribute($0, kAXIdentifierAttribute) as? String == "main"
        }
    }
    func policy() -> NSApplication.ActivationPolicy? {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy
    }
    guard wait(for: { mainWindow() != nil && policy() == .regular }),
        let window = mainWindow(), let close = attribute(window, kAXCloseButtonAttribute)
    else {
        throw Failure("Expected the main window and a regular application")
    }
    guard AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) == .success,
        wait(for: { mainWindow() == nil })
    else { throw Failure("The main window did not close") }
    guard wait(for: { policy() == .accessory }) else {
        let actual = policy() == .regular ? "regular" : String(describing: policy())
        throw Failure("Window closed; expected accessory, got \(actual)")
    }
    print("Window closed; application is accessory")
    let reopen = NSAppleEventDescriptor(
        eventClass: kCoreEventClass, eventID: kAEReopenApplication,
        targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    _ = try reopen.sendEvent(options: .noReply, timeout: 5)
    guard wait(for: { mainWindow() != nil && policy() == .regular }) else {
        throw Failure("Expected a regular application after reopen")
    }
    print("Window reopened; application is regular")
}

do {
    guard CommandLine.arguments.count == 2 else {
        throw Failure("usage: swift scripts/check-window-switcher.swift dist/Achroma.app")
    }
    try await check(URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    print("FAIL: \(error)")
    exit(1)
}
