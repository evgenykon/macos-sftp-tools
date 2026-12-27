import SwiftUI
import AppKit

/// Renders the real views off-screen with mock state so the UI can be verified without screen capture.
@MainActor
enum SnapshotRunner {
    static func run(path: String, variant: String) {
        let client = ClientModel()
        client.persist = false
        let server = ServerModel()

        switch variant {
        case "client-connected":
            client.host = "sftp.example.com"
            client.port = "22"
            client.user = "evgenykon"
            client.remoteDir = "/uploads"
            client.phase = .connected
            client.log.append("Подключение к evgenykon@sftp.example.com:22 …")
            client.log.append("Connected to sftp.example.com.", level: .raw)
            client.log.append("Remote working directory: /uploads", level: .raw)
            client.log.append("Подключено: evgenykon@sftp.example.com:22, папка /uploads", level: .success)
            client.log.append("Загрузка: report.pdf → /uploads/report.pdf")
            client.log.append("Файл загружен: report.pdf → /uploads/report.pdf", level: .success)
            render(AnyView(ClientView(model: client, staticContent: true).frame(width: 800, height: 660)), to: path)

        case "server":
            server.system = SystemSSHD(sshdPath: "/usr/sbin/sshd", remoteLoginEnabled: true, listenPorts: [22])
            server.publicIP = "46.138.30.39"
            server.routerWANIP = "192.168.1.4"
            server.localIP = "192.168.2.139"
            server.external = .open("85 мс")
            server.lastChecked = Date()
            server.log.append("Проверка: sshd есть, Remote Login вкл, порты 22")
            server.log.append("Публичный IP 46.138.30.39 — доступен снаружи (85 мс)", level: .success)
            server.log.append("Снаружи 46.138.30.39:22 — доступен (85 мс)", level: .success)
            server.log.append("Подключение: evgenykon@1.2.3.4:55123 (publickey)", level: .success)
            render(AnyView(ServerView(model: server, staticContent: true).frame(width: 880, height: 1150)), to: path)

        case "server-own":
            server.system = SystemSSHD(sshdPath: "/usr/sbin/sshd", remoteLoginEnabled: false, listenPorts: [])
            server.publicIP = "46.138.30.39"
            server.routerWANIP = "192.168.1.4"
            server.localIP = "192.168.2.139"
            server.external = .closed("сервер не запущен")
            server.own.phase = .running(2222)
            server.ownPort = "2222"
            server.mappingStatus = "Проброс создан: 2222 → 192.168.2.139:2222"
            server.mappingOK = true
            server.log.append("Запуск sshd на порту 2222, папка /Users/evgenykon/Downloads")
            server.log.append("sshd слушает порт 2222", level: .success)
            server.log.append("Входящее соединение: 192.168.2.55 port 51234 on 192.168.2.139 port 2222")
            server.log.append("Подключение: evgenykon@192.168.2.55:51234 (publickey)", level: .success)
            server.log.append("Проброс создан: 2222 → 192.168.2.139:2222", level: .success)
            render(AnyView(ServerView(model: server, staticContent: true).frame(width: 880, height: 1150)), to: path)

        default: // client-idle
            client.host = "sftp.example.com"
            client.port = "22"
            client.user = "evgenykon"
            client.password = "secret"
            client.remoteDir = "/uploads"
            client.phase = .idle
            client.log.append("Подключение к evgenykon@sftp.example.com:22 …")
            render(AnyView(ClientView(model: client, staticContent: true).frame(width: 800, height: 660)), to: path)
        }
    }

    private static func render(_ view: AnyView, to path: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("snapshot failed: \(path)")
            return
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("snapshot: \(path) \(Int(rep.pixelsWide))x\(Int(rep.pixelsHigh))")
        } catch {
            print("snapshot write failed: \(error.localizedDescription)")
        }
    }
}
