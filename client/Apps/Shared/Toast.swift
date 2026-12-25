import SwiftUI

enum ToastStyle: Equatable {
    case info
    case success
    case error

    var color: Color {
        switch self {
        case .info: return .accentColor
        case .success: return .piSuccess
        case .error: return .piDanger
        }
    }

    var icon: String {
        switch self {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let style: ToastStyle
}

private struct ToastOverlayModifier: ViewModifier {
    @Binding var toast: ToastMessage?
    @Environment(\.piReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let current = toast {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: current.style.icon)
                            .foregroundStyle(current.style.color)
                        Text(current.text)
                            .font(.subheadline)
                            .foregroundStyle(Color.piTextPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 2)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(current.text)
                    .id(current.id)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: toast?.id)
            .task(id: toast?.id) {
                guard let current = toast else { return }
                try? await Task.sleep(nanoseconds: 2_800_000_000)
                if Task.isCancelled { return }
                if toast?.id == current.id {
                    toast = nil
                }
            }
    }
}

extension View {
    func toastOverlay(_ toast: Binding<ToastMessage?>) -> some View {
        modifier(ToastOverlayModifier(toast: toast))
    }
}
