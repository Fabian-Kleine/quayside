import PortKit
import SwiftUI

@main
struct PortManagerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Quayside", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 680, minHeight: 420)
        }
        .defaultSize(width: 900, height: 640)

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: "network")
            if model.runningCount > 0 { Text("\(model.runningCount)") }
        }
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case servers, containers, agents
    var id: Self { self }

    var title: String {
        switch self {
        case .servers: "Servers"
        case .containers: "Containers"
        case .agents: "Connect agents"
        }
    }

    var symbol: String {
        switch self {
        case .servers: "network"
        case .containers: "shippingbox"
        case .agents: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @SceneStorage("pane") private var pane = Pane.servers

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Pane.allCases, selection: Binding(get: { pane }, set: { if let new = $0 { pane = new } })) { item in
                Label(item.title, systemImage: item.symbol)
                    .badge(count(for: item))
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch pane {
            case .servers: ServersView(showAgents: { pane = .agents })
            case .containers: ContainersView()
            case .agents: AgentsView()
            }
        }
        .alert("That didn’t work", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func count(for pane: Pane) -> Int {
        switch pane {
        case .servers: model.runningCount
        case .containers: model.containers.containers.count(where: \.isRunning)
        case .agents: 0
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some View {
        let running = model.servers.filter(\.status.isRunning)
        if running.isEmpty { Text("No registered servers running") }
        ForEach(running) { row in
            Menu("\(String(row.id))  \(row.server.name)\(row.git.map { " (\($0.branch))" } ?? "")") {
                if let url = URL(string: row.server.url) { Button("Open \(row.server.url)") { openURL(url) } }
                ForEach(row.server.pages, id: \.path) { page in
                    if let url = row.server.url(for: page) { Button(page.path) { openURL(url) } }
                }
                if case .running = row.status {
                    Divider()
                    Button("Kill server") { model.kill(row) }
                }
            }
        }
        Divider()
        Button("Show Quayside") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
