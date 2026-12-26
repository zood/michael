import SwiftUI

/// A SheetPosition is where the timed-share sheet rests.
enum SheetPosition {
    /// Behind the friends bar.
    case hidden
    /// The top 64 points show above the friends bar (while a share runs).
    case peek
    case expanded
}

/// TimedShareSheet is the timed-share panel that slides up from behind the
/// friends bar.
///
/// Its top is a 132-point header with the time left inside a ring and the
/// - and + buttons. In the peek position only the top 64 points show, so
/// as the sheet lowers toward peek the ring fades and the time and buttons
/// move up 24 points (and the buttons 8 points inward) into that strip.
struct TimedShareSheet: View {
    var timedShare: TimedShareModel
    var link: String?
    var position: SheetPosition
    var onPositionChange: (SheetPosition) -> Void
    var onSetRunning: (Bool) -> Void
    var onCopyLink: () -> Void

    @State private var sheetHeight: CGFloat = 400
    @State private var dragTranslation: CGFloat = 0

    static let peekHeight: CGFloat = 64
    private let headerHeight: CGFloat = 132

    var body: some View {
        let offset = currentOffset()
        VStack(spacing: 0) {
            header(progress: morphProgress(offset: offset))
            details()
                .accessibilityHidden(position == .peek)
        }
        .background(Color.surface)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
        .shadow(color: Color.black.opacity(0.2), radius: 6)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            sheetHeight = newHeight
        }
        .offset(y: offset)
        .gesture(dragGesture())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: - Position

    private func restingOffset(_ position: SheetPosition) -> CGFloat {
        switch position {
        case .expanded:
            return 0
        case .peek:
            return sheetHeight - TimedShareSheet.peekHeight
        case .hidden:
            return sheetHeight
        }
    }

    /// CurrentOffset returns how far below its expanded position the sheet is
    /// drawn. It is the resting offset plus any drag, never above expanded.
    private func currentOffset() -> CGFloat {
        let offset = restingOffset(position) + dragTranslation
        return min(max(offset, 0), sheetHeight)
    }

    /// MorphProgress returns 0 when expanded and 1 at the peek position. The
    /// controls stay put when no share runs.
    private func morphProgress(offset: CGFloat) -> CGFloat {
        if !timedShare.isRunning {
            return 0
        }
        let travel = sheetHeight - TimedShareSheet.peekHeight
        if travel <= 0 {
            return 0
        }
        return min(max(offset / travel, 0), 1)
    }

    private func dragGesture() -> some Gesture {
        return DragGesture(minimumDistance: 4)
            .onChanged { value in
                dragTranslation = value.translation.height
            }
            .onEnded { value in
                // Letting go above halfway opens the sheet. Otherwise it
                // drops to peek (while sharing) or hides.
                let offset = currentOffset()
                var newPosition = SheetPosition.hidden
                if offset < sheetHeight / 2 {
                    newPosition = .expanded
                } else if timedShare.isRunning {
                    newPosition = .peek
                }
                withAnimation(.easeInOut(duration: 0.3)) {
                    dragTranslation = 0
                    onPositionChange(newPosition)
                }
            }
    }

    // MARK: - Header

    private func header(progress: CGFloat) -> some View {
        let running = timedShare.isRunning
        var controlColor = Color.outline
        var texture = ImageResource.timedShareTextureOff
        if running {
            controlColor = Color.white
            texture = ImageResource.timedShareTextureOn
        }
        let ringCenterY: CGFloat = 61
        let lift = -24 * progress
        let inward = 8 * progress

        return ZStack(alignment: .top) {
            // The texture is wider than tall, so filling the header makes it
            // overflow above and below. Clipping hides the overflow but still
            // lets it catch touches meant for the controls around the header,
            // so the texture takes no touches at all.
            Image(texture)
                .resizable()
                .scaledToFill()
                .frame(height: headerHeight)
                .frame(maxWidth: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            Capsule()
                .fill(controlColor)
                .frame(width: 24, height: 4)
                .padding(.top, 12)

            CountdownRing(remainingFraction: timedShare.remainingFraction, isRunning: running)
                .frame(width: 80, height: 80)
                .opacity(1 - progress)
                .offset(y: ringCenterY - 40)
                .accessibilityHidden(true)

            Text(timedShare.remainingText)
                .font(Theme.headline5)
                .foregroundStyle(controlColor)
                .frame(height: 30)
                .offset(y: ringCenterY - 15 + lift)
                .contentTransition(.numericText())
                .accessibilityLabel(Text("Time left: \(timedShare.remainingText)"))

            HStack(spacing: 0) {
                timeButton(systemName: "minus.circle", label: "Remove time", color: controlColor) {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        timedShare.removeTime()
                        if !timedShare.isRunning {
                            onPositionChange(.hidden)
                        }
                    }
                }
                .offset(x: inward)
                Spacer()
                    .frame(width: 116)
                timeButton(systemName: "plus.circle", label: "Add time", color: controlColor) {
                    timedShare.addTime()
                }
                .offset(x: -inward)
            }
            .offset(y: ringCenterY - 22 + lift)
            .disabled(!running)
        }
        .frame(height: headerHeight, alignment: .top)
    }

    private func timeButton(systemName: String, label: LocalizedStringKey, color: Color, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 22))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text(label))
    }

    // MARK: - Details

    private func details() -> some View {
        let running = timedShare.isRunning
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Timed sharing")
                    .font(Theme.headline6)
                    .foregroundStyle(Color.textPrimary)
                Spacer()
                Toggle("Timed sharing", isOn: Binding(get: {
                    return timedShare.isRunning
                }, set: { isOn in
                    onSetRunning(isOn)
                }))
                .labelsHidden()
                .tint(Color.zoodBlue)
                .accessibilityIdentifier("timedShare.toggle")
            }
            .padding(.top, 26)

            Text("Temporarily share your location with someone that doesn't have Zood Location by sending them a link.")
                .font(.footnote)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)

            HStack(spacing: 8) {
                Button {
                    onCopyLink()
                } label: {
                    Label("Copy link", systemImage: "doc.on.doc")
                }
                .buttonStyle(ZoodTextButtonStyle())
                .disabled(!running)

                if let link = link, let url = URL(string: link) {
                    ShareLink(item: url) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ZoodTextButtonStyle())
                } else {
                    Button {
                    } label: {
                        Label("Share link", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ZoodTextButtonStyle())
                    .disabled(true)
                }
            }
            .padding(.top, 14)
            .padding(.leading, -8)

            HStack {
                Spacer()
                Button("Close") {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        if timedShare.isRunning {
                            onPositionChange(.peek)
                        } else {
                            onPositionChange(.hidden)
                        }
                    }
                }
                .buttonStyle(ZoodButtonStyle())
                .accessibilityIdentifier("timedShare.close")
            }
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .padding(.horizontal, 16)
    }
}

/// CountdownRing draws the time left as a ring. While running, the burned
/// part, starting at 12 o'clock and going clockwise, is light blue and the
/// rest white; when off, the whole ring is gray.
struct CountdownRing: View {
    var remainingFraction: Double
    var isRunning: Bool

    var body: some View {
        ZStack {
            if isRunning {
                Circle()
                    .stroke(Color.zoodBlueLight, lineWidth: 10)
                Circle()
                    .trim(from: 1 - remainingFraction, to: 1)
                    .stroke(Color.white, lineWidth: 10)
                    .rotationEffect(.degrees(-90))
            } else {
                Circle()
                    .stroke(Color.outline, lineWidth: 10)
            }
        }
        .padding(5)
        .animation(.linear(duration: 1), value: remainingFraction)
    }
}
