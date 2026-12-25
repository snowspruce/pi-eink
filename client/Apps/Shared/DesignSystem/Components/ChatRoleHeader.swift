import SwiftUI

/// Web-mobile style chat header: a compact role pill with avatar icon + name on one
/// line, content on the next. User uses the accent fill with contrast-audited onAccent;
/// agent uses a neutral elevated pill and turns accent-tinted while running (with the
/// 4×3 dot matrix inside the pill).
enum DSChatRole {
    case user
    case agent
}

struct DSChatRoleHeader: View {
    let role: DSChatRole
    let name: String
    let scale: CGFloat
    var nameIdentifier: String?
    var running: Bool = false
    var dotsIdentifier: String = "activity.dots"

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            HStack(spacing: 5) {
                Image(systemName: role == .user ? "person.fill" : "sparkle")
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(name)
                    .font(piFont(12.5, weight: .semibold, scale: scale))
                    .foregroundStyle(textColor)
                    .accessibilityIdentifier(nameIdentifier ?? "")
                if role == .agent && running {
                    AgentRunningDots(identifier: dotsIdentifier, scale: scale)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pillBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Spacer(minLength: 0)
        }
    }

    private var pillBackground: Color {
        switch role {
        case .user:
            return Color.piAccent
        case .agent:
            return running ? Color.piAccent.opacity(0.16) : Color.piElevated
        }
    }

    private var iconColor: Color {
        switch role {
        case .user:
            return Color.piOnAccent
        case .agent:
            return Color.piAccent
        }
    }

    private var textColor: Color {
        switch role {
        case .user:
            return Color.piOnAccent
        case .agent:
            return running ? Color.piTextPrimary : Color.piTextSecondary
        }
    }
}
