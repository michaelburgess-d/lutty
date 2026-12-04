import SwiftUI

/// A collapsible inspector section: a title row with a chevron, then its content while open.
///
/// Each disclosure has a stable `id`. Whether it is open is saved per person in `LuttySettings`, so a section
/// stays as it was left across tabs and launches. An id never toggled uses `defaultExpanded`. A caller that drives
/// the state itself, such as a search that opens the matching groups, passes `expanded`; while it does, the saved
/// state is neither read nor changed.
struct LuttyDisclosure<Content: View>: View {
    let title: String
    let id: String
    var systemImage: String?
    /// Short text at the end of the title row, such as a count. VoiceOver reads it with the title.
    var detail: String?
    /// Shows a small spinner in the title row, such as while a list loads.
    var busy = false
    var defaultExpanded = true
    /// Overrides the saved state while set.
    var expanded: Binding<Bool>?
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = LuttySettings.shared

    init(_ title: String, id: String, systemImage: String? = nil, detail: String? = nil, busy: Bool = false,
         defaultExpanded: Bool = true, expanded: Binding<Bool>? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.id = id
        self.systemImage = systemImage
        self.detail = detail
        self.busy = busy
        self.defaultExpanded = defaultExpanded
        self.expanded = expanded
        self.content = content
    }

    private var isExpanded: Bool {
        expanded?.wrappedValue ?? settings.isSectionExpanded(id, default: defaultExpanded)
    }

    var body: some View {
        let open = isExpanded
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 12)
                    if let systemImage {
                        Image(systemName: systemImage).foregroundStyle(LuttyTheme.accent)
                    }
                    Text(title)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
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
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityHint(open ? "Collapses this section." : "Expands this section.")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("lutty.disclosure.\(id)")
            if open {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func toggle() {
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
