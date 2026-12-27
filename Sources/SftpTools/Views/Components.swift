import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct SectionCard<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }
}

struct StatusBadge: View {
    enum Kind { case ok, off, warn, busy }

    let kind: Kind
    let text: String

    private var color: Color {
        switch kind {
        case .ok: return .green
        case .off: return .secondary
        case .warn: return .orange
        case .busy: return .blue
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.callout).foregroundStyle(kind == .off ? Color.secondary : Color.primary)
        }
    }
}

struct LabeledRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .trailing)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LogView: View {
    let store: LogStore
    var height: CGFloat = 190
    var staticContent: Bool = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        Group {
            if staticContent {
                VStack(alignment: .leading, spacing: 2) { rows }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            rows
                            Color.clear.frame(height: 1).id("log-bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .onChange(of: store.entries.count) { _, _ in
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    @ViewBuilder
    private var rows: some View {
        if store.entries.isEmpty {
            Text("Логов пока нет")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        } else {
            ForEach(store.entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.timeFormatter.string(from: entry.time))
                        .foregroundStyle(.tertiary)
                    Text(entry.text)
                        .foregroundStyle(color(for: entry.level))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
            }
        }
    }

    private func color(for level: LogStore.Level) -> Color {
        switch level {
        case .info: return .primary
        case .success: return .green
        case .error: return .red
        case .raw: return .secondary
        }
    }
}

struct DropZoneView: View {
    let enabled: Bool
    let uploading: Bool
    let hint: String
    var staticContent: Bool = false
    let onFiles: ([URL]) -> Void

    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: uploading ? "arrow.up.circle.fill" : "arrow.up.doc")
                .font(.system(size: 26))
                .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
            Text(hint)
                .font(.callout)
                .multilineTextAlignment(.center)
            if !staticContent {
                Button("Выбрать файл…") { pickFile() }
                    .buttonStyle(.plain)
                    .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                    .disabled(!enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .foregroundStyle(isTargeted ? Color.accentColor : Color(nsColor: .separatorColor))
        )
        .opacity(enabled ? 1 : 0.55)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
            guard enabled else { return false }
            handle(providers)
            return true
        }
    }

    private func handle(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }
        let slots = ValueBox<[URL?]>(Array(repeating: nil, count: providers.count))
        let remaining = ValueBox(providers.count)
        for (index, provider) in providers.enumerated() {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    var current = slots.get
                    if index < current.count { current[index] = url }
                    slots.set(current)
                }
                let left = remaining.get - 1
                remaining.set(left)
                if left == 0 {
                    let urls = slots.get.compactMap { $0 }
                    DispatchQueue.main.async { onFiles(urls) }
                }
            }
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Загрузить"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            onFiles(panel.urls)
        }
    }
}
