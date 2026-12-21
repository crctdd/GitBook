import SwiftUI

struct Gallery: View {
    let urls: [URL]
    @State private var index: URL?
    @State private var zoom = false
    var body: some View {
        TabView(selection: $index) {
            ForEach(urls, id: \.self) { url in
                Button {
                    index = url
                    zoom = true
                } label: {
                    Picture(url: url, fit: true, limit: 1380, showError: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel("放大预览").tag(Optional(url))
            }
        }.tabViewStyle(.page(indexDisplayMode: .never))
            .aspectRatio(1.48, contentMode: .fit).background(Color.mist)
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    if urls.count > 1 { Text("\((index.flatMap { urls.firstIndex(of:$0) } ?? 0)+1)/\(urls.count)") }
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }.font(.caption2.weight(.semibold)).foregroundStyle(.white).padding(7)
                    .background(.black.opacity(0.5), in: .capsule).padding(10).allowsHitTesting(false)
            }
            .onAppear { index = urls.first }.onChange(of: urls) { _ in index = urls.first }
            .fullScreenCover(isPresented: $zoom) {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    if let index { ZoomImage(url: index) }
                    IconButton("xmark.circle.fill", "关闭预览", size: 30) { zoom = false }
                        .foregroundStyle(.white).padding(12)
                }
            }
    }
}
struct ZoomImage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image {
                PinchView(image: image)
            } else if failed {
                Text("无法加载图片").foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: url) {
                image = await Thumbnails.shared.image(url, limit: 3600)
                failed = image == nil
            }
    }
}

struct PinchView: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> PhotoScroll { PhotoScroll(image: image) }
    func updateUIView(_ uiView: PhotoScroll, context: Context) {}
}

final class PhotoScroll: UIScrollView, UIScrollViewDelegate {
    let photo = UIImageView()
    private var lastSize = CGSize.zero
    init(image: UIImage) {
        super.init(frame: .zero)
        photo.image = image
        photo.contentMode = .scaleAspectFit
        addSubview(photo)
        delegate = self
        maximumZoomScale = 7
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        if lastSize != bounds.size, bounds.width > 0, bounds.height > 0, let size = photo.image?.size {
            lastSize = bounds.size
            zoomScale = 1
            let ratio = min(bounds.width / size.width, bounds.height / size.height)
            photo.frame = .init(x: 0, y: 0, width: size.width * ratio, height: size.height * ratio)
            contentSize = photo.frame.size
            centerPhoto()
        }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }
    private func centerPhoto() {
        photo.center = CGPoint(
            x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
    }
    @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
        } else {
            let position = recognizer.location(in: photo)
            let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
            zoom(
                to: .init(
                    x: position.x - size.width / 2, y: position.y - size.height / 2, width: size.width,
                    height: size.height), animated: true)
        }
    }
}
