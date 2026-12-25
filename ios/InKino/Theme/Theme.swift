// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Palette, type, and building blocks shared by all screens, matching the Android app's
/// CinemaUi.java. See docs/theming.md.
enum Theme {
    // All text colours meet WCAG AA on the background.
    static let background = Color(hex: 0x091620)
    static let surface = Color(hex: 0x132532)
    static let surfaceRaised = Color(hex: 0x1C3342)
    static let text = Color(hex: 0xF5FAFC)
    static let muted = Color(hex: 0xB4C6D0)
    static let accent = Color(hex: 0x69E4D0)
    static let accentSoft = accent.opacity(0.2)
    static let onAccent = Color(hex: 0x061D21)
    static let border = Color(hex: 0x33505E)
    static let warning = Color(hex: 0xF5C26B)
    static let onWarning = Color(hex: 0x2B1C00)
    static let error = Color(hex: 0xFF9A8F)
    static let onError = Color(hex: 0x3B0A06)

    static let margin: CGFloat = 20
    static let gap: CGFloat = 12
    static let sectionGap: CGFloat = 28
    static let buttonHeight: CGFloat = 64
    static let corner: CGFloat = 16
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

/// A system font of a given size that grows with the user's text size setting.
private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

extension View {
    func scaledFont(
        _ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default
    ) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }

    func bodyText() -> some View {
        scaledFont(17).foregroundStyle(Theme.text)
    }

    func caption() -> some View {
        scaledFont(15).foregroundStyle(Theme.muted)
    }

    func card() -> some View {
        background(Theme.surface, in: .rect(cornerRadius: Theme.corner))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(Theme.border)
            }
    }
}

struct SectionHeading: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .scaledFont(20, .semibold)
            .foregroundStyle(Theme.text)
            .padding(.top, Theme.sectionGap - Theme.gap)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A scrolling page with the standard margins and title. Its content is at least as tall as the
/// screen, so a Spacer can push buttons to the bottom.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { screen in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.gap) { content }
                    .padding(.horizontal, Theme.margin)
                    .padding(.vertical, Theme.gap)
                    .frame(
                        maxWidth: .infinity, minHeight: screen.size.height, alignment: .topLeading)
            }
        }
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }
}

/// Filled (primary) or outlined (secondary) full-width button.
struct CinemaButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(18, .medium)
            .multilineTextAlignment(.center)
            .foregroundStyle(primary ? Theme.onAccent : Theme.text)
            .padding(.horizontal, Theme.gap)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight)
            .background(
                primary ? Theme.accent : Theme.surfaceRaised, in: .rect(cornerRadius: Theme.corner)
            )
            .overlay {
                if !primary {
                    RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(Theme.border)
                }
            }
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == CinemaButtonStyle {
    static var primary: Self { .init(primary: true) }
    static var secondary: Self { .init() }
}

/// A rounded status label. Colour is never the only cue: the text says it too.
struct StatusPill: View {
    let text: String
    let tone: PlaybackSession.Tone

    var body: some View {
        Text(text)
            .scaledFont(18, .medium)
            .multilineTextAlignment(.center)
            .foregroundStyle(colors.ink)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(colors.fill, in: .rect(cornerRadius: 24))
    }

    private var colors: (fill: Color, ink: Color) {
        switch tone {
        case .neutral: return (Theme.surfaceRaised, Theme.text)
        case .active: return (Theme.accentSoft, Theme.accent)
        case .ok: return (Theme.accent, Theme.onAccent)
        case .warning: return (Theme.warning, Theme.onWarning)
        case .error: return (Theme.error, Theme.onError)
        }
    }
}

/// A film in a list: title and detail, and what a tap does.
struct FilmRow: View {
    let title: String
    let detail: String
    let status: String
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: Theme.gap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).scaledFont(19, .medium).foregroundStyle(Theme.text)
                if !detail.isEmpty { Text(detail).caption() }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(status)
                .scaledFont(14, .medium)
                .foregroundStyle(isHighlighted ? Theme.onAccent : Theme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isHighlighted ? Theme.accent : Theme.accentSoft, in: .capsule)
        }
        .padding(16)
        .frame(minHeight: 76)
        .card()
        .contentShape(.rect)
    }
}

/// A muted message for empty lists.
struct EmptyMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .scaledFont(16)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
            .card()
    }
}

/// Spoken messages for VoiceOver users.
@MainActor
enum Announcement {
    /// Waits for other speech instead of interrupting it.
    static func post(_ text: String) {
        guard !text.isEmpty else { return }
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(message).post()
    }
}
