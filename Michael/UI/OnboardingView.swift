import SwiftUI

/// An OnboardingSlide is one page of the onboarding pager.
struct OnboardingSlide {
    var image: ImageResource
    var title: LocalizedStringKey
    var message: LocalizedStringKey
}

/// OnboardingView introduces the app after the first sign-in, with four
/// slides, page dots, and a NEXT button that becomes START on the last
/// slide.
struct OnboardingView: View {
    var model: AppModel

    @State private var page = 0

    private let slides = [
        OnboardingSlide(image: .onboardingAddFriends,
                        title: "Add friends",
                        message: "Invite your family and friends to Zood, and build a list of the people you trust the most."),
        OnboardingSlide(image: .onboardingShareLocation,
                        title: "Share location",
                        message: "Keep track of each other by sharing and requesting location with one another."),
        OnboardingSlide(image: .onboardingSafeSecure,
                        title: "Safe and secure",
                        message: "Using end-to-end encryption your location is always protected, and we at Zood can't even see where you are."),
        OnboardingSlide(image: .onboardingPermission,
                        title: "One more thing!",
                        message: "We need you to give Zood Location permission to access your location in the background. Only people you choose to share with can see where you are."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(0..<slides.count, id: \.self) { index in
                    slideView(slides[index])
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack {
                Spacer()
                    .frame(width: 80)
                Spacer()
                pageDots()
                Spacer()
                Button(buttonTitle()) {
                    advance()
                }
                .buttonStyle(ZoodTextButtonStyle())
                .frame(width: 80, alignment: .trailing)
                .accessibilityIdentifier("onboarding.next")
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: Theme.contentWidth)
            .padding(.bottom, 12)
        }
        .background(Color.background)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func slideView(_ slide: OnboardingSlide) -> some View {
        return GeometryReader { geometry in
            let width = min(geometry.size.width, Theme.contentWidth)
            VStack(spacing: 20) {
                Image(slide.image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityHidden(true)
                    .frame(width: width * 0.75)
                    .padding(.top, geometry.size.height * 0.1)
                Text(slide.title)
                    .font(Theme.headline5)
                    .foregroundStyle(Color.textPrimary)
                    .padding(.top, geometry.size.height * 0.04)
                Text(slide.message)
                    .font(.subheadline)
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .frame(maxWidth: width)
                Spacer()
            }
            .frame(width: geometry.size.width)
        }
    }

    private func pageDots() -> some View {
        return HStack(spacing: 8) {
            ForEach(0..<slides.count, id: \.self) { index in
                Circle()
                    .fill(dotColor(index))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Page \(page + 1) of \(slides.count)"))
    }

    private func dotColor(_ index: Int) -> Color {
        if index == page {
            return Color.zoodBlue
        }
        return Color.divider
    }

    private func buttonTitle() -> LocalizedStringKey {
        if page == slides.count - 1 {
            return "Start"
        }
        return "Next"
    }

    private func advance() {
        if page < slides.count - 1 {
            withAnimation {
                page += 1
            }
            return
        }
        model.markOnboardingShown()
    }
}
