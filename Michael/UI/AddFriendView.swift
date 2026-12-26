import SwiftUI

/// A UsernameCheck is the result of checking a typed username.
enum UsernameCheck {
    case none
    case checking
    case found(UserRecord)
    case notFound
}

/// AddFriendView starts sharing with a user by username. The username is
/// checked as it is typed, with a red ✕ for a name that can't exist or isn't
/// found, and a green ✓ for a user who exists.
struct AddFriendView: View {
    var model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var check = UsernameCheck.none
    @State private var isAdding = false
    @State private var errorMessage: String?
    @FocusState private var fieldFocused: Bool

    /// BottomID names the last element, which the view scrolls to.
    private let bottomID = "bottom"

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 24) {
                        Image(.addFriends)
                            .resizable()
                            .scaledToFit()
                            .accessibilityHidden(true)
                            .frame(maxWidth: 260)
                            .padding(.top, 24)
                        Text("Share your location with a new friend")
                            .font(Theme.headline6)
                            .foregroundStyle(Color.textPrimary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)

                        HStack {
                            TextField("Username", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($fieldFocused)
                                .submitLabel(.done)
                                .onSubmit {
                                    add()
                                }
                            checkIcon()
                        }
                        .font(.callout)
                        .padding(.horizontal, 16)
                        .frame(height: 50)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.outline, lineWidth: 1)
                        }
                        .padding(.horizontal, 48)

                        Button("Add friend") {
                            add()
                        }
                        .buttonStyle(ZoodButtonStyle())
                        .disabled(!canAdd())
                        .accessibilityIdentifier("addFriend.submit")

                        ShareLink(item: inviteMessage()) {
                            Text("Invite a friend")
                        }
                        .buttonStyle(ZoodTextButtonStyle())
                        .id(bottomID)
                    }
                    .frame(maxWidth: .infinity)
                }
                // The keyboard opens with the screen and can cover the
                // username field on a short screen, so the view scrolls to
                // keep its bottom (the field and buttons) above the keyboard.
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.safeAreaInsets.bottom
                } action: { _ in
                    withAnimation {
                        scroller.scrollTo(bottomID, anchor: .bottom)
                    }
                }
            }
            .background(Color.background)
            .navigationTitle("Friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .task(id: username) {
            await checkUsername()
        }
        .onAppear {
            fieldFocused = true
        }
        .alert("Error", isPresented: errorShown()) {
            Button("OK", role: .cancel) {
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func checkIcon() -> some View {
        switch check {
        case .none:
            EmptyView()
        case .checking:
            ProgressView()
        case .found:
            Image(systemName: "checkmark")
                .foregroundStyle(Color.zoodGreen)
                .accessibilityLabel(Text("User found"))
        case .notFound:
            Image(systemName: "xmark")
                .foregroundStyle(Color.zoodRedLight)
                .accessibilityLabel(Text("No such user"))
        }
    }

    /// CheckUsername looks the typed name up after a short pause in typing.
    /// The task is cancelled when the text changes again.
    private func checkUsername() async {
        let normalized = AuthenticationManager.normalizedUsername(username)
        if normalized.isEmpty {
            check = .none
            return
        }
        if !AuthenticationManager.isValidUsername(normalized) || normalized == model.account?.username {
            check = .notFound
            return
        }
        check = .checking
        do {
            try await Task.sleep(for: .milliseconds(300))
        } catch {
            return
        }
        let user: UserRecord?
        do {
            user = try await model.friendshipManager.findUser(username: normalized)
        } catch {
            if !Task.isCancelled {
                // A network error leaves no icon.
                check = .none
            }
            return
        }
        if Task.isCancelled {
            return
        }
        if let user = user {
            check = .found(user)
        } else {
            check = .notFound
        }
    }

    private func canAdd() -> Bool {
        if isAdding {
            return false
        }
        if case .found = check {
            return true
        }
        return false
    }

    private func add() {
        guard case .found(let user) = check, !isAdding else {
            return
        }
        isAdding = true
        do {
            try model.friendshipManager.addFriend(user)
            model.map.reloadFriends()
            dismiss()
        } catch {
            DebugLog.write("add friend: \(error)")
            errorMessage = String(localized: "Error enabling sharing. Try again.")
        }
        isAdding = false
    }

    private func errorShown() -> Binding<Bool> {
        return Binding(get: {
            return errorMessage != nil
        }, set: { shown in
            if !shown {
                errorMessage = nil
            }
        })
    }
}

/// InviteMessage returns the text sent when inviting someone to Zood.
func inviteMessage() -> String {
    return String(localized: "Install Zood Location so we can securely share our location with each other. https://www.zood.xyz")
}
