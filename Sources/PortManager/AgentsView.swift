import SwiftUI

struct AgentsView: View {
    /// The helper sits next to the app's own executable, in the bundle and in `swift run` alike.
    private let helper = (Bundle.main.executableURL ?? URL(fileURLWithPath: "/"))
        .deletingLastPathComponent().appending(path: "portmanager-mcp").path

    private var quoted: String { "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private var json: String {
        let path = (try? JSONEncoder.plain.encode(helper)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return """
            {
              "mcpServers": {
                "port-manager": { "command": \(path) }
              }
            }
            """
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Add the Quayside MCP server to each agent once. From then on, agents register the web servers they start, with the branch and the pages their changes affect.")
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)
                Snippet(title: "Claude Code", detail: "Run in a terminal.",
                        code: "claude mcp add --scope user port-manager -- \(quoted)")
                Snippet(title: "Codex", detail: "Run in a terminal.", code: "codex mcp add port-manager -- \(quoted)")
                Snippet(title: "Other agents", detail: "Add to the agent’s MCP configuration file.", code: json)
                Text("Move Quayside to its final folder before you connect agents. The commands point to where it is now.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .navigationTitle("Connect agents")
    }
}

private struct Snippet: View {
    let title: String
    let detail: String
    let code: String
    @State private var copied = false

    var body: some View {
        SectionHeading(title: title, detail: detail)
        HStack(alignment: .top, spacing: 12) {
            Text(code)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy") {
                Pasteboard.copy(code)
                copied = true
            }
            .glassButtons()
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

private extension JSONEncoder {
    static var plain: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }
}
