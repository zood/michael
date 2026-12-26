import SwiftUI
import UIKit

/// AvatarCropView lets the user move and scale a photo under a square, and
/// returns the square as a 512 × 512 JPEG at quality 80.
struct AvatarCropView: View {
    var image: UIImage
    var onCancel: () -> Void
    var onDone: (Data) -> Void

    @State private var region = CropRegion()

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let side = min(geometry.size.width, geometry.size.height) - 32
                ZStack {
                    CropScrollView(image: image, size: geometry.size, side: side, region: region)

                    // Darken everything outside the square.
                    Path { path in
                        path.addRect(CGRect(origin: CGPoint.zero, size: geometry.size))
                        path.addRect(squareRect(side: side, in: geometry.size))
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    Rectangle()
                        .stroke(Color.white, lineWidth: 1)
                        .frame(width: side, height: side)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .allowsHitTesting(false)

                    VStack {
                        Text("Move and scale the photo to crop your avatar.")
                            .font(.body)
                            .foregroundStyle(Color.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                        Spacer()
                    }
                }
            }
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onDone(cropped())
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func squareRect(side: CGFloat, in size: CGSize) -> CGRect {
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// Cropped draws the part of the image inside the square into a
    /// 512 × 512 image and returns it as JPEG.
    private func cropped() -> Data {
        // While the photo bounces back from past its edge, the square can
        // reach beyond the photo; the crop is kept inside it.
        var crop = region.rect
        let shorterSide = min(image.size.width, image.size.height)
        if crop.width > shorterSide {
            crop.size = CGSize(width: shorterSide, height: shorterSide)
        }
        crop.origin.x = min(max(crop.origin.x, 0), image.size.width - crop.width)
        crop.origin.y = min(max(crop.origin.y, 0), image.size.height - crop.height)

        let outputSide: CGFloat = 512
        let k = outputSide / crop.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outputSide, height: outputSide), format: format)
        let output = renderer.image { context in
            image.draw(in: CGRect(x: -crop.minX * k, y: -crop.minY * k, width: image.size.width * k, height: image.size.height * k))
        }
        return output.jpegData(compressionQuality: 0.8) ?? Data()
    }
}

/// CropRegion is the part of the photo under the crop square, in the
/// photo's points. It's a class so the scroll view can update it as the
/// photo moves without redrawing the SwiftUI view.
final class CropRegion {
    var rect = CGRect.zero
}

/// CropScrollView shows the photo in a scroll view, which pans and zooms it
/// under a square of the given side in the middle of size, and keeps
/// region up to date.
struct CropScrollView: UIViewRepresentable {
    var image: UIImage
    var size: CGSize
    var side: CGFloat
    var region: CropRegion

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.decelerationRate = .fast
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.maximumZoomScale = 5
        scrollView.addSubview(context.coordinator.imageView)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.layOut(scrollView, image: image, size: size, side: side, region: region)
    }

    func makeCoordinator() -> CropScrollCoordinator {
        return CropScrollCoordinator()
    }
}

/// CropScrollCoordinator lays out the photo in the scroll view and reports
/// the part of it under the square.
final class CropScrollCoordinator: NSObject, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var region: CropRegion?
    private var laidOutSize = CGSize.zero
    private var side: CGFloat = 0
    /// BaseScale is the photo's scale at zoom 1, where its shorter side
    /// fills the square.
    private var baseScale: CGFloat = 1

    func layOut(_ scrollView: UIScrollView, image: UIImage, size: CGSize, side: CGFloat, region: CropRegion) {
        self.region = region
        if side <= 0 || (size == laidOutSize && side == self.side) {
            return
        }
        laidOutSize = size
        self.side = side

        imageView.image = image
        baseScale = side / min(image.size.width, image.size.height)
        scrollView.zoomScale = 1
        imageView.frame = CGRect(x: 0, y: 0, width: image.size.width * baseScale, height: image.size.height * baseScale)
        scrollView.contentSize = imageView.frame.size

        // The insets let every part of the photo reach the square.
        let horizontal = (size.width - side) / 2
        let vertical = (size.height - side) / 2
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        scrollView.contentOffset = CGPoint(x: (imageView.frame.width - side) / 2 - horizontal,
                                           y: (imageView.frame.height - side) / 2 - vertical)
        updateRegion(scrollView)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return imageView
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateRegion(scrollView)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateRegion(scrollView)
    }

    private func updateRegion(_ scrollView: UIScrollView) {
        guard let region = region else {
            return
        }
        let scale = baseScale * scrollView.zoomScale
        let inset = scrollView.contentInset
        region.rect = CGRect(x: (scrollView.contentOffset.x + inset.left) / scale,
                             y: (scrollView.contentOffset.y + inset.top) / scale,
                             width: side / scale, height: side / scale)
    }
}

/// CameraPicker shows the system camera and returns the photo taken.
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {
    }

    func makeCoordinator() -> CameraCoordinator {
        return CameraCoordinator(onImage: onImage, onCancel: onCancel)
    }
}

/// CameraCoordinator receives the camera's result.
final class CameraCoordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let onImage: (UIImage) -> Void
    private let onCancel: () -> Void

    init(onImage: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
        self.onImage = onImage
        self.onCancel = onCancel
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        if let image = info[.originalImage] as? UIImage {
            onImage(image)
        } else {
            onCancel()
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        onCancel()
    }
}
