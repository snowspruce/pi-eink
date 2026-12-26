import SwiftUI

struct FullscreenImagePresentation: ViewModifier {
    @Binding var isPresented: Bool
    let image: PlatformImage?
    let settings: AppSettings

    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(isPresented: $isPresented) {
            FullscreenImageView(image: image)
                .environmentObject(settings)
        }
        #else
        content.sheet(isPresented: $isPresented) {
            FullscreenImageView(image: image)
                .environmentObject(settings)
                .frame(minWidth: 520, minHeight: 460)
        }
        #endif
    }
}

struct FullscreenImageView: View {
    let image: PlatformImage?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(zoom)
                    .padding(DSSpacing.gutter)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                zoom = clamped(baseZoom * value.magnification)
                            }
                            .onEnded { value in
                                let finalZoom = clamped(baseZoom * value.magnification)
                                baseZoom = finalZoom
                                zoom = finalZoom
                            }
                    )
                    .accessibilityLabel(settings.t("message.image.label"))
            } else {
                Text(settings.t("message.image.failed"))
                    .foregroundStyle(.white.opacity(0.7))
            }

            HStack(spacing: DSSpacing.xs) {
                Button {
                    dismiss()
                } label: {
                    DSIconView(icon: .closeCircleFill, size: .title)
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t("common.close"))
            }
            .padding(DSSpacing.lg)

            VStack {
                Spacer()
                Text(settings.t("imageViewer.zoomHint"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, DSSpacing.gutter)
            }
        }
        .background(Color.black)
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), 4)
    }
}
