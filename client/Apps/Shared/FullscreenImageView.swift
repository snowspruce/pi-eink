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
                    .padding(16)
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

            HStack(spacing: 4) {
                if let image, let data = image.shareablePNGData {
                    ShareLink(
                        item: SharedImagePayload(data: data),
                        preview: SharePreview(settings.t("imageViewer.title"))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(settings.t("image.share"))
                    .accessibilityIdentifier("image.share")
                }
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t("common.close"))
            }
            .padding(12)

            VStack {
                Spacer()
                Text(settings.t("imageViewer.zoomHint"))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.bottom, 16)
            }
        }
        .background(Color.black)
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), 4)
    }
}
