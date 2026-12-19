import SwiftUI

struct ClientAccessPicker: View {
    @Binding var access: ClientAccess
    let options: [ToolChoice]
    @State private var showing = false

    var body: some View {
        HStack {
            Text("Access")
            Spacer()
            Button(access.title + "…") { showing = true }
                .popover(isPresented: $showing) {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker(
                            "Access",
                            selection: Binding(
                                get: {
                                    switch access {
                                    case .all: return 0
                                    case .readOnly: return 1
                                    case .selected: return 2
                                    }
                                },
                                set: { mode in
                                    switch mode {
                                    case 0: access = .all
                                    case 1: access = .readOnly
                                    default: access = .selected([])
                                    }
                                }
                            )
                        ) {
                            Text("All enabled").tag(0)
                            Text("Local reads").tag(1)
                            Text("Selected").tag(2)
                        }.pickerStyle(.segmented)
                        Text(
                            "All enabled includes future tools. Local reads can expose private data. Disabled services remain off. Clients sharing a key share access."
                        )
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        List(options, id: \.name) { option in
                            Toggle(
                                isOn: Binding(
                                    get: { access.permits(option.name) },
                                    set: { enabled in
                                        guard case .selected(var names) = access else { return }
                                        if enabled { names.insert(option.name) } else { names.remove(option.name) }
                                        access = .selected(names)
                                    }
                                )
                            ) {
                                VStack(alignment: .leading) {
                                    Text(option.name).font(.system(.body, design: .monospaced))
                                    Text(option.detail + (option.enabled ? "" : " · Service off")).font(.caption)
                                }
                            }.toggleStyle(.checkbox).disabled(!custom)
                        }
                        HStack {
                            Text("\(options.filter { $0.enabled && access.permits($0.name) }.count) tools enabled")
                            Spacer()
                            Button("Done") { showing = false }
                        }
                    }.padding().frame(width: 410, height: 400)
                }
        }
    }

    private var custom: Bool {
        if case .selected = access { return true }
        return false
    }
}
