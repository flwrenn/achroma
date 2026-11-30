import AchromaUI
import SwiftUI

@main
enum Main {
    @MainActor
    static func main() {
        if case let .snapshot(directory) = Launch.mode { Snapshots.run(directory: directory) }
        AchromaApp.main()
    }
}
