import SwiftUI

/// The port is what people look for first, so it anchors every row at the same width.
struct PortNumber: View {
    let port: Int
    var isRunning = true

    var body: some View {
        Text(String(port))
            .font(.system(size: 21, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(isRunning ? .primary : .tertiary)
            .frame(width: 72, alignment: .leading)
    }
}

struct StatusLabel: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize()
    }
}

/// A button that turns into a spinner of the same size while its action runs.
struct ActionButton: View {
    let title: String
    var role: ButtonRole?
    let isBusy: Bool
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .foregroundStyle(role == .destructive ? Tint.red : Tint.primary)
                .opacity(isBusy ? 0 : 1)
                .overlay { if isBusy { ProgressView().controlSize(.small) } }
        }
        .disabled(isBusy)
    }

    private enum Tint {
        static let red = AnyShapeStyle(.red)
        static let primary = AnyShapeStyle(.primary)
    }
}

extension View {
    /// Liquid Glass buttons on macOS 26 and later, standard ones before.
    @ViewBuilder func glassButtons() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glass).buttonBorderShape(.capsule) } else { self }
    }
}

/// The buttons at the end of a row. Sharing one container lets their glass render together.
struct RowActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                GlassEffectContainer { buttons }
            } else {
                buttons
            }
        }
        .fixedSize()
    }

    private var buttons: some View { HStack(spacing: 8) { content }.glassButtons() }
}

/// The "…" menu at the end of a row.
struct MoreMenu<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26, *) {
            // The glass circle hugs its label, so the label sets the height to match the other buttons.
            menu(iconSize: 16).menuStyle(.button).buttonBorderShape(.circle)
        } else {
            menu(iconSize: nil).menuStyle(.borderlessButton)
        }
    }

    private func menu(iconSize: CGFloat?) -> some View {
        Menu { content } label: {
            Image(systemName: "ellipsis")
                .frame(width: iconSize, height: iconSize)
                .accessibilityLabel("More actions")
        }
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22)
        .padding(.bottom, 6)
        .accessibilityAddTraits(.isHeader)
    }
}

struct ProblemBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .textSelection(.enabled)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 12))
            .padding(.top, 16)
    }
}
