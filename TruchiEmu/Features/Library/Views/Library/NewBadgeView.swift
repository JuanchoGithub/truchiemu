import SwiftUI

// Small "NEW" corner pill shown on games inside the new-games window.
// "NEW" stays verbatim in all languages.
struct NewBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(verbatim: "NEW")
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .tracking(0.4)
            .foregroundColor(AppColors.textOnAccent(for: AppColors.brandAccent, colorScheme: colorScheme))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(AppColors.brandAccent)
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .accessibilityLabel(Text(verbatim: "New"))
    }
}
