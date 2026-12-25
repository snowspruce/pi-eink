import SwiftUI

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}

struct LiveBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color.piSuccess)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.piSuccess)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.piSuccess.opacity(0.14))
        .clipShape(Capsule())
    }
}
