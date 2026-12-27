import SwiftUI

struct RootView: View {
    @Bindable var client: ClientModel
    @Bindable var server: ServerModel

    var body: some View {
        TabView {
            ClientView(model: client)
                .tabItem { Label("Клиент", systemImage: "arrow.up.arrow.down.circle") }
            ServerView(model: server)
                .tabItem { Label("Сервер", systemImage: "server.rack") }
        }
        .frame(minWidth: 800, minHeight: 660)
    }
}
