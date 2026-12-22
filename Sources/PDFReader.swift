import SwiftUI
import UIKit
import PDFKit

// This is the main screen while reading, not a sheet or a sliding modal.
@MainActor
struct PDFReaderView: View {
    let item: ReaderItem
    let onClose: () -> Void
    let onPage: (Int) -> Void

    @State private var controlsVisible = true
    @State private var currentPage: Int

    init(item: ReaderItem, onClose: @escaping () -> Void, onPage: @escaping (Int) -> Void) {
        self.item = item
        self.onClose = onClose
        self.onPage = onPage
        _currentPage = State(initialValue: item.initialPage)
    }

    var body: some View {
        ZStack(alignment: .top) {
            PDFCanvas(document: item.document, initialPage: item.initialPage, onPage: { index in
                currentPage = index
                onPage(index)
            }, onTap: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    controlsVisible.toggle()
                }
            })
            .ignoresSafeArea(edges: .bottom)

            if controlsVisible {
                VStack(spacing: 5) {
                    HStack(spacing: 10) {
                        Button(action: onClose) {
                            Label("戻る", systemImage: "chevron.left")
                                .font(.body.weight(.medium))
                                .padding(.vertical, 9)
                        }
                        Spacer(minLength: 6)
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                    }
                    Text("\(currentPage + 1) / \(item.document.pageCount) ページ")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 9)
                .background(.regularMaterial)
                .transition(.opacity)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .statusBarHidden(!controlsVisible)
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
    let onPage: (Int) -> Void
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document, initialPage: initialPage, onPage: onPage, onTap: onTap)
    }

    func makeUIView(context: Context) -> RestorablePDFView {
        let view = RestorablePDFView()
        view.backgroundColor = .secondarySystemBackground
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        view.autoScales = true
        view.alpha = 0
        view.isUserInteractionEnabled = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: RestorablePDFView, context: Context) {
        context.coordinator.onPage = onPage
        context.coordinator.onTap = onTap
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
        private weak var view: RestorablePDFView?
        private var tap: UITapGestureRecognizer?
        private var scrollObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        private var lastScrollMotion: TimeInterval = -.infinity
        // A brief settling period rejects a touch that merely stops inertia,
        // even if UIScrollView has already cleared isDecelerating.
        private let scrollSettleTime: TimeInterval = 0.12
        var onPage: (Int) -> Void
        var onTap: () -> Void

        init(document: PDFDocument, initialPage: Int, onPage: @escaping (Int) -> Void, onTap: @escaping () -> Void) {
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

        func detach() {
            NotificationCenter.default.removeObserver(self)
            for observation in scrollObservations.values { observation.invalidate() }
            scrollObservations.removeAll()
            if let tap { view?.removeGestureRecognizer(tap) }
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
            guard gestureRecognizer === tap else { return true }
            return isStationary()
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended, isStationary() { onTap() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // A pan/pinch must not also be interpreted as a single tap.
            !(otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Preserve PDFKit's own double-tap zoom when it supplies that gesture.
            (otherGestureRecognizer as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        }
    }
}
