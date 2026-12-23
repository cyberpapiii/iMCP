import SwiftUI

/// iMCP's state in a dot and a word. The menu's header and the top of
/// Settings both show it, so they always agree.
struct ServerStateBadge: Equatable {
    var word: String
    var color: Color

    init(isServerEnabled: Bool, level: StatusSummary.Level) {
        guard isServerEnabled else {
            word = "Off"
            color = Color.secondary.opacity(0.6)
            return
        }
        switch level {
        case .ok: word = "Running"
        case .attention, .problem: word = "Needs attention"
        }
        color = level.color
    }
}

struct ServerStateLabel: View {
    let state: ServerStateBadge

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Circle()
                .fill(state.color)
                .frame(width: DesignTokens.Size.statusDot, height: DesignTokens.Size.statusDot)
            Text(state.word)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
    }
}

/// The switch that turns the whole server on and off.
struct MasterSwitch: View {
    private static let label = "Let agents use this Mac"

    @ObservedObject var serverController: ServerController

    var body: some View {
        Toggle(Self.label, isOn: $serverController.isServerEnabled)
            .toggleStyle(.switch)
            .labelsHidden()
            .help(Self.label)
    }
}
