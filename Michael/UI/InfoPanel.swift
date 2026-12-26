import CoreLocation
import MapKit
import SwiftUI

/// InfoPanel is the card shown above the friends bar for the selected
/// friend. It shows the name, battery, age of the location, address, a
/// refresh button and the sharing switch.
struct InfoPanel: View {
    var item: FriendItem
    /// StatusAt returns the state of the location request at a time
    /// (milliseconds since 1970).
    var statusAt: (Int64) -> UpdateStatus
    var onRefresh: () -> Void
    var onSetSharing: (Bool) -> Void
    var onSendLocation: () -> Void
    var onSafetyNumber: () -> Void
    var onRemove: () -> Void

    @State private var address: String?

    var body: some View {
        // The time, the refresh button's text and the request state change
        // as time passes, so the panel redraws every 5 seconds.
        TimelineView(.periodic(from: Date(), by: 5)) { context in
            content(now: context.date)
        }
        .task(id: geocodeKey()) {
            address = nil
            if let location = item.location {
                let found = await ReverseGeocoder.shared.address(latitude: location.latitude, longitude: location.longitude)
                if !Task.isCancelled {
                    address = found
                }
            }
        }
    }

    private func content(now: Date) -> some View {
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        return VStack(alignment: .leading, spacing: 0) {
            statusBar(statusAt(nowMillis))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(shownName(item.friend.user.username))
                        .font(Theme.headline6)
                        .foregroundStyle(Color.textPrimary)
                    if isReceiving(), let location = item.location, let bearing = location.bearing {
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.textTertiary)
                            .rotationEffect(.degrees(bearing))
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    overflowMenu()
                }

                if isReceiving(), let location = item.location {
                    detailsRow(location, nowMillis: nowMillis)
                }

                Text(addressText())
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(2)

                HStack {
                    if isReceiving() {
                        refreshButton(nowMillis: nowMillis)
                    }
                    Spacer()
                    Toggle("Sharing", isOn: Binding(get: {
                        return item.friend.sendingBoxID != nil
                    }, set: { isOn in
                        onSetSharing(isOn)
                    }))
                    .font(.subheadline)
                    .foregroundStyle(Color.textSecondary)
                    .tint(Color.zoodBlue)
                    .fixedSize()
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .shadow(color: Color.black.opacity(0.15), radius: 4, y: 1)
    }

    // MARK: - Parts

    /// StatusBar is the line across the top of the panel that shows the
    /// state of a location request. It is empty when no request is pending.
    @ViewBuilder
    private func statusBar(_ status: UpdateStatus) -> some View {
        switch status {
        case .requested:
            RequestStatusBar(color: Color.zoodCanary)
        case .unresponsive:
            RequestStatusBar(color: Color.inactive)
        case .acknowledged:
            RequestStatusBar(color: Color.zoodBlue)
        case .denied:
            RequestStatusBar(color: Color.zoodRed)
        case .notRequested, .fulfilled:
            Color.clear
                .frame(height: 3)
        }
    }

    private func detailsRow(_ location: FriendLocation, nowMillis: Int64) -> some View {
        return HStack(spacing: 4) {
            if let level = location.batteryLevel, level >= 0 {
                Image(systemName: batterySymbol(level: level, charging: location.batteryCharging ?? false))
                    .font(.caption)
                    .foregroundStyle(Color.zoodGreen)
                Text("\(level)%")
                    .font(.caption)
                    .foregroundStyle(Color.zoodGreen)
                Text("•")
                    .font(.caption)
                    .foregroundStyle(Color.textTertiary)
            }
            if let symbol = movementSymbol(location.movement) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(Color.textTertiary)
            }
            Text(relativeTime(location.time, nowMillis: nowMillis))
                .font(.caption)
                .foregroundStyle(Color.textTertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private func refreshButton(nowMillis: Int64) -> some View {
        var title = String(localized: "Refresh")
        var enabled = true
        if let location = item.location {
            // A friend's app answers at most every 2 minutes, so the button
            // waits that long after a fix.
            let age = nowMillis - location.time
            if age < 120_000 {
                // "Wait 2 min" in the first minute, then "Wait 1 min".
                let minutes = 2 - Int(age / 60_000)
                title = String(localized: "Wait \(minutes) min")
                enabled = false
            }
        }
        return Button {
            onRefresh()
        } label: {
            Label(title, systemImage: "arrow.clockwise")
        }
        .buttonStyle(ZoodButtonStyle())
        .disabled(!enabled)
    }

    private func overflowMenu() -> some View {
        return Menu {
            Button {
                onSendLocation()
            } label: {
                Label("Send location…", systemImage: "map")
            }
            .disabled(item.location == nil)
            Button {
                onSafetyNumber()
            } label: {
                Label("View safety number", systemImage: "checkmark.shield")
            }
            Button(role: .destructive) {
                onRemove()
            } label: {
                Label("Remove friend", systemImage: "person.badge.minus")
            }
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 32, height: 32)
        }
        .accessibilityLabel(Text("More"))
    }

    // MARK: - Text

    private func isReceiving() -> Bool {
        return item.friend.receivingBoxID != nil
    }

    private func addressText() -> String {
        if !isReceiving() {
            return String(localized: "Not sharing with you")
        }
        guard let location = item.location else {
            return String(localized: "Waiting for location…")
        }
        if let address = address {
            return address
        }
        return String(format: "%.5f, %.5f", location.latitude, location.longitude)
    }

    private func geocodeKey() -> String {
        guard let location = item.location else {
            return ""
        }
        return String(format: "%.5f,%.5f", location.latitude, location.longitude)
    }
}

/// RequestStatusBar is an indeterminate progress line in one color. It is a
/// segment that sweeps across a faint track. With Reduce Motion on, it is a
/// solid line.
struct RequestStatusBar: View {
    var color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(color.opacity(0.35))
                if !reduceMotion {
                    Rectangle()
                        .fill(color)
                        .frame(width: width * 0.4)
                        .offset(x: -width * 0.4 + progress * width * 1.4)
                }
            }
        }
        .frame(height: 3)
        .clipped()
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                progress = 1
            }
        }
    }
}

/// RelativeTime returns "Now" for a time less than a minute ago, an
/// abbreviated phrase such as "5 min. ago" for a time within the last week,
/// and the date for anything older.
func relativeTime(_ timeMillis: Int64, nowMillis: Int64) -> String {
    let seconds = Double(nowMillis - timeMillis) / 1000
    if seconds < 60 {
        return String(localized: "Now")
    }
    if seconds < 7 * 24 * 3600 {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(fromTimeInterval: -seconds)
    }
    let date = Date(timeIntervalSince1970: Double(timeMillis) / 1000)
    return date.formatted(date: .abbreviated, time: .omitted)
}

/// BatterySymbol returns the SF Symbol for a battery level, rounding the
/// level to the nearest 25 percent.
func batterySymbol(level: Int, charging: Bool) -> String {
    if charging {
        return "battery.100percent.bolt"
    }
    if level >= 88 {
        return "battery.100percent"
    }
    if level >= 63 {
        return "battery.75percent"
    }
    if level >= 38 {
        return "battery.50percent"
    }
    if level >= 13 {
        return "battery.25percent"
    }
    return "battery.0percent"
}

/// MovementSymbol returns the SF Symbol for a movement type, or nil for a
/// type shown without an icon.
func movementSymbol(_ movement: String?) -> String? {
    guard let movement = movement, let type = MovementType(rawValue: movement) else {
        return nil
    }
    switch type {
    case .bicycle:
        return "bicycle"
    case .onFoot, .running, .walking:
        return "figure.walk"
    case .vehicle:
        return "car.fill"
    case .stationary, .tilting, .unknown:
        return nil
    }
}

/// ReverseGeocoder turns coordinates into a short address, caching results
/// so the same place isn't looked up twice. Apple limits how often an app
/// may geocode.
final class ReverseGeocoder {
    static let shared = ReverseGeocoder()

    private var cache: [String: String] = [:]

    /// Address returns a one-line address for a location, or nil when the
    /// lookup fails.
    ///
    /// The address is MapKit's short address, or for a place without a
    /// street address, its city with context.
    func address(latitude: Double, longitude: Double) async -> String? {
        // Five decimals is about a meter, which is finer than any fix.
        let key = String(format: "%.5f,%.5f", latitude, longitude)
        if let cached = cache[key] {
            return cached
        }
        guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude)) else {
            return nil
        }
        let items: [MKMapItem]
        do {
            items = try await request.mapItems
        } catch {
            return nil
        }
        guard let item = items.first else {
            return nil
        }

        var text = ""
        if let address = item.address, let short = address.shortAddress {
            text = short
        } else if let representations = item.addressRepresentations, let city = representations.cityWithContext {
            text = city
        } else if let address = item.address {
            text = address.fullAddress
        }
        text = text.replacingOccurrences(of: "\n", with: ", ")
        if text.isEmpty {
            return nil
        }
        cache[key] = text
        return text
    }
}

/// ShownName returns the name the info panel shows for username. In debug
/// builds, the App Store screenshots show a friend under another name, given
/// as -ui-test-shown-name username=name.
private func shownName(_ username: String) -> String {
    #if DEBUG
    let arguments = ProcessInfo.processInfo.arguments
    if let index = arguments.firstIndex(of: "-ui-test-shown-name"), index + 1 < arguments.count {
        let parts = arguments[index + 1].split(separator: "=")
        if parts.count == 2 && parts[0] == username {
            return String(parts[1])
        }
    }
    #endif
    return username
}
