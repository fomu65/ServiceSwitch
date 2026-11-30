import SwiftUI

struct MenuBarIconPicker: View {
    @Binding var selection: MenuBarIcon
    @State private var isOpen = false
    @State private var search = ""

    private static let suggestions = [
        "terminal", "server.rack", "network", "cylinder", "lock.shield", "shippingbox",
        "globe", "chevron.left.forwardslash.chevron.right", "bolt", "power",
        "waveform.path", "antenna.radiowaves.left.and.right", "point.3.connected.trianglepath.dotted",
        "link", "wifi", "cloud", "gearshape", "hammer", "switch.2", "circle.grid.2x2"
    ].filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var matches: [String] {
        guard !query.isEmpty else { return Self.suggestions }
        var matches = Self.suggestions.filter { $0.contains(query) }
        if !matches.contains(query), NSImage(systemSymbolName: query, accessibilityDescription: nil) != nil {
            matches.insert(query, at: 0)
        }
        return matches
    }

    var body: some View {
        HStack {
            Text("ServiceSwitch icon").accessibilityHidden(true)
            Spacer(minLength: 12)
            Button {
                search = ""
                isOpen = true
            } label: {
                Label(selection == .standard ? "Default" : selection.systemSymbol,
                      systemImage: selection.systemSymbol)
            }
            .accessibilityLabel("ServiceSwitch icon")
            .accessibilityValue(selection == .standard ? "Default" : selection.systemSymbol)
            .popover(isPresented: $isOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choose an SF Symbol").font(.headline)
                    TextField("Search suggestions or enter an SF Symbol name", text: $search)
                        .textFieldStyle(.roundedBorder)
                    if matches.isEmpty {
                        Text("No matching symbol on this Mac.").foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                            ForEach(matches, id: \.self) { symbol in
                                Button {
                                    selection = .symbol(symbol)
                                    isOpen = false
                                } label: {
                                    Image(systemName: symbol)
                                        .font(.system(size: 17))
                                        .frame(width: 33, height: 28)
                                }
                                .help(symbol)
                                .accessibilityLabel(symbol)
                            }
                        }
                    }
                    Divider()
                    Button("Use Default Icon") {
                        selection = .standard
                        isOpen = false
                    }
                }
                .padding(16)
                .frame(width: 330)
            }
        }
    }
}
