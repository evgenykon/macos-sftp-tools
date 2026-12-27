import SwiftUI
import AppKit

struct ClientView: View {
    @Bindable var model: ClientModel
    var staticContent: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionCard("Подключение к SFTP-серверу") {
                VStack(spacing: 8) {
                    LabeledRow("Сервер") {
                        TextField("example.com или 192.168.1.10", text: $model.host)
                            .textFieldStyle(.roundedBorder)
                    }
                    LabeledRow("Порт") {
                        TextField("22", text: $model.port)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                    LabeledRow("Пользователь") {
                        TextField("имя пользователя", text: $model.user)
                            .textFieldStyle(.roundedBorder)
                    }
                    LabeledRow("Аутентификация") {
                        Picker("", selection: $model.authMode) {
                            ForEach(ClientModel.AuthMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 200)
                    }
                    if model.authMode == .password {
                        LabeledRow("Пароль") {
                            SecureField("пароль", text: $model.password)
                                .textFieldStyle(.roundedBorder)
                        }
                    } else {
                        LabeledRow("Файл ключа") {
                            HStack(spacing: 8) {
                                TextField("~/.ssh/id_ed25519", text: $model.keyPath)
                                    .textFieldStyle(.roundedBorder)
                                if !staticContent {
                                    Button("Выбрать…") { chooseKey() }
                                }
                            }
                        }
                    }
                    LabeledRow("Удалённая папка") {
                        TextField("/ — корень (по умолчанию)", text: $model.remoteDir)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Divider()

                HStack(spacing: 12) {
                    Button {
                        if model.phase.isConnected || model.phase == .connecting {
                            model.disconnect()
                        } else {
                            model.connect()
                        }
                    } label: {
                        Text(buttonTitle).frame(minWidth: 110)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.phase == .connecting)

                    statusView
                    Spacer()
                }
            }

            SectionCard("Лог клиента") {
                LogView(store: model.log, height: 170, staticContent: staticContent)
                if !staticContent {
                    HStack {
                        Spacer()
                        Button("Очистить") { model.log.clear() }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .font(.caption)
                    }
                }
            }

            DropZoneView(enabled: model.phase.isConnected,
                         uploading: model.uploading,
                         hint: model.dropHint,
                         staticContent: staticContent,
                         onFiles: { model.upload($0) })

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var buttonTitle: String {
        if model.phase.isConnected { return "Отключиться" }
        if model.phase == .connecting { return "Подключение…" }
        return "Подключиться"
    }

    @ViewBuilder
    private var statusView: some View {
        switch model.phase {
        case .idle:
            StatusBadge(kind: .off, text: "Не подключено")
        case .connecting:
            StatusBadge(kind: .busy, text: "Подключение…")
        case .connected:
            StatusBadge(kind: .ok, text: "Подключено: \(model.user)@\(model.host):\(model.port)")
        case .failed(let message):
            StatusBadge(kind: .warn, text: "Ошибка: \(message)")
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".ssh"))
        if panel.runModal() == .OK, let url = panel.url {
            model.keyPath = url.path
        }
    }
}
