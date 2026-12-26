import SwiftUI
import UIKit

/// AvatarImage draws a user's avatar as a circle of the given diameter,
/// showing the photo when there is one, otherwise the first letter of the
/// username on a color picked from the username.
func avatarImage(username: String, photo: Data?, diameter: CGFloat) -> UIImage {
    let size = CGSize(width: diameter, height: diameter)
    let bounds = CGRect(origin: CGPoint.zero, size: size)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
        UIBezierPath(ovalIn: bounds).addClip()

        if let photo = photo, let image = UIImage(data: photo) {
            image.draw(in: bounds)
            return
        }

        let colors = AvatarColors.forUsername(username)
        uiColor(rgb: colors.background).setFill()
        context.cgContext.fill(bounds)

        var letter = ""
        if let first = username.first {
            letter = String(first).uppercased()
        }
        var font = UIFont.boldSystemFont(ofSize: diameter * 0.6)
        if let montserrat = UIFont(name: "Montserrat-Bold", size: diameter * 0.6) {
            font = montserrat
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: uiColor(rgb: colors.letter),
        ]
        let text = NSAttributedString(string: letter, attributes: attributes)
        let textSize = text.size()
        text.draw(at: CGPoint(x: (diameter - textSize.width) / 2, y: (diameter - textSize.height) / 2))
    }
}

/// UIColor returns the opaque color for a 0xRRGGBB value.
func uiColor(rgb: UInt32) -> UIColor {
    let red = CGFloat((rgb >> 16) & 0xff) / 255
    let green = CGFloat((rgb >> 8) & 0xff) / 255
    let blue = CGFloat(rgb & 0xff) / 255
    return UIColor(red: red, green: green, blue: blue, alpha: 1)
}

/// AvatarView shows a user's avatar in SwiftUI.
struct AvatarView: View {
    var username: String
    var photo: Data?
    var diameter: CGFloat

    var body: some View {
        Image(uiImage: avatarImage(username: username, photo: photo, diameter: diameter))
            .resizable()
            .frame(width: diameter, height: diameter)
            .accessibilityLabel(Text(username))
    }
}

/// MarkerImage draws a friend's map marker, the 36-point avatar with a white
/// ring and a soft shadow. The ring keeps the avatar visible when its color
/// matches the map, such as a blue avatar over water.
func markerImage(username: String, photo: Data?) -> UIImage {
    let avatar = avatarImage(username: username, photo: photo, diameter: 36)
    let size = CGSize(width: 44, height: 44)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
        let cg = context.cgContext
        cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.3).cgColor)
        UIColor.white.setFill()
        cg.fillEllipse(in: CGRect(x: 3, y: 3, width: 38, height: 38))
        cg.setShadow(offset: CGSize.zero, blur: 0, color: nil)
        avatar.draw(in: CGRect(x: 4, y: 4, width: 36, height: 36))
    }
}
