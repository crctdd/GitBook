import ImageIO
import SwiftUI
import UIKit

extension Color {
    static let pop = Color(red: 1, green: 0.145, blue: 0.28)
    static let paper = Color(uiColor: .systemBackground)
    static let mist = Color(uiColor: .secondarySystemBackground)
    static let ink = Color.primary
}

struct RefreshableScrollView<Content: View>: View {
    var axes: Axis.Set = .vertical
    let action: @MainActor @Sendable () async -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 18, *), !usesRefreshControlForTesting, !usesOverscrollForTesting {
            ScrollView(axes, content: content)
                .scrollBounceBehavior(.always, axes: .vertical)
                .refreshable(action: action)
        } else if #available(iOS 16, *), !usesRefreshControlForTesting {
            OverscrollRefreshView(axes: axes, action: action, content: content)
        } else {
            ScrollView(axes) {
                content().background {
                    ScrollRefreshControl(action: action).allowsHitTesting(false)
                }
            }
        }
    }

    private var usesRefreshControlForTesting: Bool {
        #if DEBUG
            ProcessInfo.processInfo.arguments.contains("--test-scroll-refresh-control")
        #else
            false
        #endif
    }

    private var usesOverscrollForTesting: Bool {
        #if DEBUG
            ProcessInfo.processInfo.arguments.contains("--test-scroll-overscroll-refresh")
        #else
            false
        #endif
    }
}

/// On iOS 16–17, also recognize a downward drag when short content does not bounce far enough.
private struct OverscrollRefreshView<Content: View>: View {
    let axes: Axis.Set
    let action: @MainActor @Sendable () async -> Void
    @ViewBuilder var content: () -> Content
    @Namespace private var viewport
    @GestureState private var trackingDrag = false
    @State private var scrollPosition = PullPosition.resting
    @State private var armed = false
    @State private var dragStartedAtTop: Bool?
    @State private var pullFraction = 0.0
    @State private var refreshing = false

    var body: some View {
        GeometryReader { geometry in
            if #available(iOS 16.4, *) {
                scrollView(height: geometry.size.height).scrollBounceBehavior(.always, axes: .vertical)
            } else {
                scrollView(height: geometry.size.height)
            }
        }
    }

    private func scrollView(height: CGFloat) -> some View {
        ScrollView(axes) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 0).background {
                    GeometryReader { marker in
                        Color.clear.onChange(of: position(marker.frame(in: .named(viewport)).minY)) { next in
                            scrollPosition = next
                            if next == .pulled, !refreshing { armed = true }
                            if next == .resting, armed, dragStartedAtTop == nil { beginRefresh() }
                        }
                    }
                }
                content()
            }
            .frame(minHeight: height + 1, alignment: .top)
            .contentShape(Rectangle())
        }
        .coordinateSpace(name: viewport)
        .simultaneousGesture(pullGesture)
        .overlay(alignment: .top) {
            ProgressView()
                .tint(Color(uiColor: .secondaryLabel))
                .padding(.top, 8)
                .opacity(refreshing || armed ? 1 : pullFraction)
                .accessibilityLabel("正在刷新")
                .accessibilityHidden(!refreshing)
                .allowsHitTesting(false)
        }
        .accessibilityAction(named: Text("刷新")) { beginRefresh() }
        .task(id: refreshing) {
            guard refreshing else { return }
            async let indicatorDuration: Void = Task.sleep(nanoseconds: 350_000_000)
            await action()
            try? await indicatorDuration
            if !Task.isCancelled { refreshing = false }
        }
        .onChange(of: trackingDrag) { tracking in
            if !tracking {
                // Gesture state also resets when scrolling cancels a simultaneous drag.
                if armed, scrollPosition == .resting { beginRefresh() }
                dragStartedAtTop = nil
                pullFraction = 0
            }
        }
        .onDisappear {
            dragStartedAtTop = nil
            armed = false
            refreshing = false
            pullFraction = 0
        }
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(viewport))
            .updating($trackingDrag) { _, tracking, _ in tracking = true }
            .onChanged { drag in
                if dragStartedAtTop == nil { dragStartedAtTop = scrollPosition != .scrolled }
                let distance = drag.translation.height
                if dragStartedAtTop == true, scrollPosition != .scrolled,
                    distance > abs(drag.translation.width)
                {
                    pullFraction = min(1, Double(distance) / 64)
                    if distance >= 64, !refreshing { armed = true }
                } else {
                    pullFraction = 0
                }
            }
            .onEnded { drag in
                let distance = drag.translation.height
                let releaseAtTop = dragStartedAtTop == true && scrollPosition != .scrolled
                if armed || (releaseAtTop && distance >= 64 && distance > abs(drag.translation.width)) {
                    beginRefresh()
                }
                dragStartedAtTop = nil
                pullFraction = 0
            }
    }

    private func beginRefresh() {
        armed = false
        if !refreshing { refreshing = true }
    }

    private enum PullPosition { case pulled, returning, resting, scrolled }

    private func position(_ offset: CGFloat) -> PullPosition {
        if offset >= 52 { return .pulled }
        if offset < -5 { return .scrolled }
        if offset <= 4 { return .resting }
        return .returning
    }
}

private struct ScrollRefreshControl: UIViewRepresentable {
    let action: @MainActor @Sendable () async -> Void

    func makeUIView(context: Context) -> Attachment {
        Attachment()
    }

    func updateUIView(_ view: Attachment, context: Context) {
        view.action = action
    }

    static func dismantleUIView(_ view: Attachment, coordinator: ()) {
        view.detach()
    }

    final class Attachment: UIView {
        var action: (@MainActor @Sendable () async -> Void)?
        private let refreshControl = UIRefreshControl()
        private weak var scrollView: UIScrollView?
        private var refresh: Task<Void, Never>?
        private var pendingRelease = false
        private var previousBounce = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                detach()
                return
            }
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil, scrollView == nil { install() }
        }

        private func install() {
            guard scrollView == nil else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard let scroll = ancestor as? UIScrollView, scroll.refreshControl == nil else { return }
            scrollView = scroll
            previousBounce = scroll.alwaysBounceVertical
            scroll.alwaysBounceVertical = true
            scroll.panGestureRecognizer.addTarget(self, action: #selector(scrollPanChanged(_:)))
            refreshControl.addTarget(self, action: #selector(valueChanged), for: .valueChanged)
            scroll.refreshControl = refreshControl
        }

        @objc private func valueChanged() {
            guard refresh == nil, let scrollView else { return }
            switch scrollView.panGestureRecognizer.state {
            case .began, .changed:
                pendingRelease = true
            default:
                startRefresh()
            }
        }

        @objc private func scrollPanChanged(_ recognizer: UIPanGestureRecognizer) {
            guard pendingRelease else { return }
            switch recognizer.state {
            case .ended, .cancelled, .failed:
                pendingRelease = false
                startRefresh()
            default:
                break
            }
        }

        private func startRefresh() {
            guard refresh == nil, let action else { return }
            refresh = Task {
                await action()
                await Task.yield()
                guard !Task.isCancelled else { return }
                refreshControl.endRefreshing()
                refresh = nil
            }
        }

        func detach() {
            refresh?.cancel()
            refresh = nil
            pendingRelease = false
            refreshControl.endRefreshing()
            refreshControl.removeTarget(self, action: #selector(valueChanged), for: .valueChanged)
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(scrollPanChanged(_:)))
            if let scrollView, scrollView.refreshControl === refreshControl {
                scrollView.refreshControl = nil
                scrollView.alwaysBounceVertical = previousBounce
            }
            scrollView = nil
        }
    }
}

actor Thumbnails {
    static let shared = Thumbnails()
    let cache = NSCache<NSString, UIImage>()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 16
        return URLSession(configuration: config)
    }()
    private var generation = UUID()
    func clear() async {
        generation = UUID()
        cache.removeAllObjects()
        await ResponseCache.images.clear()
    }
    init() { cache.totalCostLimit = 45_000_000 }
    func image(_ source: URL, limit: Int) async -> UIImage? {
        let revision = generation
        let week = Int(Date().timeIntervalSince1970 / 604800)
        let key = "\(source.absoluteString):\(limit):\(week)" as NSString
        if let existing = cache.object(forKey: key) { return existing }
        guard !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        let src: CGImageSource?
        if source.isFileURL {
            src = CGImageSourceCreateWithURL(source as CFURL, nil)
        } else {
            guard source.scheme == "https",
                let (data, status) = try? await ResponseCache.images.load(
                    URLRequest(url: source), session: session, scope: "image", ttl: 604800, kind: .image,
                    mode: .normal),
                data.count < 18_000_000, status == 200, generation == revision
            else { return nil }
            src = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard !Task.isCancelled, let src,
            let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

struct Picture: View {
    let url: URL?
    var fit = false
    var limit = 760
    var showError = false
    var opaque = false
    @State private var value: UIImage?
    @State private var failed = false
    var body: some View {
        ZStack {
            if let value {
                Image(uiImage: value).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(opaque ? Color.white : .clear)
            } else if showError {
                if failed {
                    Label("预览不可用", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .task(id: url) {
            value = nil
            failed = false
            if let url { value = await Thumbnails.shared.image(url, limit: limit) }
            failed = value == nil
        }
    }
}

struct Avatar: View {
    let project: Project
    var size: CGFloat = 22
    var body: some View {
        ZStack {
            Color.mist
            Text(String(project.author.prefix(1)).uppercased()).font(.system(size: size * 0.52, weight: .bold))
            Picture(url: project.story != nil ? Resources.url("a-\(project.name).png") : project.avatar, limit: 128)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay(Circle().stroke(.gray.opacity(0.1), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

struct IconButton: View {
    let icon, label: String
    var size: CGFloat = 21
    let action: () -> Void
    init(_ icon: String, _ label: String, size: CGFloat = 21, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.size = size
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .frame(width: 44, height: 44).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct ErrorLine: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("重试", action: retry).font(.subheadline.weight(.semibold)).tint(.pop)
        }.font(.subheadline).padding().frame(maxWidth: .infinity)
    }
}

struct Pager: View {
    @ObservedObject var results: Results
    var body: some View {
        VStack(spacing: 0) {
            if let error = results.error {
                ErrorLine(message: error) { Task { await results.next() } }
            } else if results.loading {
                ProgressView().padding().accessibilityIdentifier("pager-loading")
            } else if results.more {
                Button("加载更多项目") { Task { await results.next() } }
                    .foregroundStyle(Color.secondary).font(.footnote).padding(18)
            } else if !results.items.isEmpty {
                Text("已经到底了").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, minHeight: 58)
            .onAppear {
                guard !results.loading, results.more, results.error == nil else { return }
                Task { await results.next() }
            }
    }
}

struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.76 : 1)
    }
}

struct Segment: View {
    let options: [String]
    @Binding var selected: String
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { name in
                Button {
                    selected = name
                } label: {
                    Text(name).font(.subheadline.weight(name == selected ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity).padding(.vertical, 7).contentShape(.capsule)
                        .background {
                            if name == selected {
                                Capsule().fill(Color.paper).shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                            }
                        }
                }.buttonStyle(.plain).accessibilityAddTraits(selected == name ? .isSelected : [])
            }
        }
        .padding(3).background(Color.mist, in: .capsule).padding(.horizontal, 13).padding(.vertical, 7)
    }
}

struct Cover: View {
    let project: Project
    var body: some View {
        Color.clear.aspectRatio(project.ratio, contentMode: .fit)
            .overlay {
                GeometryReader { frame in
                    artwork(frame.size)
                        .frame(width: frame.size.width, height: frame.size.height)
                        .clipped()
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder private func artwork(_ size: CGSize) -> some View {
        let w = size.width
        let h = size.height
        let primaryImage = project.story?.images.first.flatMap { Resources.url($0) }
        if project.story == nil {
            fallback(size)
                .overlay { Picture(url: project.preview, fit: true, opaque: true) }
        } else {
            switch project.name {
            case "MochiDiffusion":
                ZStack(alignment: .bottomLeading) {
                    Picture(url: Resources.url("mochi-art.jpg")).frame(width: w, height: h)
                    LinearGradient(colors: [.clear, .black.opacity(0.56)], startPoint: .center, endPoint: .bottom)
                    Text("Mochi Diffusion").font(.system(size: w * 0.113, weight: .bold, design: .rounded))
                        .tracking(-0.6).foregroundStyle(.white).padding(w * 0.068)
                }
            case "localsend":
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.76, green: 0.99, blue: 0.92), Color(red: 0.61, green: 0.89, blue: 0.89),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing)
                    ForEach([0.61, 0.88, 1.17], id: \.self) { r in
                        Circle().stroke(.white.opacity(0.62), lineWidth: 1.2).frame(width: w * r, height: w * r)
                            .offset(y: -h * 0.08)
                    }
                    Image(systemName: "paperplane.fill").foregroundStyle(.white.opacity(0.98))
                        .font(.system(size: w * 0.13)).rotationEffect(.degrees(12)).offset(x: w * 0.335, y: -h * 0.01)
                    Image(systemName: "doc.fill").foregroundStyle(.white.opacity(0.9))
                        .font(.system(size: w * 0.095)).rotationEffect(.degrees(-19)).offset(
                            x: -w * 0.34, y: -h * 0.17)
                    VStack(spacing: w * 0.057) {
                        Picture(url: Resources.url("localsend-icon.png"), limit: 400)
                            .frame(width: w * 0.34, height: w * 0.34).clipShape(.rect(cornerRadius: w * 0.086))
                            .shadow(color: .teal.opacity(0.3), radius: 7, y: 4)
                        Text("LocalSend").font(.system(size: w * 0.143, weight: .heavy, design: .rounded)).tracking(
                            -0.65
                        )
                        .foregroundStyle(Color(red: 0.02, green: 0.28, blue: 0.28))
                    }.offset(y: 0.046 * h)
                }
            case "CodeEdit":
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.13, green: 0.09, blue: 0.39), Color(red: 0.39, green: 0.34, blue: 0.95),
                            Color(red: 0.94, green: 0.53, blue: 0.78),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(.cyan.opacity(0.65)).frame(width: w * 0.75).blur(radius: 28).offset(
                        x: -w * 0.47, y: h * 0.28)
                    VStack(spacing: w * 0.09) {
                        HStack(spacing: w * 0.035) {
                            Picture(url: Resources.url("a-CodeEdit.png"), fit: true).frame(
                                width: w * 0.205, height: w * 0.205)
                            Text("CodeEdit").font(.system(size: w * 0.14, weight: .bold)).tracking(-0.7)
                                .foregroundStyle(.white)
                        }
                        Picture(url: primaryImage, limit: 1150).frame(
                            width: w * 0.91, height: h * 0.52, alignment: .topLeading
                        )
                        .clipShape(.rect(cornerRadius: w * 0.032))
                        .shadow(color: .black.opacity(0.48), radius: 9, y: 6)
                    }.offset(y: h * 0.047)
                }
            case "excalidraw":
                ZStack {
                    Color(red: 0.95, green: 0.94, blue: 1)
                    VStack(spacing: w * 0.058) {
                        HStack(spacing: 4) {
                            Picture(url: Resources.url("a-excalidraw.png")).frame(width: w * 0.16, height: w * 0.16)
                                .blendMode(.multiply)
                            Text("Excalidraw").font(.custom("ChalkboardSE-Bold", size: w * 0.118)).foregroundStyle(
                                .black)
                        }
                        Picture(url: primaryImage, limit: 1100)
                            .frame(width: w * 1.51, height: h * 0.59)
                            .frame(width: w * 0.90, height: h * 0.55, alignment: .trailing)
                            .clipShape(.rect(cornerRadius: 6))
                            .shadow(color: .indigo.opacity(0.16), radius: 5, y: 3)
                            .rotationEffect(.degrees(-3))
                    }.offset(y: h * 0.04)
                }
            case "immich":
                Picture(url: primaryImage, limit: 1200).frame(width: w, height: h, alignment: .leading)
            case "AeroSpace":
                LinearGradient(
                    colors: [.cyan.opacity(0.3), .blue.opacity(0.45)], startPoint: .top, endPoint: .bottom
                )
                .overlay {
                    VStack(spacing: 0) {
                        Picture(url: Resources.url("aerospace.png"), fit: true).frame(
                            width: w * 0.54, height: w * 0.50)
                        Text("AeroSpace").font(.system(size: w * 0.113, weight: .bold, design: .rounded))
                    }
                }
            case "iina":
                LinearGradient(colors: [.blue, .indigo, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                    .overlay {
                        VStack(spacing: 4) {
                            Picture(url: Resources.url("iina-logo.png"), fit: true).frame(
                                width: w * 0.50, height: w * 0.50)
                            Text("IINA").font(.system(size: w * 0.14, weight: .bold)).foregroundStyle(.white)
                        }
                    }
            default:
                if let primaryImage { Picture(url: primaryImage).frame(width: w, height: h) } else { fallback(size) }
            }
        }
    }
    private func fallback(_ size: CGSize) -> some View {
        let tone: [Color] = [.indigo, .teal, .blue, .orange, .purple, .mint, .pink, .cyan]
        return ZStack {
            LinearGradient(
                colors: [
                    tone[project.seed % tone.count].opacity(0.18), tone[(project.seed + 3) % tone.count].opacity(0.3),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 11) {
                Avatar(project: project, size: size.width * 0.32)
                Text(project.name).font(.system(size: size.width * 0.135, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.42).lineLimit(1)
            }.padding(.horizontal, 10)
        }
    }
}

struct ProjectCard: View {
    @EnvironmentObject private var library: Library
    let project: Project
    private var liked: Bool { library.data.liked.contains(project.id) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CompatNavigationLink(value: project) {
                VStack(alignment: .leading, spacing: 0) {
                    Cover(project: project)
                        .overlay(alignment: .topTrailing) {
                            if let stars = project.stargazers_count {
                                HStack(spacing: 3) {
                                    Image(systemName: "star.fill").font(.system(size: 9))
                                    Text(stars.stars).font(.system(size: 11, weight: .semibold, design: .rounded))
                                }.foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                                    .background(.black.opacity(0.46), in: .capsule).padding(7)
                            }
                        }
                    Text(project.title).font(.subheadline.weight(.semibold)).lineSpacing(3)
                        .multilineTextAlignment(.leading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.top, 8)
                }.contentShape(.rect)
            }.buttonStyle(Press()).accessibilityLabel(project.title).accessibilityIdentifier("repo-" + project.id)
            HStack(spacing: 4) {
                CompatNavigationLink(value: Creator(project: project)) {
                    HStack(spacing: 5) {
                        Avatar(project: project, size: 19)
                        Text(project.author).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain)
                Button {
                    library.like(project)
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 17, weight: .regular))
                        .foregroundStyle(liked ? Color.pop : Color.secondary).frame(width: 34, height: 39)
                        .contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(liked ? "取消喜欢" : "喜欢")

            }.padding(.leading, 10).padding(.trailing, 3).padding(.bottom, 1)
        }
        .background(Color.paper).clipShape(.rect(cornerRadius: 10))
        .contextMenu {
            Button(library.data.saved.contains(project.id) ? "移出收藏" : "收藏项目", systemImage: "bookmark") {
                library.save(project)
            }
            ShareButton(item: project.web) { Label("分享项目", systemImage: "square.and.arrow.up") }
        }
    }
}

struct Waterfall: View {
    let items: [Project]
    @Environment(\.dynamicTypeSize) private var typeSize
    // A single lazy axis keeps both columns of each group in the same scroll coordinate space.
    // Appending a page never rebalances an earlier group.
    var body: some View {
        LazyVStack(spacing: 7) {
            ForEach(Array(stride(from: 0, to: items.count, by: 12)), id: \.self) { start in
                let group = items[start..<min(start + 12, items.count)]
                let split = columns(group)
                HStack(alignment: .top, spacing: 7) {
                    column(typeSize.isAccessibilitySize ? Array(group) : split.0)
                    if !typeSize.isAccessibilitySize { column(split.1) }
                }
            }
        }.padding(.horizontal, 7).padding(.top, 6)
    }

    private func columns(_ items: ArraySlice<Project>) -> ([Project], [Project]) {
        var left = [Project]()
        var right = [Project]()
        var delta = 0.0
        for p in items {
            let estimatedHeight = (1 / p.ratio) + (p.title.count > 10 ? 0.48 : 0.38)
            if delta <= 0 {
                left.append(p)
                delta += estimatedHeight
            } else {
                right.append(p)
                delta -= estimatedHeight
            }
        }
        return (left, right)
    }
    private func column(_ group: [Project]) -> some View {
        VStack(spacing: 7) {
            ForEach(group) { ProjectCard(project: $0) }
        }.frame(maxWidth: .infinity)
    }
}
import SwiftUI
import Translation

struct CompatUnavailableView: View {
    private let content: AnyView
    private let description: AnyView?
    private let actions: AnyView?

    init(_ title: String, systemImage: String, description: Text? = nil) {
        content = AnyView(Label(title, systemImage: systemImage).font(.headline))
        self.description = description.map { AnyView($0.font(.subheadline).foregroundColor(.secondary)) }
        actions = nil
    }

    init<Content: View, Description: View, Actions: View>(
        @ViewBuilder content: () -> Content,
        @ViewBuilder description: () -> Description,
        @ViewBuilder actions: () -> Actions
    ) {
        self.content = AnyView(content())
        self.description = AnyView(description())
        self.actions = AnyView(actions())
    }

    static func search(text: String) -> CompatUnavailableView {
        CompatUnavailableView("没有匹配结果", systemImage: "magnifyingglass", description: text.isEmpty ? nil : Text(text))
    }

    var body: some View {
        VStack(spacing: 12) {
            content
            description
            actions
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

extension View {
    @ViewBuilder
    func systemTranslation(isPresented: Binding<Bool>, text: String) -> some View {
        if #available(iOS 18.0, *) {
            translationPresentation(isPresented: isPresented, text: text)
        } else {
            self
        }
    }
}

struct CompatLabeledContent: View {
    private let label: AnyView
    private let content: AnyView

    init(_ title: String, value: String) {
        label = AnyView(Text(title))
        content = AnyView(Text(value))
    }

    init<Label: View, Content: View>(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = AnyView(content())
        self.label = AnyView(label())
    }

    var body: some View {
        HStack {
            label
            Spacer()
            content
        }
    }
}

struct CompatNavigationLink<Label: View>: View {
    let value: AnyHashable
    let label: Label

    init<Value: Hashable>(value: Value, @ViewBuilder label: () -> Label) {
        self.value = AnyHashable(value)
        self.label = label()
    }

    var body: some View {
        NavigationLink(destination: RouteDestination(value: value)) { label }
    }
}

struct ShareButton<Label: View>: View {
    let item: URL
    let label: Label
    @State private var showingShare = false

    init(item: URL, @ViewBuilder label: () -> Label) {
        self.item = item
        self.label = label()
    }

    var body: some View {
        Button { showingShare = true } label: { label }
            .sheet(isPresented: $showingShare) {
                ActivityView(items: [item])
            }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct RouteDestination: View {
    let value: AnyHashable

    var body: some View {
        destination.navigationBarHidden(false)
    }

    @ViewBuilder private var destination: some View {
        if let project = value.base as? Project {
            ProjectDetail(original: project)
        } else if let creator = value.base as? Creator {
            AuthorPage(creator: creator)
        } else if let repository = value.base as? RepositoryScreen {
            RepositoryPage(project: repository.project, initial: repository.mode)
        } else if let thread = value.base as? ThreadScreen {
            ThreadPage(project: thread.project, issue: thread.issue)
        } else if let screen = value.base as? Screen {
            switch screen {
            case .search(let term): SearchPage(initial: term)
            case .account: AccountPage()
            case .following: FollowingList()
            case .channels: Interests()
            case .preferences: Preferences()
            default: CollectionList(screen: screen)
            }
        } else {
            EmptyView()
        }
    }
}
