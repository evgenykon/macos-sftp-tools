import Foundation
import SwiftUI

let arguments = CommandLine.arguments

if arguments.count >= 3 && arguments[1] == "--snapshot" {
    let variant = arguments.count >= 4 ? arguments[3] : "client-idle"
    await MainActor.run {
        SnapshotRunner.run(path: arguments[2], variant: variant)
    }
    exit(0)
}

if arguments.count >= 2 && arguments[1] == "--selftest" {
    let ok = await SelfTest.run()
    exit(ok ? 0 : 1)
}

SftpToolsApp.main()
