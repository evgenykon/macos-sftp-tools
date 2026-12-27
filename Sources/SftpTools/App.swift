import SwiftUI
import AppKit

@MainActor
@Observable
final class AppModel {
    let client = ClientModel()
    let server = ServerModel()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

struct SftpToolsApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("SFTP Tools") {
            RootView(client: model.client, server: model.server)
                .onAppear {
                    let server = model.server
                    delegate.onTerminate = {
                        MainActor.assumeIsolated { server.stopAll() }
                    }
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
