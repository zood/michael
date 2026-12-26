import PhotosUI
import SwiftUI

/// SettingsView is the settings screen. It covers the account and its
/// avatar, the theme, the privacy policy, inviting a friend, the version and
/// licenses, logging out, and deleting the account.
struct SettingsView: View {
    var model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var choosesAvatarSource = false
    @State private var showsPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var cropItem: CropItem?
    @State private var avatarVersion = 0
    @State private var confirmsLogOut = false
    @State private var confirmsDelete = false
    /// DeletionStep is what deleting the account is doing, or nil when it
    /// isn't running.
    @State private var deletionStep: AccountDeletionStep?
    @State private var errorMessage: String?
    @State private var showsDebugLog = false

    var body: some View {
        NavigationStack {
            List {
                if let account = model.account {
                    Section {
                        profileRow(account)
                    }
                }

                Section {
                    Picker(selection: themeBinding()) {
                        Text("System default").tag(Theme.Choice.system)
                        Text("Light").tag(Theme.Choice.light)
                        Text("Dark").tag(Theme.Choice.dark)
                    } label: {
                        Label("Theme", systemImage: "circle.lefthalf.filled")
                    }
                    .accessibilityIdentifier("settings.theme")
                    Link(destination: URL(string: "https://www.zood.xyz/privacy/mobile-apps")!) {
                        Label("Privacy policy", systemImage: "hand.raised")
                    }
                    ShareLink(item: inviteMessage()) {
                        Label("Invite a friend", systemImage: "person.badge.plus")
                    }
                }

                Section {
                    LabeledContent {
                        Text(versionText())
                    } label: {
                        Label("Version", systemImage: "info.circle")
                    }
                    // A long press opens the diagnostic log, which is
                    // otherwise listed only in debug builds.
                    .onLongPressGesture {
                        showsDebugLog = true
                    }
                    if showsDebugLogRow() {
                        NavigationLink {
                            DebugLogView()
                        } label: {
                            Label("Debug log", systemImage: "ladybug")
                        }
                    }
                    NavigationLink {
                        LicensesView()
                    } label: {
                        Label("Licenses", systemImage: "doc.text")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        confirmsLogOut = true
                    } label: {
                        Label("Log out", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(isDeleting())
                    Button(role: .destructive) {
                        confirmsDelete = true
                    } label: {
                        Label("Delete account", systemImage: "trash")
                    }
                    .disabled(isDeleting())
                }
            }
            .accessibilityHidden(isDeleting())
            .overlay {
                if let deletionStep = deletionStep {
                    DeletionProgressView(step: deletionStep)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .disabled(isDeleting())
                }
            }
            // The deletion runs until it's done; the user waits for it here.
            .interactiveDismissDisabled(isDeleting())
            .confirmationDialog("Pick avatar image", isPresented: $choosesAvatarSource, titleVisibility: .visible) {
                Button("Camera") {
                    showsCamera = true
                }
                Button("Photos") {
                    showsPhotoPicker = true
                }
            }
            .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) {
                loadPickedPhoto()
            }
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker(onImage: { image in
                    showsCamera = false
                    cropItem = CropItem(image: image)
                }, onCancel: {
                    showsCamera = false
                })
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $cropItem) { item in
                AvatarCropView(image: item.image, onCancel: {
                    cropItem = nil
                }, onDone: { jpeg in
                    cropItem = nil
                    saveAvatar(jpeg)
                })
            }
            .confirmationDialog("Are you sure you want to log out?", isPresented: $confirmsLogOut, titleVisibility: .visible) {
                Button("Log out", role: .destructive) {
                    dismiss()
                    model.map.stop()
                    model.logOut()
                }
            }
            .confirmationDialog("Delete your account?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    deleteAccount()
                }
            } message: {
                Text("Your friends will stop seeing your location, and your account and its backup will be deleted from the Zood servers. This can't be undone.")
            }
            .alert("Error", isPresented: errorShown()) {
                Button("OK", role: .cancel) {
                }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func profileRow(_ account: Account) -> some View {
        return Button {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                choosesAvatarSource = true
            } else {
                showsPhotoPicker = true
            }
        } label: {
            HStack(spacing: 16) {
                AvatarView(username: account.username, photo: model.avatarStore.loadMine(), diameter: 64)
                    .id(avatarVersion)
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.username)
                        .font(Theme.headline5)
                        .foregroundStyle(Color.textBody)
                    Text("Tap to change avatar")
                        .font(.subheadline)
                        .foregroundStyle(Color.textTertiary)
                }
            }
            .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func loadPickedPhoto() {
        guard let item = photoItem else {
            return
        }
        Task {
            do {
                if let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    cropItem = CropItem(image: image)
                }
            } catch {
                errorMessage = String(localized: "The photo couldn't be loaded.")
            }
            photoItem = nil
        }
    }

    private func saveAvatar(_ jpeg: Data) {
        do {
            let saved = try model.avatarManager.setMyAvatar(jpeg)
            if !saved {
                errorMessage = String(localized: "The avatar couldn't be saved.")
            }
            avatarVersion += 1
        } catch {
            errorMessage = String(localized: "The avatar couldn't be saved.")
        }
    }

    private func deleteAccount() {
        deletionStep = AccountDeletionStep.revokingSharing
        Task {
            do {
                try await model.deleteAccount(onStep: { step in
                    deletionStep = step
                })
                // Signing out replaced the map, and this sheet with it.
                dismiss()
            } catch AccountDeletionError.sessionExpired {
                // The app signed out, and the welcome screen explains why.
            } catch AccountDeletionError.refused(let message) {
                errorMessage = String(localized: "The Zood servers wouldn't delete the account: \(message)")
            } catch {
                errorMessage = String(localized: "The account couldn't be deleted.")
            }
            deletionStep = nil
        }
    }

    private func isDeleting() -> Bool {
        if deletionStep == nil {
            return false
        }
        return true
    }

    // MARK: - Bindings and text

    private func themeBinding() -> Binding<Theme.Choice> {
        return Binding(get: {
            return model.theme
        }, set: { choice in
            model.setTheme(choice)
        })
    }

    /// A CropItem wraps the image being cropped, for fullScreenCover.
    struct CropItem: Identifiable {
        var id = UUID()
        var image: UIImage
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

    private func showsDebugLogRow() -> Bool {
        #if DEBUG
        return true
        #else
        return showsDebugLog
        #endif
    }

    private func versionText() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(version) (\(build))"
    }
}

/// LicensesView lists the open source software in the app.
struct LicensesView: View {
    private let libraries = [
        ("libsodium", "libsodium"),
        ("MapLibre Native", "maplibre"),
        ("Montserrat", "montserrat"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(libraries, id: \.1) { library in
                    NavigationLink(library.0) {
                        LicenseTextView(title: library.0, fileName: library.1)
                    }
                }
            } footer: {
                Text("Zood wouldn't be possible without open source libraries. Tap any of the libraries above to view their license.")
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// LicenseTextView shows a license file from the app bundle.
struct LicenseTextView: View {
    var title: String
    var fileName: String

    var body: some View {
        ScrollView {
            Text(licenseText())
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Color.textBody)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .textSelection(.enabled)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func licenseText() -> String {
        guard let url = Bundle.main.url(forResource: fileName, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            // The files are part of the app; a missing one shows nothing.
            return ""
        }
        return text
    }
}

/// DebugLogView shows the diagnostic log (DebugLog) and lets the user share
/// or clear it.
struct DebugLogView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Color.textBody)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .textSelection(.enabled)
        }
        .navigationTitle("Debug log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: text)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Clear", role: .destructive) {
                    DebugLog.clear()
                    text = ""
                }
            }
        }
        .onAppear {
            text = DebugLog.read()
        }
    }
}

/// DeletionProgressView covers Settings while the account is being deleted,
/// saying what the deletion is doing or waiting for.
struct DeletionProgressView: View {
    var step: AccountDeletionStep

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Text("Deleting your account…")
                    .font(Theme.headline6)
                    .foregroundStyle(Color.textPrimary)
                ProgressView()
                    .tint(Color.zoodBlue)
                Text(stepText())
                    .font(.footnote)
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(Color.surfaceHigh, in: RoundedRectangle(cornerRadius: 12))
            .padding(32)
            .accessibilityElement(children: .combine)
        }
    }

    private func stepText() -> String {
        switch step {
        case .revokingSharing:
            return String(localized: "Telling your friends that you've stopped sharing your location")
        case .deleting:
            return String(localized: "Deleting your account and its backup from the Zood servers")
        case .waitingForConnection:
            return String(localized: "Waiting for an internet connection…")
        case .waitingForServer:
            return String(localized: "The Zood servers aren't responding. Trying again…")
        }
    }
}
