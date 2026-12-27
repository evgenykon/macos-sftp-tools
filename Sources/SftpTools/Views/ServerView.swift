import SwiftUI
import AppKit

struct ServerView: View {
    @Bindable var model: ServerModel
    var staticContent: Bool = false

    var body: some View {
        Group {
            if staticContent {
                content
            } else {
                ScrollView {
                    content
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            systemSection
            ownSection
            forwardSection
            logSection
        }
        .padding(16)
    }

    // MARK: System sshd

    private var systemSection: some View {
        SectionCard("Системный SSH (Remote Login)", subtitle: "Проверка выполняется только по кнопке") {
            VStack(spacing: 8) {
                LabeledRow("sshd") {
                    Text(model.system.installed ? "установлен: \(model.system.sshdPath ?? "")" : "не найден в системе")
                        .font(.callout)
                        .textSelection(.enabled)
                }
                LabeledRow("Служба Remote Login") {
                    Text(model.system.remoteLoginEnabled ? "включена" : "выключена")
                        .font(.callout)
                }
                LabeledRow("Порт") {
                    Text(model.system.listenPorts.isEmpty ? "—" : model.system.listenPorts.map(String.init).joined(separator: ", "))
                        .font(.callout)
                }
                LabeledRow("Пользователь") {
                    Text("\(model.sshUser) (текущий)")
                        .font(.callout)
                }
                LabeledRow("Публичный IP") {
                    Text(model.publicIP ?? "—").font(.callout).textSelection(.enabled)
                }
                LabeledRow("WAN роутера") {
                    Text(model.routerWANIP ?? "—").font(.callout).textSelection(.enabled)
                }
                LabeledRow("Локальный IP") {
                    Text(model.localIP ?? "—").font(.callout).textSelection(.enabled)
                }
                LabeledRow("Статус") {
                    HStack(spacing: 10) {
                        if let port = model.system.listenPorts.first {
                            StatusBadge(kind: .ok, text: "Онлайн, порт \(port)")
                        } else if model.system.installed {
                            StatusBadge(kind: .off, text: "Не запущен")
                        } else {
                            StatusBadge(kind: .warn, text: "sshd не установлен")
                        }
                    }
                }
                LabeledRow("Снаружи") {
                    externalStatusView
                }

                if let note = doubleNATNote {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 160)
                }

                if model.system.online && model.external.isOpen, let ip = model.publicIP, let port = model.system.listenPorts.first {
                    onlineHint(ip: ip, port: port)
                }

                Divider()

                HStack(spacing: 10) {
                    Button("Проверить состояние") { model.refresh() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.checking || staticContent)
                    Button("Проверить снаружи") { model.checkExternal() }
                        .disabled(model.checking || !model.isOnline || staticContent)
                    if model.checking {
                        ProgressView().controlSize(.small)
                    }
                    if let checked = model.lastChecked, !staticContent {
                        Text("обновлено \(Self.timeFormatter.string(from: checked))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var doubleNATNote: String? {
        guard let publicIP = model.publicIP, let wan = model.routerWANIP, publicIP != wan else { return nil }
        return "Роутер видит WAN-адрес \(wan), а публичный IP — \(publicIP): перед роутером ещё один NAT (ONT/провайдер). Проброс на роутере сам по себе может не открыть порт — может понадобиться проброс и на ONT."
    }

    private func onlineHint(ip: String, port: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Сервер онлайн и доступен снаружи")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)
            Text("sftp \(model.sshUser)@\(ip) -P \(port)")
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.10)))
    }

    @ViewBuilder
    private var externalStatusView: some View {
        switch model.external {
        case .open(let detail):
            StatusBadge(kind: .ok, text: "Доступен снаружи (\(detail))")
        case .closed(let detail):
            StatusBadge(kind: .warn, text: "Недоступен снаружи (\(detail))")
        case .unknown(let detail):
            StatusBadge(kind: .off, text: "Не проверено (\(detail))")
        }
    }

    // MARK: Own sshd

    private var ownSection: some View {
        SectionCard("Свой SSH-сервер",
                    subtitle: "Запускается от текущего пользователя, без root. Вход только по ключу из ~/.ssh/authorized_keys") {
            VStack(spacing: 8) {
                LabeledRow("Порт") {
                    TextField("2222", text: $model.ownPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .disabled(model.own.phase.isRunning)
                }
                LabeledRow("Папка для сохранения") {
                    HStack(spacing: 8) {
                        TextField("~/Downloads", text: $model.savingFolder)
                            .textFieldStyle(.roundedBorder)
                            .disabled(model.own.phase.isRunning)
                        if !staticContent {
                            Button("Выбрать…") { chooseFolder() }
                        }
                    }
                }
                LabeledRow("Ключи входа") {
                    HStack(spacing: 8) {
                        Text("~/.ssh/authorized_keys — \(model.authorizedKeysCount) ключ(ей)")
                            .font(.callout)
                        if !staticContent {
                            Button("Добавить ключ…") { addKey() }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                                .font(.callout)
                        }
                    }
                }
                LabeledRow("Статус") {
                    ownStatusView
                }

                if case .failed(let message) = model.own.phase {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.leading, 160)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                HStack(spacing: 10) {
                    if model.own.phase.isRunning || model.own.phase == .starting {
                        Button("Остановить сервер") { model.stopOwnServer() }
                            .disabled(staticContent)
                    } else {
                        Button("Запустить сервер") { model.startOwnServer() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.own.phase == .starting || staticContent)
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private var ownStatusView: some View {
        switch model.own.phase {
        case .stopped:
            StatusBadge(kind: .off, text: "Остановлен")
        case .starting:
            StatusBadge(kind: .busy, text: "Запуск…")
        case .running(let port):
            StatusBadge(kind: .ok, text: "Работает на порту \(port)")
        case .failed:
            StatusBadge(kind: .warn, text: "Ошибка запуска")
        }
    }

    // MARK: Port forwarding

    private var forwardSection: some View {
        SectionCard("Доступ снаружи — проброс порта (UPnP)",
                    subtitle: "Открывает порт на роутере через UPnP IGD и направляет его на sshd на этом Mac") {
            VStack(spacing: 8) {
                LabeledRow("Внешний порт") {
                    TextField("2222", text: $model.externalPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
                LabeledRow("Пробросить на") {
                    Picker("", selection: $model.forwardTarget) {
                        Text("Системный sshd (\(model.system.listenPorts.first ?? 22))").tag(ServerModel.ForwardTarget.system)
                        Text("Свой sshd (\(model.own.port ?? Int(model.ownPort) ?? 2222))").tag(ServerModel.ForwardTarget.own)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 360)
                }
                if let status = model.mappingStatus {
                    LabeledRow("Результат") {
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(model.mappingOK ? Color.green : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Button("Открыть порт") { model.openPort() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.mappingBusy || staticContent)
                    Button("Закрыть порт") { model.closePort() }
                        .disabled(model.mappingBusy || staticContent)
                    if model.mappingBusy { ProgressView().controlSize(.small) }
                    Spacer()
                }
            }
        }
    }

    // MARK: Logs

    private var logSection: some View {
        SectionCard("Логи подключений клиентов") {
            LogView(store: model.log, height: 180, staticContent: staticContent)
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
    }

    // MARK: Pickers

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Выбрать"
        panel.directoryURL = URL(fileURLWithPath: model.savingFolder)
        if panel.runModal() == .OK, let url = panel.url {
            model.savingFolder = url.path
            model.saveDefaults()
        }
    }

    private func addKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Выберите публичный ключ (.pub), который добавить в ~/.ssh/authorized_keys"
        panel.directoryURL = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".ssh"))
        if panel.runModal() == .OK, let url = panel.url,
           let text = try? String(contentsOf: url, encoding: .utf8) {
            if let error = model.addAuthorizedKey(text) {
                model.log.append("Не удалось добавить ключ: \(error)", level: .error)
            }
        }
    }
}
