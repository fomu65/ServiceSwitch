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

    private var selectedName: String {
        selection == .standard ? L10n.text("Default") : Self.displayName(for: selection.systemSymbol)
    }

    private static func displayName(for symbol: String) -> String {
        switch symbol {
        case "cylinder": return L10n.text("Database")
        case "lock.shield": return L10n.text("Secure Connection")
        case "chevron.left.forwardslash.chevron.right": return L10n.text("Code")
        case "waveform.path": return L10n.text("Waveform")
        case "antenna.radiowaves.left.and.right": return L10n.text("Radio Antenna")
        case "point.3.connected.trianglepath.dotted": return L10n.text("Connected Points")
        case "wifi": return L10n.text("Wi-Fi")
        case "gearshape": return L10n.text("Gear")
        case "switch.2": return L10n.text("Switches")
        case "circle.grid.2x2": return L10n.text("Circle Grid")
        case "terminal": return L10n.text("Terminal")
        case "server.rack": return L10n.text("Server Rack")
        case "network": return L10n.text("Network")
        case "shippingbox": return L10n.text("Shipping Box")
        case "globe": return L10n.text("Globe")
        case "bolt": return L10n.text("Bolt")
        case "power": return L10n.text("Power")
        case "link": return L10n.text("Link")
        case "cloud": return L10n.text("Cloud")
        case "hammer": return L10n.text("Hammer")
        default:
            return symbol.split(separator: ".").map { $0.capitalized }.joined(separator: " ")
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var matches: [String] {
        guard !query.isEmpty else { return Self.suggestions }
        var matches = Self.suggestions.filter {
            $0.contains(query) || Self.displayName(for: $0).localizedCaseInsensitiveContains(query)
        }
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
                Label(selectedName, systemImage: selection.systemSymbol)
                    .lineLimit(1)
            }
            .accessibilityLabel("ServiceSwitch icon")
            .accessibilityValue(selectedName)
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
                                .help("\(Self.displayName(for: symbol)) (\(symbol))")
                                .accessibilityLabel(Self.displayName(for: symbol))
                                .accessibilityAddTraits(selection == .symbol(symbol) ? .isSelected : [])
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
