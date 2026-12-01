// Launches an app bundle the way macOS launches a login item, so the windowless start can be checked
// without logging out. A login launch is an 'oapp' Apple event whose keyAEPropData is keyAELaunchedAsLogInItem.
// Quit the app first: an app that is already running only gets a reopen event.
//
// Usage: swift scripts/launch-as-login-item.swift dist/Achroma.app
import AppKit

guard CommandLine.arguments.count == 2 else {
    print("usage: swift scripts/launch-as-login-item.swift <App.app>")
    exit(2)
}

let event = NSAppleEventDescriptor(
    eventClass: kCoreEventClass,
    eventID: kAEOpenApplication,
    targetDescriptor: nil,
    returnID: AEReturnID(kAutoGenerateReturnID),
    transactionID: AETransactionID(kAnyTransactionID)
)
event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)

let configuration = NSWorkspace.OpenConfiguration()
configuration.appleEvent = event

let finished = DispatchSemaphore(value: 0)
nonisolated(unsafe) var failed = false
NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: CommandLine.arguments[1]), configuration: configuration) {
    app, error in
    if let error {
        print("launch failed: \(error.localizedDescription)")
        failed = true
    } else if let app {
        print("launched pid \(app.processIdentifier) as a login item")
    }
    finished.signal()
}
finished.wait()
exit(failed ? 1 : 0)
