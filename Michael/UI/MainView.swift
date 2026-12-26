import SwiftUI

/// MainView is the map screen. It shows the map with friends and the user's
/// own position, banners for problems, the settings and my-location buttons,
/// the info panel for the selected friend, and the friends bar.
struct MainView: View {
    var model: AppModel

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSettings = false
    @State private var showsAddFriend = false
    @State private var safetyNumberFriend: FriendItem?
    @State private var friendToRemove: FriendItem?
    @State private var errorMessage: String?
    @State private var showsAlwaysRationale = false
    @State private var showsBackgroundHelp = false
    @State private var sheetPosition = SheetPosition.hidden
    @State private var toast: String?
    /// IsWide is true while the screen is wider than it is tall, which
    /// happens on iPhone Duo's inner display.
    @State private var isWide = false

    private let friendsBarHeight: CGFloat = 64

    private let myDot = myLocationDot()
    @State private var markerImages = MarkerImages()

    var body: some View {
        let map = model.map
        ZStack(alignment: .bottom) {
            ZoodMapView(markers: markers(),
                        cameraCommand: map.cameraCommand,
                        initialCamera: map.savedCamera(),
                        onMarkerTap: { id in
                            markerTapped(id)
                        },
                        onMapTap: {
                            withAnimation(.easeIn(duration: 0.12)) {
                                map.mapTapped()
                            }
                        },
                        onUserGesture: {
                            map.userMovedMap()
                        },
                        onCameraIdle: { camera in
                            map.saveCamera(camera)
                        })
                .ignoresSafeArea()

            VStack(spacing: 0) {
                banners()
                HStack {
                    Spacer()
                    VStack(spacing: 12) {
                        mapButton(systemName: "gearshape", label: "Settings") {
                            showsSettings = true
                        }
                        mapButton(systemName: myLocationSymbol(), label: "My location") {
                            withAnimation(.easeIn(duration: 0.12)) {
                                map.centerOnMe()
                            }
                        }
                    }
                    .padding(16)
                }
                Spacer()
            }

            // The timed-share button and the info panel sit above the friends
            // bar, lifted above the peek strip while a timed share runs. They
            // are under the sheet, which covers them when expanded.
            VStack(spacing: 0) {
                Spacer()
                if let selected = map.selectedFriendID, let item = map.friend(id: selected) {
                    infoPanel(item)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: cardWidth())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8 + peekLift())
                        .transition(panelTransition())
                } else {
                    HStack {
                        Spacer()
                        timedShareButton()
                    }
                    .padding(16)
                    .padding(.bottom, buttonLift())
                    .transition(.opacity)
                }
            }
            .padding(.bottom, friendsBarHeight)
            .animation(.easeInOut(duration: 0.3), value: model.timedShare.isRunning)
            .accessibilityHidden(sheetPosition == .expanded)

            VStack(spacing: 0) {
                Spacer()
                TimedShareSheet(timedShare: model.timedShare,
                                link: timedShareLink(),
                                position: sheetPosition,
                                onPositionChange: { position in
                                    sheetPosition = position
                                },
                                onSetRunning: { isOn in
                                    setTimedShare(isOn)
                                },
                                onCopyLink: {
                                    copyLink()
                                })
                    .frame(maxWidth: cardWidth())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, friendsBarHeight)
            // Like the friends bar, the sheet reaches the screen's edges,
            // including the strip that iPhone Duo's status bar takes down
            // the right side.
            .ignoresSafeArea(edges: .horizontal)
            .allowsHitTesting(sheetPosition != .hidden)
            .accessibilityHidden(sheetPosition == .hidden)

            VStack(spacing: 0) {
                Spacer()
                FriendsBar(friends: map.friends,
                           selectedFriendID: map.selectedFriendID,
                           onSelect: { id in
                               select(id)
                           },
                           onAddFriend: {
                               showsAddFriend = true
                           })
            }

            if let toast = toast {
                Text(toast)
                    .font(.subheadline)
                    .foregroundStyle(Color.textPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, friendsBarHeight + 24)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width > proxy.size.height
        } action: { wide in
            isWide = wide
        }
        .onAppear {
            // iOS builds the screens even when it launches the app in the
            // background, and the map runs only while the app is on screen.
            if scenePhase == .active {
                map.start()
            }
            matchSheetToShare()
        }
        .onChange(of: model.timedShare.isRunning) {
            withAnimation(.easeInOut(duration: 0.3)) {
                matchSheetToShare()
            }
        }
        .onChange(of: map.needsAlwaysPermission) {
            if map.needsAlwaysPermission && !map.hasAskedForAlways {
                showsAlwaysRationale = true
            }
        }
        .alert("Permission request", isPresented: $showsAlwaysRationale) {
            Button("OK") {
                map.requestAlwaysPermission()
            }
        } message: {
            Text("In order to periodically share your location with your friends (only), Zood needs permission to access your location while in the background.")
        }
        .alert("Background permission", isPresented: $showsBackgroundHelp) {
            Button("Settings") {
                openSettings()
            }
            Button("Cancel", role: .cancel) {
            }
        } message: {
            Text("Zood needs permission to access your location while in the background in order to share it with your friends (only). In Settings, set Location to Always.")
        }
        .onDisappear {
            map.stop()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                map.start()
            } else if scenePhase == .background {
                map.stop()
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView(model: model)
        }
        .sheet(isPresented: $showsAddFriend) {
            AddFriendView(model: model)
        }
        .sheet(item: $safetyNumberFriend) { item in
            SafetyNumberView(model: model, friend: item.friend)
        }
        .confirmationDialog("Remove friend?", isPresented: removeDialogShown(), titleVisibility: .visible, presenting: friendToRemove) { item in
            Button("Remove", role: .destructive) {
                remove(item)
            }
        } message: { item in
            Text("You will not be able to see their location, and they won't be able to see yours. If you want to temporarily prevent them from seeing your location, simply toggle the sharing switch instead.")
        }
        .alert("Unexpected error", isPresented: errorShown()) {
            Button("OK", role: .cancel) {
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Markers

    private func markers() -> [MapMarker] {
        let map = model.map
        var result: [MapMarker] = []
        if let location = map.myLocation {
            result.append(MapMarker(id: "me", latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                                    accuracyMeters: location.horizontalAccuracy, showsAccuracy: true, accuracyOpacity: 0.5,
                                    imageName: "me", image: myDot))
        }
        for item in map.friends {
            guard item.friend.receivingBoxID != nil, let location = item.location else {
                continue
            }
            let username = item.friend.user.username
            var imageName = "friend-" + username
            if let avatar = item.avatar {
                imageName += "-" + String(avatar.count)
            }
            let image = markerImages.image(named: imageName, draw: {
                return markerImage(username: username, photo: item.avatar)
            })
            result.append(MapMarker(id: String(item.id), latitude: location.latitude, longitude: location.longitude,
                                    accuracyMeters: location.accuracy ?? 0, showsAccuracy: item.id == map.selectedFriendID,
                                    accuracyOpacity: 0.19, imageName: imageName, image: image))
        }
        return result
    }

    private func markerTapped(_ id: String) {
        if id == "me" {
            withAnimation(.easeIn(duration: 0.12)) {
                model.map.deselectFriend()
            }
            return
        }
        if let friendID = Int64(id) {
            select(friendID)
        }
    }

    /// Select shows a friend in the info panel. The panel slides in with a
    /// quick, slightly bouncy spring; switching from one friend to another
    /// updates the panel in place.
    private func select(_ friendID: Int64) {
        var animation = Animation.spring(response: 0.22, dampingFraction: 0.62)
        if reduceMotion {
            animation = Animation.easeInOut(duration: 0.2)
        }
        withAnimation(animation) {
            model.map.selectFriend(id: friendID)
        }
        // Selecting a friend closes the timed-share sheet.
        if sheetPosition == .expanded {
            withAnimation(.easeInOut(duration: 0.3)) {
                closeSheet()
            }
        }
    }

    /// PanelTransition slides the info panel in from the left, or fades it
    /// when Reduce Motion is on.
    private func panelTransition() -> AnyTransition {
        if reduceMotion {
            return AnyTransition.opacity
        }
        return AnyTransition.move(edge: .leading)
    }

    // MARK: - Timed share

    /// CardWidth returns how wide the info panel and the timed-share sheet
    /// grow. They span the screen, except when it is wider than it is tall
    /// (iPhone Duo unfolded in landscape). Then they keep to an iPhone's
    /// width at the left, as Apple Maps' cards do.
    private func cardWidth() -> CGFloat {
        if isWide {
            return Theme.contentWidth
        }
        return .infinity
    }

    /// PeekLift returns how far the info panel and timed-share button move
    /// up to clear the sheet's peek strip.
    private func peekLift() -> CGFloat {
        if model.timedShare.isRunning {
            return TimedShareSheet.peekHeight
        }
        return 0
    }

    /// ButtonLift returns how far the timed-share button rises above its
    /// place. It clears the peek strip while a share runs, except when the
    /// screen is wider than it is tall, because the strip is then at the
    /// left, away from the button.
    private func buttonLift() -> CGFloat {
        if isWide {
            return 0
        }
        return peekLift()
    }

    /// MatchSheetToShare shows the peek strip while a timed share runs and
    /// hides it when the share ends, leaving an open sheet open. It runs when
    /// the map appears, for a share restored at launch, and whenever a share
    /// starts or ends.
    private func matchSheetToShare() {
        if model.timedShare.isRunning && sheetPosition == .hidden {
            sheetPosition = .peek
        } else if !model.timedShare.isRunning && sheetPosition == .peek {
            sheetPosition = .hidden
        }
    }

    private func closeSheet() {
        if model.timedShare.isRunning {
            sheetPosition = .peek
        } else {
            sheetPosition = .hidden
        }
    }

    @ViewBuilder
    private func timedShareButton() -> some View {
        let icon = Image(.timedSharePin)
            .renderingMode(.template)
            .resizable()
            .frame(width: 24, height: 24)
            .frame(width: 48, height: 48)
        let open = {
            withAnimation(.easeInOut(duration: 0.3)) {
                sheetPosition = .expanded
            }
        }
        if model.timedShare.isRunning {
            Button(action: open) {
                icon.foregroundStyle(Color.white)
            }
            .buttonStyle(.glassProminent)
            .tint(Color.zoodBlueDark)
            .accessibilityLabel(Text("Timed share"))
        } else {
            Button(action: open) {
                icon.foregroundStyle(Color.zoodBlue)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(Text("Timed share"))
        }
    }

    private func timedShareLink() -> String? {
        guard let account = model.account else {
            return nil
        }
        return model.timedShare.link(account: account)
    }

    private func setTimedShare(_ isOn: Bool) {
        if !isOn {
            model.timedShare.stop()
            withAnimation(.easeInOut(duration: 0.3)) {
                sheetPosition = .hidden
            }
            return
        }
        let status = model.map.authorizationStatus
        if status != .authorizedWhenInUse && status != .authorizedAlways {
            showToast(String(localized: "Location permission needed"))
            return
        }
        do {
            try model.timedShare.start()
        } catch {
            errorMessage = String(localized: "The timed share couldn't be started.")
        }
    }

    private func copyLink() {
        guard let link = timedShareLink() else {
            return
        }
        UIPasteboard.general.string = link
        showToast(String(localized: "Link copied to clipboard"))
    }

    private func showToast(_ message: String) {
        withAnimation {
            toast = message
        }
        AccessibilityNotification.Announcement(message).post()
        Task {
            // Task.sleep fails only if the task is cancelled, and this task
            // never is; the toast hides either way.
            try? await Task.sleep(for: .seconds(2))
            withAnimation {
                if toast == message {
                    toast = nil
                }
            }
        }
    }

    // MARK: - Parts

    private func infoPanel(_ item: FriendItem) -> some View {
        let map = model.map
        return InfoPanel(item: item,
                         statusAt: { now in
                             return map.updateStatus(friendID: item.id, now: now)
                         },
                         onRefresh: {
                             map.requestLocation(friendID: item.id)
                         },
                         onSetSharing: { isOn in
                             do {
                                 try map.setSharing(isOn, with: item)
                             } catch {
                                 errorMessage = String(localized: "Error changing sharing. Try again.")
                             }
                         },
                         onSendLocation: {
                             sendLocation(item)
                         },
                         onSafetyNumber: {
                             safetyNumberFriend = item
                         },
                         onRemove: {
                             friendToRemove = item
                         })
    }

    private func banners() -> some View {
        let map = model.map
        return VStack(spacing: 0) {
            if !map.isConnected {
                Banner(message: "Unable to connect to Zood servers")
            }
            if map.locationDenied {
                Banner(message: "Location permission needed", actionTitle: "Fix") {
                    openSettings()
                }
            } else if map.needsAlwaysPermission && map.hasAskedForAlways {
                Banner(message: "Background location permission needed", actionTitle: "Fix") {
                    showsBackgroundHelp = true
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: map.isConnected)
        .animation(.easeInOut(duration: 0.3), value: map.authorizationStatus)
    }

    private func mapButton(systemName: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(Text(label))
    }

    private func myLocationSymbol() -> String {
        if model.map.followTarget == .me {
            return "location.fill"
        }
        return "location"
    }

    // MARK: - Actions

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    /// SendLocation opens Apple Maps at the friend's location.
    private func sendLocation(_ item: FriendItem) {
        guard let location = item.location else {
            return
        }
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", location.latitude, location.longitude)),
            URLQueryItem(name: "q", value: item.friend.user.username),
        ]
        if let url = components?.url {
            openURL(url)
        }
    }

    private func remove(_ item: FriendItem) {
        do {
            withAnimation(.easeIn(duration: 0.12)) {
                model.map.deselectFriend()
            }
            try model.map.removeFriend(item)
        } catch {
            errorMessage = String(localized: "The friend couldn't be removed. Try again.")
        }
    }

    private func removeDialogShown() -> Binding<Bool> {
        return Binding(get: {
            return friendToRemove != nil
        }, set: { shown in
            if !shown {
                friendToRemove = nil
            }
        })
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

/// Banner is a warning across the top of the map. It is a red strip with a
/// message and an optional button.
struct Banner: View {
    var message: LocalizedStringKey
    var actionTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(message)
                .foregroundStyle(Color.white)
            Spacer()
            if let actionTitle = actionTitle, let action = action {
                Button(actionTitle, action: action)
                    .font(Theme.button)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.zoodRed)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// MarkerImages keeps the marker images already drawn, by name, so a map
/// update reuses them instead of drawing them again.
final class MarkerImages {
    private var images: [String: UIImage] = [:]

    func image(named name: String, draw: () -> UIImage) -> UIImage {
        if let image = images[name] {
            return image
        }
        let image = draw()
        images[name] = image
        return image
    }
}
