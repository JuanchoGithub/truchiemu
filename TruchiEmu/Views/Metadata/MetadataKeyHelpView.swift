import SwiftUI

// MARK: - Key Help

/// The help and the test of the key of a metadata source.
///
/// The view shows the page where the user gets the key, the steps to get the
/// key, and a button that tests the key.
struct MetadataKeyHelpView: View {
    let source: MetadataSourceID

    /// The values that the user typed. The test uses these values.
    var input: MetadataKeyTestInput = MetadataKeyTestInput()

    /// The method that saves the values before the test.
    var save: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @State private var result: MetadataKeyTestResult?
    @State private var isTesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.md) {
                if let url = source.help.url {
                    Link(destination: url) {
                        Label(loc.localized(source.help.needsKey ? "metadata.keyTest.getKey" : "metadata.keyTest.moreInfo"),
                              systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                    .foregroundStyle(AppColors.brandAccent)
                }

                Spacer(minLength: AppSpacing.sm)

                SettingsActionButton(loc.localized(source.help.needsKey ? "metadata.keyTest.test" : "metadata.keyTest.testSource"),
                                     systemImage: "checkmark.circle") {
                    runTest()
                }
                .disabled(isTesting)
            }

            Text(loc.localized(source.help.instructionKey))
                .font(.caption)
                .foregroundStyle(AppColors.textSecondary(colorScheme))
                .fixedSize(horizontal: false, vertical: true)

            if isTesting {
                HStack(spacing: AppSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(loc.localized("metadata.keyTest.running"))
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
            } else if let result {
                Label(result.message,
                      systemImage: result.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(result.isSuccess ? AppColors.success(colorScheme) : AppColors.error(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Sends the test to the service of the source.
    @MainActor
    private func runTest() {
        isTesting = true
        result = nil
        // The app saves the values first. The test then uses the same values
        // that the app uses later.
        save()
        Task { @MainActor in
            result = await MetadataKeyTester.test(source, input: input)
            isTesting = false
        }
    }
}

// MARK: - Source Row

/// One metadata source in the settings and in the setup wizard.
///
/// The row shows the name of the source, the on/off switch, the key fields,
/// the page where the user gets the key, the steps to get the key, and a
/// button that tests the key.
struct MetadataSourceRowView<Fields: View>: View {
    let source: MetadataSourceID
    let title: String
    let icon: String

    /// The switch of the source. The value is nil for a source that the app
    /// always uses.
    var isOn: Binding<Bool>?

    /// The values that the user typed. The test uses these values.
    var input: MetadataKeyTestInput = MetadataKeyTestInput()

    /// The method that saves the values before the test.
    var save: () -> Void = {}

    @ViewBuilder var fields: () -> Fields

    @Environment(\.colorScheme) private var colorScheme

    init(source: MetadataSourceID,
         title: String,
         icon: String,
         isOn: Binding<Bool>? = nil,
         input: MetadataKeyTestInput = MetadataKeyTestInput(),
         save: @escaping () -> Void = {},
         @ViewBuilder fields: @escaping () -> Fields) {
        self.source = source
        self.title = title
        self.icon = icon
        self.isOn = isOn
        self.input = input
        self.save = save
        self.fields = fields
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack(spacing: AppSpacing.md) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
                Text(title)
                    .fontWeight(.medium)
                Spacer()
                if let isOn {
                    Toggle("", isOn: isOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(AppColors.brandAccentSecondary)
                }
            }

            fields()

            MetadataKeyHelpView(source: source, input: input, save: save)
        }
    }
}
