import SwiftUI

/// A WelcomeMode is one of the three states of the welcome screen.
enum WelcomeMode {
    case main
    case signIn
    case register
}

/// WelcomeView is the first screen. It has a welcome with Register and
/// Sign In buttons, and the sign-in and registration forms.
///
/// The three states share one screen. Moving between them slides the
/// leaving elements out and the arriving ones in, one after another, while
/// the logo moves to its new place.
struct WelcomeView: View {
    var model: AppModel

    @State private var mode = WelcomeMode.main
    @State private var previousMode = WelcomeMode.main
    @State private var hasAppeared = false

    @State private var username = ""
    @State private var password = ""
    @State private var passwordConfirmation = ""
    @State private var email = ""
    @State private var showsPassword = false
    @State private var usernameError: String?
    @State private var passwordError: String?
    @State private var passwordConfirmationError: String?
    @State private var emailError: String?

    @State private var isWorking = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showsAlert = false

    /// FocusedField is the focused username or email field.
    @FocusState private var focusedField: WelcomeField?
    /// PasswordFocus is the focused password field. The password fields are
    /// UIKit fields (PasswordTextField), which @FocusState can't drive.
    @State private var passwordFocus: WelcomeField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var signInFormHeight: CGFloat = 0
    @State private var registerFormHeight: CGFloat = 0
    /// RestingHeight is the screen's height without the keyboard, which the
    /// layout is based on.
    @State private var restingHeight: CGFloat = 0

    /// The logo's size, and the distance from its center to the top of the
    /// title under it.
    private let logoSize: CGFloat = 72
    private let titleOffset: CGFloat = 72

    /// The back button's size and its distance from the top of the safe
    /// area.
    private let backButtonSize: CGFloat = 44
    private let backButtonTop: CGFloat = 8

    /// ContentID identifies the top of the scrolling screen.
    private let contentID = "content"

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            // Sections that aren't shown wait beside the screen, moved by the
            // content's width plus the safe areas at its sides, so they don't
            // show in a side safe area.
            let distance = width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
            let layoutHeight = layoutHeight(visibleHeight: height)
            ZStack(alignment: .top) {
                Color.background
                    .ignoresSafeArea()

                ScrollViewReader { proxy in
                    ScrollView {
                        ZStack(alignment: .top) {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    // A tap outside the fields puts the
                                    // keyboard away.
                                    endEditing()
                                }
                                .id(contentID)
                            logo(width: width, height: layoutHeight)
                            mainSection(width: width, height: layoutHeight, distance: distance)
                            if includesForm(.signIn) {
                                signInForm(width: width, height: layoutHeight, distance: distance)
                            }
                            if includesForm(.register) {
                                registerForm(width: width, height: layoutHeight, distance: distance)
                            }
                        }
                        .frame(width: width, height: contentHeight(layoutHeight: layoutHeight))
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // Scrolling keeps the keyboard, so the form can be
                    // scrolled while typing.
                    .scrollDismissesKeyboard(.never)
                    .onChange(of: focusedField) {
                        scrollToFocusedField(proxy)
                    }
                    .onChange(of: passwordFocus) {
                        scrollToFocusedField(proxy)
                    }
                    // A field gets focus before the keyboard is up, so it's
                    // centered again once the keyboard has changed the room.
                    .onChange(of: height) {
                        scrollToFocusedField(proxy)
                    }
                    .onChange(of: mode) {
                        withAnimation {
                            proxy.scrollTo(contentID, anchor: .top)
                        }
                    }
                }
                footer(height: height)
                backButton()
            }
            .opacity(launchOpacity())
        }
        .background {
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    restingHeight = newHeight
                }
        }
        // VoiceOver's two-finger scrub goes back, like the back button.
        .accessibilityAction(.escape) {
            if mode != .main {
                show(.main)
            }
        }
        .overlay {
            if isWorking {
                AuthenticationProgressView()
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .alert(alertTitle, isPresented: $showsAlert) {
            Button("OK", role: .cancel) {
            }
        } message: {
            Text(alertMessage)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.5)) {
                hasAppeared = true
            }
        }
    }

    // MARK: - Layout

    /// LogoCenterY returns the logo's vertical center when section is shown,
    /// on a screen of the given height.
    ///
    /// The logo stays about a third of the way down for the welcome and
    /// sign-in, and sits 68 points higher for registration, whose form is
    /// longer.
    private func logoCenterY(for section: WelcomeMode, height: CGFloat) -> CGFloat {
        var center = height * 0.33
        if section == .register {
            center -= 68
        }
        return center
    }

    /// LayoutHeight returns the height the screen is laid out for, which is
    /// the room without the keyboard. The keyboard doesn't move the layout;
    /// it makes the visible room smaller, and the screen scrolls in what's
    /// left.
    private func layoutHeight(visibleHeight: CGFloat) -> CGFloat {
        if restingHeight > visibleHeight {
            return restingHeight
        }
        return visibleHeight
    }

    /// ContentHeight returns the height of the scrolling screen, which is as
    /// tall as the screen without the keyboard, or taller when the shown form
    /// reaches below it, as it can with large text.
    private func contentHeight(layoutHeight: CGFloat) -> CGFloat {
        var formHeight: CGFloat = 0
        if mode == .signIn {
            formHeight = signInFormHeight
        } else if mode == .register {
            formHeight = registerFormHeight
        }
        let formBottom = logoCenterY(for: mode, height: layoutHeight) + titleOffset + formHeight + 12
        if formBottom > layoutHeight {
            return formBottom
        }
        return layoutHeight
    }

    // MARK: - Sections

    /// IncludesForm reports whether the form for section is in the view
    /// hierarchy. While one form is shown, the other is left out, because
    /// Password AutoFill treats a screen as a sign-in or a registration based
    /// on all of its text fields, including those off screen. The welcome
    /// keeps both, off screen, so either can slide in.
    private func includesForm(_ section: WelcomeMode) -> Bool {
        if mode == .main || mode == section {
            return true
        }
        return false
    }

    private func logo(width: CGFloat, height: CGFloat) -> some View {
        return Image(.locationLogo)
            .resizable()
            .frame(width: logoSize, height: logoSize)
            .accessibilityHidden(true)
            .position(x: width / 2, y: logoCenterY(for: mode, height: height))
            .animation(animation(delay: returnDelay()), value: mode)
    }

    private func mainSection(width: CGFloat, height: CGFloat, distance: CGFloat) -> some View {
        return VStack(spacing: 0) {
            Text("Welcome to Zood Location")
                .font(Theme.headline5)
                .foregroundStyle(Color.textPrimary)
            Spacer()
                .frame(height: 12)
            Text("Sign in or register a new account to get started.")
                .font(.subheadline)
                .foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
            Spacer()
                .frame(height: 76)
            Button("Register") {
                show(.register)
            }
            .buttonStyle(ZoodButtonStyle())
            .accessibilityIdentifier("welcome.register")
            Spacer()
                .frame(height: 20)
            Button("Sign in") {
                show(.signIn)
            }
            .buttonStyle(ZoodTextButtonStyle())
            .accessibilityIdentifier("welcome.signIn")
            if model.sessionExpired {
                Text("Your session expired. Sign in again to keep sharing your location.")
                    .font(.footnote)
                    .foregroundStyle(Color.zoodRed)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
            }
            if model.accountDeleted {
                Text("Your account has been deleted.")
                    .font(.footnote)
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: Theme.contentWidth)
        .padding(.horizontal, 24)
        .padding(.top, logoCenterY(for: .main, height: height) + titleOffset)
        .frame(width: width, height: height, alignment: .top)
        .offset(x: offset(for: .main, distance: distance))
        .opacity(sectionOpacity(.main))
        .animation(animation(delay: delay(section: .main, index: 0)), value: mode)
        .accessibilityHidden(mode != .main)
        .allowsHitTesting(mode == .main)
    }

    private func signInForm(width: CGFloat, height: CGFloat, distance: CGFloat) -> some View {
        return VStack(spacing: 0) {
            slide(.signIn, index: 0, distance: distance) {
                Text("Sign in")
                    .font(Theme.headline5)
                    .foregroundStyle(Color.textPrimary)
            }
            Spacer()
                .frame(height: 12)
            slide(.signIn, index: 1, distance: distance) {
                Text("Welcome back! We missed you.")
                    .font(.subheadline)
                    .foregroundStyle(Color.textSecondary)
            }
            Spacer()
                .frame(height: 22)
            slide(.signIn, index: 2, distance: distance) {
                usernameField(submitLabel: .next)
                    .accessibilityIdentifier("signIn.username")
            }
            Spacer()
                .frame(height: 22)
            slide(.signIn, index: 3, distance: distance) {
                passwordField(returnKey: .go, identifier: "signIn.password")
            }
            Spacer()
                .frame(height: 39)
            slide(.signIn, index: 4, distance: distance) {
                HStack {
                    Spacer()
                    Button("Sign in") {
                        signIn()
                    }
                    .buttonStyle(ZoodButtonStyle())
                    .accessibilityIdentifier("signIn.submit")
                }
            }
        }
        .frame(maxWidth: Theme.contentWidth)
        .padding(.horizontal, 24)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            signInFormHeight = newHeight
        }
        .padding(.top, logoCenterY(for: .signIn, height: height) + titleOffset)
        .frame(width: width)
    }

    private func registerForm(width: CGFloat, height: CGFloat, distance: CGFloat) -> some View {
        return VStack(spacing: 0) {
            slide(.register, index: 0, distance: distance) {
                Text("Register")
                    .font(Theme.headline5)
                    .foregroundStyle(Color.textPrimary)
            }
            Spacer()
                .frame(height: 14)
            slide(.register, index: 1, distance: distance) {
                Text("Your account information is encrypted on your phone and backed up to our servers. Your information won't (and can't) be sold to anybody.")
                    .font(.subheadline)
                    .foregroundStyle(Color.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
                .frame(height: 38)
            slide(.register, index: 2, distance: distance) {
                usernameField(submitLabel: .next)
                    .accessibilityIdentifier("register.username")
            }
            Spacer()
                .frame(height: 22)
            slide(.register, index: 3, distance: distance) {
                passwordField(returnKey: .next, identifier: "register.password")
            }
            Spacer()
                .frame(height: 22)
            // The password is asked twice, because a mistyped password
            // would keep the user from signing in again later.
            slide(.register, index: 4, distance: distance) {
                ZoodPasswordField(placeholder: String(localized: "Confirm password"), text: $passwordConfirmation,
                                  error: passwordConfirmationError, showsText: $showsPassword, contentType: .newPassword,
                                  returnKey: .next, isFocused: passwordFocusBinding(.passwordConfirmation),
                                  identifier: "register.passwordConfirmation") {
                    passwordFocus = nil
                    focusedField = .email
                }
                .onChange(of: passwordConfirmation) {
                    passwordConfirmationError = nil
                }
                .id(WelcomeField.passwordConfirmation)
            }
            Spacer()
                .frame(height: 22)
            slide(.register, index: 5, distance: distance) {
                ZoodTextField(title: "Email (optional)", text: $email, error: emailError)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .email)
                    .submitLabel(.go)
                    .onSubmit {
                        registerAccount()
                    }
                    .id(WelcomeField.email)
            }
            Spacer()
                .frame(height: 39)
            slide(.register, index: 6, distance: distance) {
                HStack {
                    Spacer()
                    Button("Register") {
                        registerAccount()
                    }
                    .buttonStyle(ZoodButtonStyle())
                    .accessibilityIdentifier("register.submit")
                }
            }
        }
        .frame(maxWidth: Theme.contentWidth)
        .padding(.horizontal, 24)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            registerFormHeight = newHeight
        }
        .padding(.top, logoCenterY(for: .register, height: height) + titleOffset)
        .frame(width: width)
    }

    /// ScrollToFocusedField scrolls the focused field to the middle of the
    /// room above the keyboard, as far as the screen's ends allow.
    private func scrollToFocusedField(_ proxy: ScrollViewProxy) {
        var field = focusedField
        if field == nil {
            field = passwordFocus
        }
        guard let field = field else {
            return
        }
        withAnimation {
            proxy.scrollTo(field, anchor: .center)
        }
    }

    /// BackButton returns from a form to the welcome.
    private func backButton() -> some View {
        var visible = false
        if mode != .main {
            visible = true
        }
        return HStack {
            if visible {
                Button {
                    show(.main)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: backButtonSize, height: backButtonSize)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(Text("Back"))
                .accessibilityIdentifier("welcome.back")
                .transition(.opacity)
            }
            Spacer()
        }
        .padding(.leading, 16)
        .padding(.top, backButtonTop)
        .animation(.easeInOut(duration: 0.25), value: visible)
    }

    private func footer(height: CGFloat) -> some View {
        var drop: CGFloat = 0
        var footerOpacity = 1.0
        if mode != .main {
            if reduceMotion {
                footerOpacity = 0
            } else {
                drop = 1000
            }
        }
        return VStack(spacing: 6) {
            Image(.zoodWordmark)
                .resizable()
                .scaledToFit()
                .frame(width: 67, height: 32.5)
                .accessibilityLabel(Text(verbatim: "Zood"))
            Text("Built with ❤️ in Thousand Oaks")
                .font(.caption2)
                .foregroundStyle(Color.textTertiary)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 12)
        .offset(y: drop)
        .opacity(footerOpacity)
        .animation(animation(delay: returnDelay()), value: mode)
        .ignoresSafeArea(.keyboard)
    }

    // MARK: - Fields

    private func usernameField(submitLabel: SubmitLabel) -> some View {
        return ZoodTextField(title: "Username", text: $username, error: usernameError)
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focusedField, equals: .username)
            .submitLabel(submitLabel)
            .onSubmit {
                passwordFocus = .password
            }
            .onChange(of: username) {
                usernameError = nil
            }
            .id(WelcomeField.username)
    }

    private func passwordField(returnKey: UIReturnKeyType, identifier: String) -> some View {
        return ZoodPasswordField(placeholder: String(localized: "Password"), text: $password, error: passwordError,
                                 showsText: $showsPassword, contentType: passwordContentType(), returnKey: returnKey,
                                 isFocused: passwordFocusBinding(.password), identifier: identifier) {
            if mode == .signIn {
                signIn()
            } else {
                passwordFocus = .passwordConfirmation
            }
        }
        .onChange(of: password) {
            passwordError = nil
            passwordConfirmationError = nil
        }
        .id(WelcomeField.password)
    }

    /// PasswordFocusBinding reports and sets whether the password field for
    /// field has the keyboard.
    private func passwordFocusBinding(_ field: WelcomeField) -> Binding<Bool> {
        return Binding(get: {
            return passwordFocus == field
        }, set: { focused in
            if focused {
                passwordFocus = field
            } else if passwordFocus == field {
                passwordFocus = nil
            }
        })
    }

    /// EndEditing puts the keyboard away, from whichever field has it.
    private func endEditing() {
        focusedField = nil
        passwordFocus = nil
    }

    private func passwordContentType() -> UITextContentType {
        if mode == .register {
            return .newPassword
        }
        return .password
    }

    // MARK: - Transitions

    /// LaunchOpacity fades the screen in when it first appears.
    private func launchOpacity() -> Double {
        if hasAppeared {
            return 1
        }
        return 0
    }

    private func show(_ newMode: WelcomeMode) {
        endEditing()
        previousMode = mode
        mode = newMode
        if newMode != .main {
            // A form left less than a second ago hasn't been cleared yet.
            clearFields()
        } else {
            // The fields are cleared once the form has slid away, so they
            // don't empty while still on screen.
            Task {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                if mode == .main {
                    clearFields()
                }
            }
        }
    }

    /// Slide wraps one element of a form so it slides in and out on its own
    /// schedule.
    private func slide<Content: View>(_ section: WelcomeMode, index: Int, distance: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        return content()
            .offset(x: offset(for: section, distance: distance))
            .opacity(sectionOpacity(section))
            .animation(animation(delay: delay(section: section, index: index)), value: mode)
            .accessibilityHidden(section != mode)
            .allowsHitTesting(section == mode)
    }

    /// Offset returns where a section sits, which is on screen when it is the
    /// current mode, distance to the left for the welcome, and distance to
    /// the right for the forms.
    private func offset(for section: WelcomeMode, distance: CGFloat) -> CGFloat {
        // With Reduce Motion on, sections cross-fade in place instead.
        if section == mode || reduceMotion {
            return 0
        }
        if section == .main {
            return -distance
        }
        return distance
    }

    /// Delay returns when element index of section starts moving. Arriving
    /// form elements follow each other 100 ms apart, leaving ones go in the
    /// reverse order, and the welcome returns after the form has left.
    private func delay(section: WelcomeMode, index: Int) -> Double {
        if section == .main {
            return returnDelay()
        }
        let count = elementCount(section)
        if section == mode {
            // Arriving. Registration starts with its title right away;
            // sign-in waits 100 ms for the welcome to clear.
            if section == .register {
                return Double(index) * 0.1
            }
            return Double(index + 1) * 0.1
        }
        if section == previousMode {
            // Leaving. The last element (the button) goes first.
            return Double(count - 1 - index) * 0.1
        }
        return 0
    }

    private func returnDelay() -> Double {
        if mode == .main && previousMode != .main {
            return 0.5
        }
        return 0
    }

    private func elementCount(_ section: WelcomeMode) -> Int {
        if section == .register {
            return 7
        }
        return 5
    }

    /// SectionOpacity hides the sections that aren't shown when Reduce
    /// Motion is on, because they don't slide off screen.
    private func sectionOpacity(_ section: WelcomeMode) -> Double {
        if reduceMotion && section != mode {
            return 0
        }
        return 1
    }

    private func animation(delay: Double) -> Animation {
        if reduceMotion {
            return Animation.easeInOut(duration: 0.25)
        }
        // Returning from registration is quicker.
        var duration = 0.5
        if mode == .main && previousMode == .register {
            duration = 0.35
        }
        return Animation.easeInOut(duration: duration).delay(delay)
    }

    private func clearFields() {
        username = ""
        password = ""
        passwordConfirmation = ""
        email = ""
        usernameError = nil
        passwordError = nil
        passwordConfirmationError = nil
        emailError = nil
        showsPassword = false
    }

    // MARK: - Actions

    private func signIn() {
        let normalized = AuthenticationManager.normalizedUsername(username)
        var valid = true
        if normalized.isEmpty {
            usernameError = String(localized: "Username, please")
            valid = false
        }
        if password.isEmpty {
            passwordError = String(localized: "And your password?")
            valid = false
        }
        if !valid {
            return
        }

        endEditing()
        isWorking = true
        Task {
            do {
                try await model.logIn(username: normalized, password: password)
            } catch {
                showError(error)
            }
            isWorking = false
        }
    }

    private func registerAccount() {
        let normalized = AuthenticationManager.normalizedUsername(username)
        var valid = true
        if normalized.isEmpty {
            usernameError = String(localized: "Username missing")
            valid = false
        } else if normalized.count < 5 {
            usernameError = String(localized: "Too short")
            valid = false
        } else if normalized.count > Constants.maximumUsernameLength {
            usernameError = String(localized: "Too long")
            valid = false
        } else if !AuthenticationManager.isValidUsername(normalized) {
            usernameError = String(localized: "Invalid characters. Use a–z and 0–9")
            valid = false
        }
        if password.utf16.count < Constants.minimumPasswordLength {
            passwordError = String(localized: "Too short")
            valid = false
        }
        if passwordConfirmation != password {
            passwordConfirmationError = String(localized: "The passwords don't match")
            valid = false
        }
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEmail.isEmpty && !isValidEmail(trimmedEmail) {
            emailError = String(localized: "Invalid address")
            valid = false
        }
        if !valid {
            return
        }

        endEditing()
        isWorking = true
        Task {
            do {
                try await model.register(username: normalized, password: password, email: trimmedEmail)
            } catch {
                showError(error)
            }
            isWorking = false
        }
    }

    private func showError(_ error: Error) {
        DebugLog.write("welcome: \(error)")
        guard let authenticationError = error as? AuthenticationError else {
            showAlert(title: String(localized: "Unexpected error"),
                      message: String(localized: "There was an unexpected error while trying to complete the login."))
            return
        }
        switch authenticationError {
        case .userNotFound:
            usernameError = String(localized: "Unknown username")
        case .incorrectPassword:
            // The password didn't decrypt the account's key, which also
            // happens when the username belongs to someone else.
            passwordError = String(localized: "Incorrect username or password")
        case .usernameNotAvailable:
            usernameError = String(localized: "That username has already been taken.")
        case .network:
            showAlert(title: String(localized: "Network error"),
                      message: String(localized: "Zood Location couldn't reach the Zood servers. Check your internet connection and try again."))
        case .outdatedClient:
            showAlert(title: String(localized: "Update needed"),
                      message: String(localized: "Your account was saved by a newer version of Zood Location. Update the app, then sign in again."))
        case .unknownPasswordHashAlgorithm:
            showAlert(title: String(localized: "Login failed"),
                      message: String(localized: "The password hash algorithm on your account isn't one this version of Zood Location knows about. Make sure you have the latest version, then try again."))
        case .symmetricKeyDecryptionFailed:
            showAlert(title: String(localized: "Login failed"),
                      message: String(localized: "We couldn't log you in (unable to unwrap symmetric key)."))
        case .backupDecryptionFailed, .backupParsingFailed, .restoreFailed:
            showAlert(title: String(localized: "Login failed"),
                      message: String(localized: "An unknown error occurred while attempting to restore your profile."))
        case .invalidPasswordHashParameters, .server, .challengeFailed:
            showAlert(title: String(localized: "Login failed"),
                      message: String(localized: "There was an unexpected error while trying to complete the login."))
        }
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showsAlert = true
    }

    /// IsValidEmail reports whether email looks like an address. It checks
    /// for one @ with text before it, and a domain with a dot that isn't at
    /// either end.
    private func isValidEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count != 2 || parts[0].isEmpty {
            return false
        }
        let domain = parts[1]
        if domain.hasPrefix(".") || domain.hasSuffix(".") || !domain.contains(".") {
            return false
        }
        return !email.contains(" ")
    }
}

/// A WelcomeField is a text field of the welcome screen, for focus.
enum WelcomeField {
    case username
    case password
    case passwordConfirmation
    case email
}

/// ZoodTextField is a text field with a rounded border and an error message
/// under it.
struct ZoodTextField: View {
    var title: LocalizedStringKey
    @Binding var text: String
    var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(title, text: $text)
                .font(.callout)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .overlay {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(fieldBorderColor(error: error), lineWidth: 1)
                }

            if let error = error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.zoodRed)
            }
        }
    }
}

/// ZoodPasswordField is a password field in ZoodTextField's style, with a
/// button that shows the password.
struct ZoodPasswordField: View {
    var placeholder: String
    @Binding var text: String
    var error: String?
    @Binding var showsText: Bool
    var contentType: UITextContentType
    var returnKey: UIReturnKeyType
    @Binding var isFocused: Bool
    var identifier: String
    var onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PasswordTextField(placeholder: placeholder, text: $text, showsText: showsText,
                                  contentType: contentType, returnKey: returnKey, isFocused: $isFocused,
                                  identifier: identifier, onSubmit: onSubmit)
                Button {
                    showsText.toggle()
                } label: {
                    Image(systemName: eyeIconName())
                        .foregroundStyle(Color.textSecondary)
                }
                .accessibilityLabel(Text("Show password"))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(fieldBorderColor(error: error), lineWidth: 1)
            }

            if let error = error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.zoodRed)
            }
        }
    }

    private func eyeIconName() -> String {
        if showsText {
            return "eye.slash"
        }
        return "eye"
    }
}

/// FieldBorderColor returns the border of a welcome-screen field, which is
/// red while it shows an error.
func fieldBorderColor(error: String?) -> Color {
    if error != nil {
        return Color.zoodRed
    }
    return Color.outline
}

/// AuthenticationProgressView covers the screen while an account is being
/// created or signed in to.
struct AuthenticationProgressView: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Reticulating primes…")
                    .foregroundStyle(Color.textBody)
                ProgressView()
                    .tint(Color.zoodBlue)
            }
            .padding(24)
            .background(Color.surfaceHigh, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
