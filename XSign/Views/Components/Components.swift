import SwiftUI
import XSignCore

// MARK: - Theme

enum Theme {
    /// The red itself: solid buttons and badges, with white on top.
    static let accent = Color(hex: "#F0435A")
    /// The red for text and icons: a little lighter on black and darker on
    /// white, so small text stays readable.
    static let accentText = Color(dark: "#FF7086", light: "#C92640")
    /// Behind red text: tinted buttons and the selected tab.
    static let accentTint = accent.opacity(0.18)
    static let beta = Color(dark: "#B98AFF", light: "#7A3FD6")
    static let good = Color(dark: "#30D158", light: "#1A7432")
    static let warn = Color(dark: "#FF9F0A", light: "#A84A00")

    static let page = Color(.systemGroupedBackground)
    static let card = Color(.secondarySystemGroupedBackground)
    static let raised = Color(.tertiarySystemGroupedBackground)
    static let stroke = Color.primary.opacity(0.07)

    static let cardRadius: CGFloat = 28
}

extension Appearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        Scanner(string: cleaned).scanHexInt64(&value)
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    init(dark: String, light: String) {
        let dark = UIColor(Color(hex: dark)), light = UIColor(Color(hex: light))
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

extension View {
    /// Page background + room for the floating tab bar.
    func screen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.page.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
    }

    /// The rounded surface behind cards and lists.
    func cardSurface() -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

// MARK: - Building blocks

/// Heading above a card or list, e.g. "Your apps".
struct SectionLabel: View {
    let text: String
    var trailing: AnyView?
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 18

    init(_ text: String, trailing: AnyView? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(text)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            trailing
        }
        .textCase(nil)
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .accessibilityAddTraits(.isHeader)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
    }
}

/// One row of a list, with a hairline above it unless it's the first. The
/// hairline starts after the icon.
struct ListRow<Content: View>: View {
    let isFirst: Bool
    let inset: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst { Divider().padding(.leading, inset) }
            content
        }
    }
}

/// Rows together in one card. For long lists use ListRow in a lazy stack.
struct RowList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let inset: CGFloat
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                ListRow(isFirst: item.id == items.first?.id, inset: inset) { row(item) }
            }
        }
        .padding(.vertical, 4)
        .cardSurface()
    }
}

/// Gives a little under the finger.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Round icon in screen headers. `prominent` marks the one that adds things.
struct CircleIcon: View {
    let systemImage: String
    var prominent = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .frame(width: 44, height: 44)
            .background(prominent ? Theme.accent : Theme.card, in: Circle())
            .contentShape(Circle())
    }
}

struct CircleButton: View {
    let systemImage: String
    let label: String
    var prominent = false
    var action: () -> Void

    var body: some View {
        Button(action: action) { CircleIcon(systemImage: systemImage, prominent: prominent) }
            .buttonStyle(PressStyle())
            .accessibilityLabel(label)
    }
}

/// Refreshes every source, and shows that it's happening.
struct RefreshButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isRefreshing {
            ProgressView().frame(width: 44, height: 44)
        } else {
            CircleButton(systemImage: "arrow.clockwise", label: "Refresh") { Task { await model.refreshAll() } }
        }
    }
}

/// Screen title with a small line above it and round buttons beside it.
struct ScreenHeader<Trailing: View>: View {
    private let title: String
    private let detail: String?
    private let trailing: Trailing
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 30

    init(title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                if let detail {
                    Text(detail)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text(title)
                    .font(.system(size: size, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 54)
        .padding(.leading, 4)
        .padding(.top, 8)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// App icon: cached icon file, then remote icon URL, then a monogram.
struct AppIconView: View {
    let name: String
    var iconFileName: String?
    var iconURL: URL?
    var tintHex: String?
    var size: CGFloat = 60

    var body: some View {
        Group {
            if let iconFileName,
               let image = UIImage(contentsOfFile: AppPaths.icons.appendingPathComponent(iconFileName).path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let iconURL {
                AsyncImage(url: iconURL) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { monogram }
                }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 0.5))
    }

    private static let monogramColors = ["#5B4FE8", "#1C7C54", "#1F6FC2", "#B4530F", "#B8326E",
                                         "#6A4FB3", "#8A6414", "#4B7A1E", "#2B7480"]

    /// The same name always gets the same color, so sources without an icon
    /// can be told apart.
    private var monogramColor: Color {
        if let tintHex { return Color(hex: tintHex) }
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Color(hex: Self.monogramColors[sum % Self.monogramColors.count])
    }

    private var monogram: some View {
        ZStack {
            monogramColor
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

/// Capsule action button that becomes a progress ring while a job runs.
struct ActionPill: View {
    enum Kind {
        /// The main action of a card.
        case solid
        /// Something to do: Get, Install, Update.
        case tinted
        /// Possible, but nothing needs doing: Reinstall.
        case quiet
    }

    let title: String
    var kind: Kind = .tinted
    var phase: JobPhase?
    var action: () -> Void
    var cancel: (() -> Void)?

    var body: some View {
        if let phase, phase.isBusy {
            Button { cancel?() } label: {
                ZStack {
                    ProgressRing(progress: phase.progress)
                    Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accentText)
                }
                .frame(width: 32, height: 32)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
        } else {
            Button {
                Haptics.tap()
                action()
            } label: {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, kind == .solid ? 18 : 13)
                    .padding(.vertical, kind == .solid ? 11 : 7)
                    .foregroundStyle(foreground)
                    .background(background, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }

    private var foreground: Color {
        switch kind {
        case .solid: return .white
        case .tinted: return Theme.accentText
        case .quiet: return .primary
        }
    }

    private var background: Color {
        switch kind {
        case .solid: return Theme.accent
        case .tinted: return Theme.accentTint
        case .quiet: return Theme.raised
        }
    }
}

/// Full-width button inside a card.
struct WideButton: View {
    let title: String
    var prominent = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background(prominent ? Theme.accent : Theme.raised, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

struct ProgressRing: View {
    let progress: Double?
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 3)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.25), value: progress)
            } else {
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
            }
        }
    }
}

struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(tint)
        .background(tint.opacity(0.13), in: Capsule())
    }
}

/// Marks a pre-release next to its version.
struct BetaTag: View {
    var body: some View {
        Text("beta").font(.caption.weight(.semibold)).foregroundStyle(Theme.beta)
    }
}

/// "1.3 → 1.4", or just the version when there's nothing newer.
struct VersionText: View {
    var installed: String?
    let latest: String
    var isBeta = false
    /// Red on the new version, where the update is the point of the row.
    var highlighted = false

    var body: some View {
        HStack(spacing: 5) {
            if let installed {
                Text(installed)
                Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).accessibilityLabel("to")
            }
            Text(latest)
                .fontWeight(highlighted ? .semibold : .regular)
                .foregroundStyle(highlighted ? Theme.accentText : Color.secondary)
            if isBeta { BetaTag() }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// One-line status under a row title: job progress or error.
struct PhaseText: View {
    let phase: JobPhase
    var onDismiss: () -> Void

    var body: some View {
        Text(phase.label)
            .font(.footnote)
            .foregroundStyle(phase.isBusy ? Theme.accentText : (phase == .finished ? Theme.good : Color.red))
            .lineLimit(phase.isBusy || phase == .finished ? 3 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .onTapGesture(perform: onDismiss)
    }
}

// MARK: - Formatting helpers

extension Date {
    var relative: String {
        if abs(timeIntervalSinceNow) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: self, relativeTo: Date())
    }
}

extension Int {
    /// "1 app", "4 apps", "24,180 apps".
    func counted(_ noun: String) -> String { "\(formatted()) \(noun)\(self == 1 ? "" : "s")" }
}

extension Int64 {
    var byteString: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension CertificateRecord {
    var daysLeft: Int? {
        expirationDate.map { Calendar.current.dateComponents([.day], from: Date(), to: $0).day ?? 0 }
    }

    /// Whole months left, up to a year, for the bar on Home.
    var monthsLeft: Int? {
        guard let days = daysLeft else { return nil }
        if isExpired { return 0 }
        return min(12, max(1, Int((Double(days) / 30.4).rounded())))
    }

    var expiryText: String {
        guard let days = daysLeft else { return "No expiry" }
        if isExpired { return "Expired" }
        return days <= 1 ? "Expires today" : "\(days) days left"
    }

    var expiryTint: Color {
        guard let days = daysLeft else { return .secondary }
        if isExpired { return .red }
        return days < 7 ? Theme.warn : Theme.good
    }
}
