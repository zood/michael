import SwiftUI

/// SafetyNumberView shows the number two friends compare to check that
/// their public keys haven't been tampered with.
struct SafetyNumberView: View {
    var model: AppModel
    var friend: FriendRecord

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Text("If you wish to verify the security of your encryption with \(friend.user.username), compare the number below with the number on their device.")
                    .foregroundStyle(Color.textBody)
                    .padding(.horizontal, 32)
                    .padding(.top, 24)
                Text(number())
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Color.textPrimary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .background(Color.background)
            .navigationTitle("Safety number")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: String(localized: "Our Zood Location safety number:\n\(number())"))
                }
            }
        }
    }

    private func number() -> String {
        guard let account = model.account else {
            return ""
        }
        return SafetyNumber.forUsers(myUsername: account.username, myPublicKey: account.publicKey,
                                     otherUsername: friend.user.username, otherPublicKey: friend.user.publicKey)
    }
}
