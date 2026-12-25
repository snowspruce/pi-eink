import SwiftUI

/// Web-mobile style chat header: circular avatar + role name on one line, content on
/// the next. The user avatar uses the accent fill; the agent avatar is neutral and
/// turns tinted while running (with the 4×3 dot matrix beside the name).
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
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(avatarBackground)
                    .frame(width: 22 * scale, height: 22 * scale)
                Image(systemName: role == .user ? "person.fill" : "sparkle")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(avatarForeground)
            }
            .accessibilityHidden(true)
            Text(name)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(role == .user ? Color.piTextPrimary : Color.piTextSecondary)
                .accessibilityIdentifier(nameIdentifier ?? "")
            if role == .agent && running {
                AgentRunningDots(identifier: dotsIdentifier, scale: scale)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 22 * scale, alignment: .leading)
    }

    private var avatarBackground: Color {
        switch role {
        case .user:
            return Color.piAccent
        case .agent:
            return running ? Color.piAccent.opacity(0.16) : Color.piSurface
        }
    }

    private var avatarForeground: Color {
        switch role {
        case .user:
            return Color.piOnAccent
        case .agent:
            return running ? Color.piAccent : Color.piTextSecondary
        }
    }
}
