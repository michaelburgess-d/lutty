import SwiftUI

/// A collapsible inspector section. Every subtitle in every inspector is one of these.
///
/// A `section` is a pane's subtitle: a slight gap above, the title with a chevron at the trailing edge, a thin bar
/// across the pane under the title, then its content while open. A `group` sits inside a section: a smaller title
/// with its chevron first and no bar.
///
/// Each disclosure has a stable `id`. Whether it is open is saved per person in `LuttySettings`, so a section
/// stays as it was left across tabs and launches. An id never toggled uses `defaultExpanded`. A caller that drives
/// the state itself, such as a search that opens the matching groups, passes `expanded`; while it does, the saved
/// state is neither read nor changed. `revealed` opens the section without changing either state, for a tutorial
/// step or a jump that targets a control inside it.
struct LuttyDisclosure<Content: View>: View {
    enum Level {
        case section, group
    }

    let title: String
    let id: String
    var systemImage: String?
    /// Short text at the end of the title row, such as a count. VoiceOver reads it with the title.
    var detail: String?
    /// Shows a small spinner in the title row, such as while a list loads.
    var busy = false
    var level = Level.section
    var defaultExpanded = true
    /// Overrides the saved state while set.
    var expanded: Binding<Bool>?
    /// Holds the section open while true, whatever its state.
    var revealed = false
    /// Keeps the title from opening or closing the section, such as while a tool inside it is in use.
    var locked = false
    private var accessory: AnyView?
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = LuttySettings.shared

    init(_ title: String, id: String, systemImage: String? = nil, detail: String? = nil, busy: Bool = false,
         level: Level = .section, defaultExpanded: Bool = true, expanded: Binding<Bool>? = nil,
         revealed: Bool = false, locked: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.id = id
        self.systemImage = systemImage
        self.detail = detail
        self.busy = busy
        self.level = level
        self.defaultExpanded = defaultExpanded
        self.expanded = expanded
        self.revealed = revealed
        self.locked = locked
        self.content = content
    }

    /// Controls at the end of the title row, before the chevron, such as a reset button. They are not part of the
    /// title's click area.
    func accessory<Accessory: View>(@ViewBuilder _ accessory: () -> Accessory) -> LuttyDisclosure {
        var copy = self
        copy.accessory = AnyView(accessory())
        return copy
    }

    private var isExpanded: Bool {
        revealed || (expanded?.wrappedValue ?? settings.isSectionExpanded(id, default: defaultExpanded))
    }

    var body: some View {
        let open = isExpanded
        let section = level == .section
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button(action: toggle) {
                    HStack(spacing: 7) {
                        if !section { chevron(open) }
                        if let systemImage {
                            Image(systemName: systemImage).foregroundStyle(LuttyTheme.secondary)
                        }
                        Text(title)
                            .font(section ? LuttyTheme.sectionFont : LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        if busy { ProgressView().controlSize(.small) }
                        if let detail {
                            Text(detail)
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: section ? 28 : 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityHint(open ? "Collapses this section." : "Expands this section.")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.disclosure.\(id)")
                if let accessory { accessory }
                if section {
                    // The same toggle as the title, so the chevron stays at the trailing edge past any accessory.
                    Button(action: toggle) {
                        chevron(open).frame(width: 16, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(locked)
                    .accessibilityHidden(true)
                }
            }
            if section {
                Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            if open {
                VStack(alignment: .leading, spacing: section ? 10 : 8, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, section ? 11 : 6)
            }
        }
        .padding(.top, section ? 6 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func chevron(_ open: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 12)
    }

    private func toggle() {
        // A revealed section is held open, so a click would only change what it returns to.
        guard !revealed else { return }
        let next = !isExpanded
        withAnimation(.easeInOut(duration: 0.16)) {
            if let expanded {
                expanded.wrappedValue = next
            } else {
                settings.setSections([id], expanded: next)
            }
        }
    }
}
