import SwiftUI

/// Prominent top-level divider for the 3 major Settings domains (On This Device, Immich Server,
/// Culling & App) with generous breathing room so each group reads clearly at a glance.
struct SettingsSectionHeader: View {
    var title: String
    var subtitle: String
    var symbol: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.violetInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .scaledFont(16, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .scaledFont(12)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 28)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The grouped list the Settings sheet and the operations screens are built from: a small muted
/// section label over a white card of rows separated by hairlines, on paper.
///
/// This chrome lives beside Settings rather than in `Theme` because it is list furniture, not the
/// design language: only Settings, Method, Storage, Log and Conflicts draw rows this way.
struct SettingsCard<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .scaledFont(11, weight: .semibold)
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 4)
                    .padding(.bottom, 6)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }
}

/// One line of a card. The row lays its children out horizontally, so a caller can put a label, a
/// value, a toggle or a whole text field in it.
struct SettingsRow<Content: View>: View {
    var alignment: VerticalAlignment
    @ViewBuilder var content: Content

    init(alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        HStack(alignment: alignment, spacing: 10) { content }
            .scaledFont(13.5)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
    }
}

/// The leading text of a row: what the setting is, and under it the one thing worth knowing.
struct SettingsLabel: View {
    var title: String
    var note: String?

    init(_ title: String, note: String? = nil) {
        self.title = title
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
            if let note {
                Text(note)
                    .scaledFont(11)
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(1)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The hairline between two rows. Inset from the left so the card's corner stays clean.
struct SettingsSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Theme.ink.opacity(0.06))
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

/// The grey chevron on a row that pushes somewhere.
struct SettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .scaledFont(12, weight: .semibold)
            .foregroundStyle(Theme.faint)
    }
}

/// A note under a card: the sentence that says what the rows above do, in muted ink.
struct SettingsNote: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .scaledFont(12)
            .foregroundStyle(Theme.muted)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 6)
    }
}

/// How every pushed screen opens: the serif name and one sentence saying what it is for.
struct OpsTitle: View {
    var title: String
    var sentence: String

    init(_ title: String, sentence: String) {
        self.title = title
        self.sentence = sentence
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .scaledFont(26, design: .serif)
                .foregroundStyle(Theme.ink)
            Text(sentence)
                .scaledFont(12)
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }
}

/// What a screen says when it has nothing to list, in the Theme's ink rather than the system's.
struct OpsEmptyState: View {
    var title: String
    var symbol: String
    var sentence: String

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title).foregroundStyle(Theme.ink)
            } icon: {
                Image(systemName: symbol).foregroundStyle(Theme.faint)
            }
        } description: {
            Text(sentence).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// Paper under the content, and a navigation bar that carries only the way back. Every screen
    /// pushed out of Settings wears this.
    func opsScreen() -> some View {
        background(Theme.paper.ignoresSafeArea())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.paper, for: .navigationBar)
    }
}
