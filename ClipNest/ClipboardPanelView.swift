import SwiftUI

private struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

struct RowItem: Identifiable {
    let id: String
    let text: String
    let appName: String
    let isPinned: Bool
}

struct ClipboardPanelView: View {
    let items: [(String, [String])]
    let pinnedItems: [String]
    let onSelect: (String) -> Void
    let onPin: (String) -> Void
    let onUnpin: (String) -> Void
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var selectedIndex = 0
    @State private var hoveredId: String?
    @State private var appeared = false
    @FocusState private var isSearchFocused: Bool

    private var pinnedRows: [RowItem] {
        pinnedItems.map { text in
            RowItem(id: "true-Pinned-\(text)", text: text, appName: "Pinned", isPinned: true)
        }
    }

    private var flattened: [RowItem] {
        let pinnedSet = Set(pinnedItems)
        let fromHistory = items.flatMap { appName, strings in
            strings.filter { !pinnedSet.contains($0) }.map { text in
                RowItem(id: "false-\(appName)-\(text)", text: text, appName: appName, isPinned: false)
            }
        }
        return pinnedRows + fromHistory
    }

    private var filtered: [RowItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty { return flattened }
        return flattened.filter { $0.text.lowercased().contains(query) }
    }

    private func truncate(_ string: String, to length: Int) -> String {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= length { return trimmed }
        return String(trimmed.prefix(length)) + "…"
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search…", text: $searchText)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .padding(12)
                .font(.system(size: 14))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, row in
                            rowButton(row: row, index: index)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .focusable(true)
                .onKeyPress(.upArrow) {
                    selectedIndex = max(0, selectedIndex - 1)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    selectedIndex = min(filtered.count - 1, selectedIndex + 1)
                    return .handled
                }
                .onKeyPress(.return) {
                    guard selectedIndex >= 0, selectedIndex < filtered.count else { return .ignored }
                    onSelect(filtered[selectedIndex].text)
                    return .handled
                }
                .onChange(of: selectedIndex) { _, newIndex in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 400)
        .background(VisualEffectBackground(material: .hudWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .scaleEffect(appeared ? 1.0 : 0.95)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            isSearchFocused = true
            selectedIndex = 0
            withAnimation(.easeOut(duration: 0.2)) {
                appeared = true
            }
        }
        .onExitCommand { onClose() }
        .onChange(of: searchText) { _, _ in
            selectedIndex = min(selectedIndex, max(0, filtered.count - 1))
        }
        .onChange(of: filtered.count) { _, newCount in
            selectedIndex = min(selectedIndex, max(0, newCount - 1))
        }
    }

    private func rowButton(row: RowItem, index: Int) -> some View {
        let isSelected = index == selectedIndex
        let isHovered = hoveredId == row.id
        return Button {
            onSelect(row.text)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                if row.isPinned {
                    Text("📌")
                        .font(.system(size: 12))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(truncate(row.text, to: 60))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.appName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor(isSelected: isSelected, isHovered: isHovered))
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredId = hovering ? row.id : nil
        }
        .contextMenu {
            if row.isPinned {
                Button("Unpin") { onUnpin(row.text) }
            } else {
                Button("Pin") { onPin(row.text) }
            }
        }
        .id(index)
    }

    private func backgroundColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return Color.accentColor.opacity(0.35)
        }
        if isHovered {
            return Color(nsColor: .controlBackgroundColor).opacity(0.8)
        }
        return Color.clear
    }
}
