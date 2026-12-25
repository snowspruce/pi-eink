import SwiftUI

enum ToastStyle: Equatable {
    case info
    case success
    case error

    var color: Color {
        switch self {
        case .info: return .piAccent
        case .success: return .piSuccess
        case .error: return .piDanger
        }
    }

    var icon: DSIcon {
        switch self {
        case .info: return .infoCircleFill
        case .success: return .checkmarkCircleFill
        case .error: return .warningFill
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
                    DSToastView(
                        text: current.text,
                        icon: current.style.icon,
                        color: current.style.color
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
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
