import SwiftUI
import UIKit
import PDFKit

// This is the main screen while reading, not a sheet or a sliding modal.
struct PageJump: Equatable {
    let id = UUID()
    let index: Int
}

@MainActor
struct PDFReaderView: View {
    let item: ReaderItem
    let values: DisplayValues
    let isFavorite: Bool
    let favoriteBusy: Bool
    let onFavorite: () -> Void
    let onClose: () -> Void
    let nextName: String?
    let onNext: () -> Void
    let onPage: (Int) -> Void
    let onImagesViewed: ([Int], Int) -> Void
    let savedBookmarks: [PageBookmark]
    let onBookmarks: ([PageBookmark]) -> Void

    @AppStorage("pdfexplorview.keepAwake.v1") private var keepAwake = false
    @State private var previousIdle = false
    @State private var controlsVisible = true
    @State private var currentPage: Int
    @State private var mode: ReaderMode
    @State private var rtl: Bool
    @State private var jump: PageJump?
    @State private var sliderPage: Double
    @State private var sliding = false
    @State private var showJump = false
    @State private var showNext = false
    @State private var previousJumpPage: Int?
    @State private var automaticLayout = true
    @State private var landscape = false
    @State private var showBookmarks = false
    @State private var showThumbnails = false
    @State private var showBrightness = false
    @State private var brightness: Double = 0.5
    @State private var originalBrightness: CGFloat?
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var imageOptions = ReaderImageOptions()
    @State private var pdfRotation = 0

    init(item: ReaderItem, values: DisplayValues, isFavorite: Bool, favoriteBusy: Bool, onFavorite: @escaping () -> Void, onClose: @escaping () -> Void, nextName: String?, onNext: @escaping () -> Void, onPage: @escaping (Int) -> Void, onImagesViewed: @escaping ([Int], Int) -> Void, savedBookmarks: [PageBookmark], onBookmarks: @escaping ([PageBookmark]) -> Void) {
        self.item = item
        self.values = values
        self.isFavorite = isFavorite
        self.favoriteBusy = favoriteBusy
        self.onFavorite = onFavorite
        self.onClose = onClose
        self.nextName = nextName
        self.onNext = onNext
        self.onPage = onPage
        self.onImagesViewed = onImagesViewed
        self.savedBookmarks = savedBookmarks
        self.onBookmarks = onBookmarks
        _currentPage = State(initialValue: item.initialPage)
        _sliderPage = State(initialValue: Double(item.initialPage + 1))
        _mode = State(initialValue: values.readerMode)
        _rtl = State(initialValue: values.rightBinding)
    }

    private var reverseSlider: Bool { mode != .vertical && rtl }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
            if let document = item.document {
            PDFCanvas(document: document, initialPage: currentPage,
                      mode: mode, rtl: rtl, paperBlack: values.paperBlack, gap: values.gap, jump: jump,
                      onEndSwipe: { advance(1) }, onPage: { index in
                currentPage = index
                if !sliding { sliderPage = Double(index + 1) }
                onPage(index)
            }, onTap: { fraction in
                if mode != .vertical && fraction < 0.30 {
                    advance(rtl ? 1 : -1)
                } else if mode != .vertical && fraction > 0.70 {
                    advance(rtl ? -1 : 1)
                } else {
                withAnimation(.easeInOut(duration: 0.15)) { controlsVisible.toggle() }
                }
            })
            } else if let book = item.imageBook {
                ImageBookCanvas(book: book, page: currentPage, mode: mode, rtl: rtl, paperBlack: values.paperBlack, jump: jump, options: imageOptions, onPage: { index in
                    currentPage = index
                    if !sliding { sliderPage = Double(index + 1) }
                    onPage(index)
                }, onAdvance: { delta in
                    if delta > 0 && mode == .spread && currentPage + 1 >= item.pageCount - 1 { showNext = true }
                    else { advance(delta) }
                }, onToggle: { withAnimation { controlsVisible.toggle() } }, onViewed: onImagesViewed)
            }
            }
            .id(mode.rawValue + String(rtl) + String(pdfRotation))
            .background { GeometryReader { geometry in
                Color.clear.onAppear { updateOrientation(geometry.size) }.onChange(of: geometry.size) { updateOrientation($0) }
            } }
            .ignoresSafeArea(edges: .bottom)

            if !controlsVisible && mode == .vertical && currentPage == item.pageCount - 1 {
                VStack {
                    Spacer()
                    Button("次の巻へ") { advance(1) }
                        .buttonStyle(.borderedProminent)
                        .padding(.bottom, 16)
                }
            }
            if controlsVisible {
                VStack(spacing: 0) {
                    VStack(spacing: 4) {
                        HStack(spacing: 10) {
                            Button(action: onClose) {
                                Label("戻る", systemImage: "chevron.left").font(.body.weight(.medium)).padding(.vertical, 8)
                            }
                            Spacer(minLength: 6)
                            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer(minLength: 6)
                            Menu {
                                ForEach(ReaderMode.allCases) { option in
                                    Button(option.title) { automaticLayout = false; jump = nil; mode = option }
                                }
                                Button(rtl ? "左綴じに切替" : "右綴じに切替") { jump = nil; rtl.toggle() }
                                Button("ページ移動") { showJump = true }
                                Button("画面方向に自動連動") { automaticLayout = true; updateMode() }
                                Button("しおり") { showBookmarks = true }
                                Button("ページサムネイル") { showThumbnails = true }
                                Button("明るさ調整") { showBrightness = true }
                                Button("ページを90度回転") { rotatePage() }
                                if item.imageBook != nil {
                                    Toggle("余白トリミング", isOn: $imageOptions.trim)
                                    Button("拡大率調整") { imageOptions.zoom = imageOptions.zoom >= 2 ? 1 : imageOptions.zoom + 0.25 }
                                }
                            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                        }
                        Button {
                            showJump = true
                        } label: {
                            Text("\(currentPage + 1) / \(item.pageCount) ページ ・ \(PageProgress.percent(position: currentPage + 1, total: item.pageCount))%")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 8)
                    .background(.regularMaterial)
                    Spacer()
                    VStack(spacing: 8) {
                        if sliding {
                            Text("移動先：\(Int(sliderPage.rounded())) / \(item.pageCount) ・ \(PageProgress.percent(position: Int(sliderPage.rounded()), total: item.pageCount))%")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Text(reverseSlider ? String(item.pageCount) : "1").font(.caption2).foregroundStyle(.secondary)
                            Slider(value: Binding(get: { sliderPage }, set: { value in
                                sliderPage = value
                                if !sliding { requestPage(Int(value.rounded()) - 1) }
                            }), in: 1...Double(max(2, item.pageCount)), step: 1, onEditingChanged: { editing in
                                sliding = editing
                                if !editing { jumpToPage(Int(sliderPage.rounded()) - 1) }
                            })
                            .environment(\.layoutDirection, reverseSlider ? .rightToLeft : .leftToRight)
                            .disabled(item.pageCount < 2)
                            Text(reverseSlider ? "1" : String(item.pageCount)).font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button { requestPage(currentPage - 1) } label: { Label("前", systemImage: "chevron.left") }
                                .disabled(currentPage <= 0)
                            Spacer()
                            Button { jump = nil; rtl.toggle() } label: { Image(systemName: "arrow.left.and.right") }
                                .accessibilityLabel("綴じ方向切替")
                            Spacer()
                            Menu {
                                ForEach(ReaderMode.allCases) { option in
                                    Button(option.title) { automaticLayout = false; jump = nil; mode = option }
                                }
                            } label: { Image(systemName: "book") }
                            Spacer()
                            Button(action: onFavorite) {
                                Image(systemName: isFavorite ? "star.fill" : "star").foregroundStyle(isFavorite ? Color.orange : Color.accentColor)
                            }.disabled(favoriteBusy).accessibilityLabel(isFavorite ? "お気に入りを解除" : "お気に入りに登録")
                            Spacer()
                            Button { showJump = true } label: { Image(systemName: "magnifyingglass") }
                                .accessibilityLabel("ページ移動")
                            Spacer()
                            Button { advance(1) } label: { Label(currentPage >= item.pageCount - 1 ? "次の巻へ" : "次", systemImage: "chevron.right") }
                        }.font(.subheadline)
                    }.padding(.horizontal, 14).padding(.vertical, 9).background(.regularMaterial)
                }.transition(.opacity)
            }
        }
        .background(values.paperBlack ? Color.black : Color.white)
        .statusBarHidden(!controlsVisible)
        .sheet(isPresented: $showBookmarks) {
            BookmarkScreen(page: currentPage, bookmarks: savedBookmarks, onSave: onBookmarks, onJump: jumpToPage)
        }
        .sheet(isPresented: $showThumbnails) {
            ReaderThumbnailScreen(item: item, onJump: jumpToPage)
        }
        .sheet(isPresented: $showBrightness) {
            VStack(spacing: 20) {
                Text("閲覧中の明るさ").font(.headline)
                Slider(value: $brightness, in: 0...1).onChange(of: brightness) { value in UIScreen.main.brightness = CGFloat(value) }
                Button("元に戻す") { if let originalBrightness { brightness = Double(originalBrightness); UIScreen.main.brightness = originalBrightness } }
            }.padding(30).presentationDetents([.medium])
        }
        .sheet(isPresented: $showJump) {
            PageNavigationScreen(current: currentPage, total: item.pageCount, previous: previousJumpPage) { index in
                jumpToPage(index)
            }
        }
        .alert(nextName == nil ? "次の巻はありません" : "次の巻を読みますか？", isPresented: $showNext) {
            if nextName != nil { Button("次の巻を開く", action: onNext) }
            Button("一覧に戻る", action: onClose)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(nextName.map { "「\(item.name)」の最終ページです。次の巻：\($0)" } ?? "")
        }
        .onAppear {
            originalBrightness = UIScreen.main.brightness
            brightness = Double(UIScreen.main.brightness)
            previousIdle = UIApplication.shared.isIdleTimerDisabled
            if keepAwake { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { UIScreen.main.brightness = CGFloat(brightness) }
            else if let originalBrightness { UIScreen.main.brightness = originalBrightness }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = previousIdle
            if let originalBrightness { UIScreen.main.brightness = originalBrightness }
        }
    }

    private func updateOrientation(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        landscape = size.width > size.height
        updateMode()
    }
    private func updateMode() {
        guard automaticLayout else { return }
        let next: ReaderMode = landscape ? .spread : (values.readerMode == .vertical ? .vertical : .horizontal)
        if mode != next { jump = nil; mode = next }
    }
    private func rotatePage() {
        if let page = item.document?.page(at: currentPage) {
            page.rotation = (page.rotation + 90) % 360
            pdfRotation += 1
            jump = nil
        } else { imageOptions.rotation = (imageOptions.rotation + 90) % 360 }
    }

    private func advance(_ delta: Int) {
        if delta > 0 && currentPage >= item.pageCount - 1 {
            showNext = true
        } else {
            requestPage(currentPage + delta)
        }
    }

    private func jumpToPage(_ index: Int) {
        guard index >= 0, index < item.pageCount, index != currentPage else { return }
        previousJumpPage = currentPage
        requestPage(index)
    }

    private func requestPage(_ index: Int) {
        let clamped = min(max(index, 0), max(0, item.pageCount - 1))
        jump = PageJump(index: clamped)
        sliderPage = Double(clamped + 1)
    }
}

// Initial positioning must be done once, after PDFKit has a nonzero layout.
final class RestorablePDFView: PDFView {
    var onLayout: ((RestorablePDFView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil, bounds.width > 0, bounds.height > 0 {
            onLayout?(self)
        }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}

@MainActor
struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument
    let initialPage: Int
    let mode: ReaderMode
    let rtl: Bool
    let paperBlack: Bool
    let gap: String
    let jump: PageJump?
    let onEndSwipe: () -> Void
    let onPage: (Int) -> Void
    let onTap: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document, initialPage: initialPage, onPage: onPage, onTap: onTap)
    }

    func makeUIView(context: Context) -> RestorablePDFView {
        let view = RestorablePDFView()
        view.backgroundColor = paperBlack ? .black : .white
        view.displayMode = mode == .vertical ? .singlePageContinuous : mode == .horizontal ? .singlePage : .twoUpContinuous
        view.displayDirection = mode == .vertical ? .vertical : .horizontal
        view.semanticContentAttribute = mode != .vertical && rtl ? .forceRightToLeft : .forceLeftToRight
        view.displaysRTL = mode != .vertical && rtl
        view.displaysPageBreaks = gap != "none"
        let margin: CGFloat = gap == "none" ? 0 : gap == "small" ? 2 : 6
        view.pageBreakMargins = UIEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        view.document = document
        view.displaysAsBook = mode == .spread
        if mode == .horizontal { view.usePageViewController(true, withViewOptions: nil) }
        view.displaysRTL = mode != .vertical && rtl
        view.autoScales = true
        view.alpha = 0
        view.isUserInteractionEnabled = false
        context.coordinator.attach(to: view)
        context.coordinator.configureEndSwipe(horizontal: mode != .vertical, rtl: rtl, action: onEndSwipe)
        return view
    }

    func updateUIView(_ view: RestorablePDFView, context: Context) {
        context.coordinator.onPage = onPage
        context.coordinator.onTap = onTap
        context.coordinator.requestJump(jump)
    }

    static func dismantleUIView(_ view: RestorablePDFView, coordinator: Coordinator) {
        coordinator.detach()
        view.onLayout = nil
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let document: PDFDocument
        private let target: Int
        private var restorationStarted = false
        private var restorationDone = false
        private var lastReported: Int
        private var lastJumpID: UUID?
        private var pendingJump: PageJump?
        private weak var view: RestorablePDFView?
        private var tap: UITapGestureRecognizer?
        private var endPan: UIPanGestureRecognizer?
        private var endStart = false
        private var endRTL = true
        private var endAction: (() -> Void)?
        private var scrollObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        private var lastScrollMotion: TimeInterval = -.infinity
        // A brief settling period rejects a touch that merely stops inertia,
        // even if UIScrollView has already cleared isDecelerating.
        private let scrollSettleTime: TimeInterval = 0.12
        var onPage: (Int) -> Void
        var onTap: (CGFloat) -> Void

        init(document: PDFDocument, initialPage: Int, onPage: @escaping (Int) -> Void, onTap: @escaping (CGFloat) -> Void) {
            self.document = document
            let index = min(max(initialPage, 0), max(document.pageCount - 1, 0))
            target = index
            lastReported = index
            self.onPage = onPage
            self.onTap = onTap
        }

        func attach(to view: RestorablePDFView) {
            self.view = view
            view.onLayout = { [weak self] view in
                self?.observeScrollMotion(in: view)
                self?.restoreAfterLayout(view)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)),
                                                   name: .PDFViewPageChanged, object: view)

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            singleTap.numberOfTouchesRequired = 1
            singleTap.numberOfTapsRequired = 1
            singleTap.cancelsTouchesInView = false
            singleTap.delegate = self
            view.addGestureRecognizer(singleTap)
            tap = singleTap
        }

        func configureEndSwipe(horizontal: Bool, rtl: Bool, action: @escaping () -> Void) {
            guard horizontal, let view else { return }
            endRTL = rtl
            endAction = action
            let pan = UIPanGestureRecognizer(target: self, action: #selector(endPanned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = self
            view.addGestureRecognizer(pan)
            endPan = pan
        }

        @objc private func endPanned(_ pan: UIPanGestureRecognizer) {
            guard let view else { return }
            if pan.state == .began {
                endStart = view.currentPage.map { document.index(for: $0) == document.pageCount - 1 } ?? false
            } else if pan.state == .ended {
                let delta = pan.translation(in: view)
                if endStart && abs(delta.x) > 65 && abs(delta.x) > abs(delta.y) * 1.5 &&
                    (endRTL ? delta.x > 0 : delta.x < 0) &&
                    view.currentPage.map({ document.index(for: $0) == document.pageCount - 1 }) == true {
                    endAction?()
                }
                endStart = false
            } else if pan.state == .cancelled || pan.state == .failed {
                endStart = false
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            for observation in scrollObservations.values { observation.invalidate() }
            scrollObservations.removeAll()
            if let tap { view?.removeGestureRecognizer(tap) }
            if let endPan { view?.removeGestureRecognizer(endPan) }
            view?.onLayout = nil
            view = nil
        }

        private func restoreAfterLayout(_ view: RestorablePDFView) {
            guard !restorationStarted else { return }
            restorationStarted = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.view === view else { return }
                view.layoutIfNeeded()
                if let page = self.document.page(at: self.target) {
                    view.go(to: page)
                }
                // A first-page notification during initial PDFKit layout must not
                // overwrite the actual saved page before restoration finishes.
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view, self.view === view else { return }
                    let currentIndex = view.currentPage.map { self.document.index(for: $0) }
                    if currentIndex != self.target, let page = self.document.page(at: self.target) {
                        view.go(to: page)
                    }
                    self.observeScrollMotion(in: view)
                    self.restorationDone = true
                    view.alpha = 1
                    view.isUserInteractionEnabled = true
                    if let pending = self.pendingJump { self.requestJump(pending) }
                }
            }
        }

        func requestJump(_ request: PageJump?) {
            guard let request, request.id != lastJumpID else { return }
            guard restorationDone, let view else { pendingJump = request; return }
            pendingJump = nil
            lastJumpID = request.id
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.view === view,
                      let page = self.document.page(at: request.index) else { return }
                view.go(to: page)
                if let actual = view.currentPage {
                    let index = self.document.index(for: actual)
                    if index >= 0, index < self.document.pageCount, self.lastReported != index {
                        self.lastReported = index
                        self.onPage(index)
                    }
                }
            }
        }

        @objc private func pageChanged(_ notification: Notification) {
            guard restorationDone, let view, let page = view.currentPage else { return }
            let index = document.index(for: page)
            guard index >= 0, index < document.pageCount, lastReported != index else { return }
            lastReported = index
            // SwiftUI state updates occur outside PDFKit's layout callback.
            DispatchQueue.main.async { [weak self] in self?.onPage(index) }
        }

        // PDFKit manages its own UIScrollView(s); only observe public UIKit
        // scrolling state. Do not replace their delegates or alter scrolling.
        private func scrollViews(in node: UIView) -> [UIScrollView] {
            var result: [UIScrollView] = []
            if let scroll = node as? UIScrollView { result.append(scroll) }
            for subview in node.subviews {
                result.append(contentsOf: scrollViews(in: subview))
            }
            return result
        }

        private func observeScrollMotion(in view: RestorablePDFView) {
            let scrolls = scrollViews(in: view)
            let activeIDs = Set(scrolls.map { ObjectIdentifier($0) })
            for id in Array(scrollObservations.keys) where !activeIDs.contains(id) {
                scrollObservations.removeValue(forKey: id)?.invalidate()
            }
            for scroll in scrolls {
                let id = ObjectIdentifier(scroll)
                guard scrollObservations[id] == nil else { continue }
                scrollObservations[id] = scroll.observe(\.contentOffset, options: [.old, .new]) {
                    [weak self] _, change in
                    guard change.oldValue != change.newValue else { return }
                    let time = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.lastScrollMotion = max(self.lastScrollMotion, time)
                    }
                }
            }
        }

        private func isStationary() -> Bool {
            guard restorationDone, let view else { return false }
            let moving = scrollViews(in: view).contains { scroll in
                scroll.isDragging || scroll.isDecelerating || scroll.isZooming ||
                scroll.panGestureRecognizer.state == .began ||
                scroll.panGestureRecognizer.state == .changed ||
                scroll.pinchGestureRecognizer?.state == .began ||
                scroll.pinchGestureRecognizer?.state == .changed
            }
            return !moving && ProcessInfo.processInfo.systemUptime - lastScrollMotion >= scrollSettleTime
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === tap else { return true }
            // Test at touch-down, not just on finger release. The touch used to
            // stop a moving PDF must never be considered a menu tap.
            return isStationary()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === endPan {
                guard let view, let page = view.currentPage else { return false }
                return restorationDone && document.index(for: page) == document.pageCount - 1 && view.scaleFactor <= view.scaleFactorForSizeToFit * 1.05
            }
            guard gestureRecognizer === tap else { return true }
            return isStationary()
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended, isStationary(), let view, view.bounds.width > 0 { onTap(gesture.location(in: view).x / view.bounds.width) }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // A pan/pinch must not also be interpreted as a single tap.
            if gestureRecognizer === endPan || otherGestureRecognizer === endPan { return !(gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer) }
            return !(otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Preserve PDFKit's own double-tap zoom when it supplies that gesture.
            (otherGestureRecognizer as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        }
    }
}

