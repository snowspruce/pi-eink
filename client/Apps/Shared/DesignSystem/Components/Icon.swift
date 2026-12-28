import SwiftUI

/// Central SF Symbol catalog. Feature views must reference `DSIcon` cases instead of
/// raw symbol strings so icons stay consistent across pages (G8 guard enforces this).
enum DSIcon: String, CaseIterable {
    // Navigation / chrome
    case refresh = "arrow.clockwise"
    case refreshCircle = "arrow.clockwise.circle"
    case settings = "gearshape"
    case share = "square.and.arrow.up"
    case queue = "list.bullet.rectangle"
    case search = "magnifyingglass"
    case pin = "pin"
    case pinFill = "pin.fill"
    case close = "xmark"
    case closeCircleFill = "xmark.circle.fill"
    case closeOctagon = "xmark.octagon"
    case chevronLeft = "chevron.left"
    case chevronDown = "chevron.down"
    case chevronUp = "chevron.up"
    case chevronRight = "chevron.right"
    case chevronUpDown = "chevron.up.chevron.down"
    case arrowUp = "arrow.up"
    case arrowDown = "arrow.down"
    case arrowUpCircle = "arrow.up.circle"
    case arrowUpCircleFill = "arrow.up.circle.fill"
    case arrowDownCircleFill = "arrow.down.circle.fill"
    case newSession = "square.and.pencil"
    case branch = "arrow.triangle.branch"
    case macWindowNew = "macwindow.badge.plus"
    case lock = "lock.fill"
    case sidebarLeft = "sidebar.left"
    case terminal = "terminal"
    case terminalFill = "terminal.fill"

    // Status / state
    case warning = "exclamationmark.triangle"
    case warningFill = "exclamationmark.triangle.fill"
    case shieldFill = "exclamationmark.shield.fill"
    case questionBubbleFill = "questionmark.bubble.fill"
    case clock = "clock"
    case checkmark = "checkmark"
    case checkmarkCircle = "checkmark.circle"
    case checkmarkCircleFill = "checkmark.circle.fill"
    case infoCircleFill = "info.circle.fill"
    case play = "play.circle"
    case playFill = "play.fill"
    case stopFill = "stop.fill"
    case pauseFill = "pause.fill"
    case ellipsis = "ellipsis"
    case questionmark = "questionmark"
    case arrowDownRight = "arrow.down.right"
    case live = "dot.radiowaves.left.and.right"
    case antenna = "antenna.radiowaves.left.and.right"
    case bellBadge = "bell.badge"
    case sparkle = "sparkle"
    case personFill = "person.fill"
    case cpu = "cpu"
    case checklist = "checklist"
    case flowchart = "flowchart"
    case people = "person.2.fill"
    case gears = "gearshape.2.fill"

    // Lists / content
    case plus = "plus"
    case plusCircleFill = "plus.circle.fill"
    case folder = "folder"
    case folderFill = "folder.fill"
    case photo = "photo"
    case photoFailed = "photo.badge.exclamationmark"
    case photoOnRectangle = "photo.on.rectangle"
    case camera = "camera"
    case file = "doc"
    case docText = "doc.text"
    case docOnDoc = "doc.on.doc"
    case textBubble = "text.bubble"
    case bubbleLeftRight = "bubble.left.and.bubble.right"
    case tray = "tray"
    case textAppend = "text.append"
    case arrowDownDoc = "arrow.down.doc"
    case compact = "arrow.down.right.and.arrow.up.left"
    case arrowTriangleSwap = "arrow.triangle.2.circlepath"
    case logout = "rectangle.portrait.and.arrow.right"
    case trash = "trash"
    case pencil = "pencil"
    case globe = "globe"
    case keyFill = "key.fill"
    case phone = "iphone"

    // Question controls
    case radio = "circle"
    case radioSelected = "largecircle.fill.circle"
    case checkbox = "square"
    case checkboxSelected = "checkmark.square.fill"
    case todoInProgress = "circle.lefthalf.filled"
    case todoRemoved = "minus.circle"

    var systemName: String { rawValue }
}

/// Icon size tiers for `DSIconView`. Uses PiFontMetrics so Dynamic Type/app scale applies.
enum DSIconSize: CGFloat {
    case micro = 9
    case tiny = 11
    case small = 13
    case regular = 15
    case control = 17
    case large = 18
    case title = 24
    case hero = 32
}

/// The only approved way to render an icon in feature views. Pass `label` only when the
/// icon itself is meaningful to VoiceOver; otherwise it is hidden as decorative.
struct DSIconView: View {
    let icon: DSIcon
    var size: DSIconSize? = .regular
    var weight: Font.Weight = .regular
    var label: String? = nil

    @Environment(\.appScale) private var scale

    var body: some View {
        Group {
            if let size {
                Image(systemName: icon.systemName)
                    .font(piFont(size.rawValue, weight: weight, scale: scale))
            } else {
                Image(systemName: icon.systemName)
                    .fontWeight(weight)
            }
        }
        .accessibilityHidden(label == nil)
        .accessibilityLabel(label ?? "")
    }
}

/// Text + icon pair for buttons and labels; inherits the surrounding font when `size` is
/// nil so filled/quiet button styles control the final typography.
struct DSLabel: View {
    let title: String
    let icon: DSIcon
    var size: DSIconSize? = nil
    var spacing: CGFloat = DSSpacing.sm

    var body: some View {
        HStack(spacing: spacing) {
            DSIconView(icon: icon, size: size)
            Text(title)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

/// Menu-item label variant: SwiftUI's `Menu` preserves identifiers/accessibility only
/// for native `Label` items, so menu rows use this while still referencing `DSIcon`.
struct DSMenuLabel: View {
    let title: String
    let icon: DSIcon

    var body: some View {
        Label(title, systemImage: icon.systemName)
    }
}
