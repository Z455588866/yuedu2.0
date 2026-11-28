import AVKit
import CoreText
import os
import SwiftUI
import UIKit
import YueduCoreText
import YueduCoreTextTypography
import Accessibility

/// Where a page finds a bitmap of exactly what it would draw, rendered ahead of
/// time — nil until one is.
typealias PrerenderedPageSource = @MainActor () -> UIImage?

/// Single-page CoreText rendering view.
/// `draw(_:)` paints the page line by line (supporting CJK justified alignment);
/// `display(_:)` puts it on screen, from a bitmap drawn ahead of time when the
/// engine has one, otherwise by running `draw(_:)` there and then.
final class CoreTextPageView: UIView, UIGestureRecognizerDelegate, @MainActor UIEditMenuInteractionDelegate,
    @MainActor AXCustomContentProvider {

    /// `AXCustomContentProvider` storage. Carries 页眉／页脚 — see
    /// `refreshBarAccessibilityContent`.
    var accessibilityCustomContent: [AXCustomContent]! = []

    private static let emphasisEditMenuIdentifier = NSString(string: "CoreTextPageView.emphasis")

    /// Which CTFrame a page render draws.
    enum FrameSource {
        /// The layout's page frame: the one the live page draws, hit-tests and
        /// annotates. Main thread only.
        case layoutArtifact
        /// A frame its caller laid out from a framesetter it owns
        /// (`makePageFrame(layout:pageIndex:framesetter:)`). Renders off the main thread
        /// use one: Core Text layout objects belong to one thread at a time, and
        /// that includes every frame laid out from the same framesetter — a ruby line
        /// drawn while another frame of its framesetter is drawn elsewhere can keep a
        /// misplaced annotation for good (`CoreTextSharedLayoutConcurrencyTests`).
        case own(CTFrame)
    }

    nonisolated static func frameForRendering(
        layout: CoreTextPaginator.ChapterLayout,
        pageIndex: Int,
        source: FrameSource = .layoutArtifact
    ) -> CTFrame {
        if case .own(let frame) = source {
            return frame
        }
        if layout.pageArtifacts.indices.contains(pageIndex) {
            return layout.pageArtifacts[pageIndex].frame
        }

        // Compatibility trigger: hand-constructed ChapterLayout values in
        // tests may omit artifacts. Delete this branch when pageArtifacts
        // becomes a required initializer argument for every layout.
        return makePageFrame(layout: layout, pageIndex: pageIndex, framesetter: layout.framesetter)
    }

    /// Lays out `pageIndex` of `layout` the way the paginator laid out its artifact
    /// frame, from `framesetter`. With a framesetter built from `layout.attributedString`
    /// by `CoreTextFramesetterFactory`, the lines are the artifact's.
    nonisolated static func makePageFrame(
        layout: CoreTextPaginator.ChapterLayout,
        pageIndex: Int,
        framesetter: CoreTextChapterFramesetter
    ) -> CTFrame {
        let contentPathRect = CoreTextPaginator.coreTextContentPathRect(
            renderSize: layout.renderSize,
            contentInsets: layout.contentInsets,
            fontSize: layout.fontSize,
            writingMode: layout.writingMode
        )
        let path = CoreTextPaginator.framePath(
            contentPathRect: contentPathRect,
            floatNotch: layout.pageFloatNotches[pageIndex]
        )
        return CoreTextPaginator.makeFrame(
            framesetter: framesetter,
            range: layout.pageRanges[pageIndex],
            path: path,
            writingMode: layout.writingMode
        )
    }

    private struct InteractionContext {
        let frame: CTFrame
        let lines: [CTLine]
        let origins: [CGPoint]
        /// The lines as `drawHorizontalFrame` paints them: where taps, selection and highlights
        /// meet the glyphs in horizontal text.
        let painted: CoreTextHorizontalLineDrawer.PaintedLines
        let contentPathRect: CGRect
        let layoutSize: CGSize
        let scaleX: CGFloat
        let scaleY: CGFloat
        let writingMode: ReaderWritingMode
    }

    private var layout: CoreTextPaginator.ChapterLayout?
    private var localPageIndex: Int = 0
    private var reviewCardGlassViews: [ReviewCardGlassView] = []
    /// Where to find exactly what `draw(_:)` would paint for the configured page
    /// and bars, drawn off the main thread (`CoreTextPageEngine.prefetchPageImages`).
    /// Asked each time the page is displayed, not only when it was built: UIKit
    /// builds a neighbouring page the moment a turn lands, often before that page's
    /// render has finished. Dropped the moment the page or its bars change.
    private var prerenderedPage: PrerenderedPageSource?
    private static let displaySignposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "com.zhangruilin.yuedureader",
        category: "ReaderPerformance"
    )
    private let interactor = TextSelectionInteractor()
    private let playbackOverlay = InteractionOverlayView()
    private let interactionOverlay = InteractionOverlayView()
    private var playbackHighlight: ReaderPlaybackHighlight?
    /// Annotations in the layout's laid-out text, which is what drawing and hit-testing use.
    /// The same as `sourceAnnotations` unless 整章翻译 spliced translations into the chapter.
    private var textAnnotations: [CoreTextTextAnnotation] = []
    /// The annotations as the reader stores them, by id: what a request about an existing
    /// annotation must name, whatever pieces a translation split it into on screen.
    private var sourceAnnotations: [UUID: CoreTextTextAnnotation] = [:]
    private var annotationOverlays: [LayerKey: InteractionOverlayView] = [:]
    private let noteMarkerOverlay = NoteMarkerOverlayView()
    /// 已缩放到 view 座标的笔记圆圈，供 `handleTap` 命中判定用。
    private var noteMarkerHitTargets: [(annotationID: UUID, rect: CGRect)] = []
    private var lastOverlayBounds: CGRect = .zero
    private var latestEditMenuSourcePoint: CGPoint?

    private func annotationOverlay(for layer: CoreTextAnnotationRenderer.Layer) -> InteractionOverlayView {
        let key = LayerKey(style: layer.style, color: layer.color)
        if let existing = annotationOverlays[key] { return existing }
        let overlay = InteractionOverlayView()
        overlay.frame = bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.showsHandles = false
        addSubview(overlay)
        annotationOverlays[key] = overlay
        return overlay
    }
    private var activeDragHandle: TextSelectionHandle?
    private var activeDragEndpoint: TextSelectionEndpoint?
    private lazy var linkTapGesture: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        return tap
    }()
    private lazy var longPressGesture: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        gesture.minimumPressDuration = 0.25
        return gesture
    }()
    private lazy var selectionHandlePanGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleSelectionHandlePan(_:)))
        gesture.cancelsTouchesInView = true
        gesture.delegate = self
        return gesture
    }()

    var onInternalLinkTap: ((String) -> Void)?
    var onImageAttachmentTap: ((CoreTextPaginator.RenderedAttachment) -> Void)?
    /// Tapped text whose link is a 段评 / 本章说 `ydreview://` href. The host presents the same
    /// review sheet an image badge opens; page navigation cannot resolve these hrefs.
    var onReviewTap: ((ReaderHTMLUtilities.ReviewTarget) -> Void)?
    /// Tapped a duokan footnote marker: `(note text, marker rect in this view's coords)`. The host
    /// controller anchors an arrow popover to the rect.
    var onFootnoteTap: ((String, CGRect) -> Void)?

    private lazy var editMenuInteraction: UIEditMenuInteraction = {
        let interaction = UIEditMenuInteraction(delegate: self)
        return interaction
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .systemBackground
        addInteraction(editMenuInteraction)
        playbackOverlay.frame = bounds
        playbackOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playbackOverlay.fillColor = UIColor.systemYellow.withAlphaComponent(0.28)
        playbackOverlay.showsHandles = false
        interactionOverlay.frame = bounds
        interactionOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        interactionOverlay.fillColor = UIColor.systemYellow.withAlphaComponent(0.30)
        interactionOverlay.handleColor = UIColor(red: 0.63, green: 0.40, blue: 0.00, alpha: 1.0)
        noteMarkerOverlay.frame = bounds
        noteMarkerOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(playbackOverlay)
        // 圆圈必须叠在所有标注层之上，否则会被同一段的萤光笔填色盖掉。
        addSubview(noteMarkerOverlay)
        addSubview(interactionOverlay)
        addSubview(bookmarkRibbonView)

        addGestureRecognizer(linkTapGesture)
        addGestureRecognizer(longPressGesture)
        addGestureRecognizer(selectionHandlePanGesture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    /// Sets the chapter layout and page index to render, automatically triggering a redraw.
    /// - Parameter prerenderedPage: where to find this very page, drawn with the bars
    ///   this view has; what it returns is used instead of drawing the page again.
    func configure(
        layout: CoreTextPaginator.ChapterLayout,
        pageIndex: Int,
        fallbackBackgroundColor: UIColor = .systemBackground,
        prerenderedPage: PrerenderedPageSource? = nil
    ) {
        // The single point where content is bound to a view, so the single place that can
        // say what this page is *about* to draw. A position guard being green does not
        // mean the right text is on screen: the view holds a **copy** of the layout, so a
        // re-pagination leaves it drawing the old content at a position everyone now
        // agrees on — "位置对但画错", which no guard in this app can currently see.
        //
        // Cross-reference the character range here against the `⟐ layoutGeneration` lines
        // in the same log and a stale draw is identifiable. It is not *detectable*: that
        // needs a generation stamp on `ChapterLayout` itself, which is a change to a
        // widely constructed struct and is deliberately not in this pass.
        let range = pageIndex < layout.pageRanges.count
            ? "chars=\(layout.pageRanges[pageIndex].location)+\(layout.pageRanges[pageIndex].length)"
            : "chars=OUT_OF_RANGE"
        AppLogger.render(
            "[RenderTrace] pageView.configure spine=\(layout.spineIndex) local=\(pageIndex)"
                + " \(range) pages=\(layout.pageRanges.count) len=\(layout.attributedString.length)"
        )
        pendingAISelection = nil
        self.layout = layout
        self.localPageIndex = pageIndex
        self.prerenderedPage = prerenderedPage
        if !sourceAnnotations.isEmpty {
            textAnnotations = sourceAnnotations.values.flatMap { $0.displayed(in: layout) }
        }
        clearSelection()
        backgroundColor = layout.attributedString.length > 0
            ? layout.backgroundColor
            : fallbackBackgroundColor
        setNeedsDisplay()
        syncReviewCardGlass()
        updatePlaybackHighlightOverlay()
        refreshAccessibility()
    }

    /// One `ReviewCardGlassView` per template card with glass on this page, under every
    /// overlay; the page bitmap leaves those cards out (`ReviewCardGlassDrawing.liveViews`).
    private func syncReviewCardGlass() {
        guard let layout, localPageIndex < layout.pageRanges.count else {
            reviewCardGlassViews.forEach { $0.removeFromSuperview() }
            reviewCardGlassViews = []
            return
        }
        let cards = layout.reviewCardGlassAttachments(onPage: localPageIndex)
        while reviewCardGlassViews.count > cards.count {
            reviewCardGlassViews.removeLast().removeFromSuperview()
        }
        while reviewCardGlassViews.count < cards.count {
            let view = ReviewCardGlassView(frame: .zero)
            insertSubview(view, at: 0)
            reviewCardGlassViews.append(view)
        }
        for (view, card) in zip(reviewCardGlassViews, cards) {
            guard let image = card.reviewCardGlassImage else { continue }
            view.configure(image: image, opacity: card.opacity)
            view.frame = viewRect(forRenderRect: card.rect)
        }
    }

    func setPlaybackHighlight(_ highlight: ReaderPlaybackHighlight?) {
        playbackHighlight = highlight
        updatePlaybackHighlightOverlay()
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        sourceAnnotations = Dictionary(annotations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        textAnnotations = layout.map { layout in annotations.flatMap { $0.displayed(in: layout) } } ?? annotations
        updateAnnotationOverlay()
    }

    /// The stored range a request about `range` must name: an existing annotation's own
    /// range, or the book text a selection covers. Nil when the selection takes in a
    /// translation, which is not the book's text to highlight or note.
    private func bookRange(_ range: NSRange, annotationID: UUID? = nil) -> NSRange? {
        if let annotationID, let stored = sourceAnnotations[annotationID] { return stored.range }
        guard let layout else { return range }
        return layout.sourceRange(forDisplay: range)
    }

    /// Whether the current selection covers any translated text.
    private var selectionTouchesTranslation: Bool {
        guard let layout, let range = interactor.selectionManager.selectedRange else { return false }
        return layout.isTranslation(range)
    }

    // MARK: - Accessibility

    /// CoreText draws straight into `draw(_:)`, so without this the page is an empty
    /// `UIView` to VoiceOver: nothing to focus, and the reader's tap-zone recognizer
    /// (centre tap → menu) never fires because VoiceOver swallows the touch. Reported
    /// by a blind user who had to switch VoiceOver off to reach the reading toolbar.
    /// The page reads as one element carrying the whole page's text, mirroring how
    /// the tap zones behave: activate → menu, accessibility scroll → page turn.

    /// Routes VoiceOver-originated reader commands. Set by the paged/scroll host,
    /// which owns the same tap-zone routing these mirror.
    var onAccessibilityAction: ((TouchAction) -> Void)?

    /// RTL books (including vertical CJK) flip the physical page order, so a
    /// VoiceOver "scroll right" has to advance rather than go back.
    var accessibilityUsesRTLPageOrder = false {
        didSet {
            guard accessibilityUsesRTLPageOrder != oldValue else { return }
            refreshAccessibility()
        }
    }

    /// Plain text of the page currently drawn.
    var accessibilityPageText: String {
        guard let layout, localPageIndex < layout.pageRanges.count else { return "" }
        let pageRange = layout.pageRanges[localPageIndex]
        let clamped = NSIntersectionRange(
            NSRange(location: pageRange.location, length: pageRange.length),
            NSRange(location: 0, length: layout.attributedString.length)
        )
        guard clamped.length > 0 else { return "" }
        return layout.attributedString.attributedSubstring(from: clamped).string
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 页眉／页脚 as rotor-reachable custom content rather than extra stops.
    ///
    /// The bars are drawn into the page now, so there is no view for VoiceOver to
    /// land on — and the page is a single element whose label is the page text.
    /// Custom content keeps the bars available without putting two more swipes
    /// between the reader and the words, which is the same reason the bars were
    /// one stop each rather than one per field when they were a SwiftUI overlay.
    private func refreshBarAccessibilityContent() {
        var entries: [AXCustomContent] = []
        if let header = pageBars?.header, !header.accessibilityValue.isEmpty {
            entries.append(
                AXCustomContent(
                    label: localized(ReaderBar.header.titleKey),
                    value: header.accessibilityValue
                )
            )
        }
        if let footer = pageBars?.footer, !footer.accessibilityValue.isEmpty {
            entries.append(
                AXCustomContent(
                    label: localized(ReaderBar.footer.titleKey),
                    value: footer.accessibilityValue
                )
            )
        }
        accessibilityCustomContent = entries
    }

    /// One action per video on this page ("播放影片"), set by the page controller. The page is a
    /// single VoiceOver element whose text is drawn, so without these a VoiceOver user has no way
    /// to reach the play button a sighted reader taps.
    var mediaAccessibilityActions: [UIAccessibilityCustomAction] = [] {
        didSet { refreshAccessibility() }
    }

    private func refreshAccessibility() {
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = accessibilityPageText
        refreshBarAccessibilityContent()
        accessibilityHint = localized("点两下展开阅读工具，三指左右滑动翻页")
        accessibilityCustomActions = [
            accessibilityAction(named: localized("下一页"), action: .nextPage),
            accessibilityAction(named: localized("上一页"), action: .prevPage),
            accessibilityAction(named: localized("选单"), action: .toggleMenu),
            accessibilityAction(named: localized("目录"), action: .tableOfContents),
        ] + mediaAccessibilityActions
    }

    private func accessibilityAction(
        named name: String,
        action: TouchAction
    ) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let handler = self?.onAccessibilityAction else { return false }
            handler(action)
            return true
        }
    }

    override func accessibilityActivate() -> Bool {
        guard let onAccessibilityAction else { return false }
        onAccessibilityAction(.toggleMenu)
        return true
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard let onAccessibilityAction else { return false }
        let action: TouchAction
        switch direction {
        case .left, .up:
            action = accessibilityUsesRTLPageOrder ? .prevPage : .nextPage
        case .right, .down:
            action = accessibilityUsesRTLPageOrder ? .nextPage : .prevPage
        default:
            return false
        }
        onAccessibilityAction(action)
        return true
    }

    override var canBecomeFirstResponder: Bool { true }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard interactor.selectedTextForCopy?.isEmpty == false else { return false }
        return action == #selector(copy(_:))
            || (action == #selector(underlineSelection(_:)) && !selectionTouchesTranslation)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard interactor.selectedTextForCopy?.isEmpty == false else { return nil }
        let existingAnnotation = interactor.tappedAnnotation
        let colorActions = AnnotationColor.allCases.map { color in
            UIAction(
                title: emphasisColorName(for: color),
                image: emphasisColorImage(for: color),
                state: existingAnnotation?.style == .highlight && existingAnnotation?.color == color ? .on : .off,
                handler: { [weak self] _ in
                    guard let self else { return }
                    if self.interactor.tappedAnnotation != nil {
                        self.updateTappedAnnotation(style: .highlight, color: color)
                    } else {
                        self.toggleUnderlineSelection(removesExistingUnderline: false, style: .highlight, color: color)
                    }
                    self.clearSelection()
                }
            )
        }

        let noteMenuTitleIsEdit = (existingAnnotation ?? annotationCoveringSelection())
            .flatMap(\.note)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
        let removesExistingUnderline = existingAnnotation == nil && selectedRangeHasExactUnderline()
        let underlineAction = UIAction(
            title: localized(removesExistingUnderline ? "解除下划线" : "下划线"),
            image: UIImage(systemName: "underline"),
            state: existingAnnotation?.style == .underline || removesExistingUnderline ? .on : .off,
            handler: { [weak self] _ in
                guard let self else { return }
                if let existing = self.interactor.tappedAnnotation {
                    self.updateTappedAnnotation(style: .underline, color: existing.color)
                } else {
                    self.toggleUnderlineSelection(removesExistingUnderline: self.selectedRangeHasExactUnderline())
                }
                self.clearSelection()
            }
        )

        if configuration.identifier as? NSString == Self.emphasisEditMenuIdentifier {
            return UIMenu(children: colorActions + [underlineAction])
        }

        // AI items only with Pro (`ReaderPremiumVisibilityPolicy.showsAISelectionActions`).
        let premium = ReaderPremiumVisibilityPolicy(isProActive: SubscriptionStore.shared.isProActive)
        // A translation is not the book's text: nothing can be highlighted, noted or turned
        // into a replace rule there, and the assistant has no place in the book to cite.
        if selectionTouchesTranslation {
            let text = interactor.selectedTextForCopy ?? ""
            let lookup = premium.showsAISelectionActions && AIWordLookup.isCandidate(text)
            return UIMenu(children: suggestedActions + (lookup ? [aiSelectionAction(.lookup)] : []))
        }

        var actions = suggestedActions
        if interactor.tappedAnnotation != nil {
            actions.append(UIAction(
                title: localized("删除标注"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive,
                handler: { [weak self] _ in
                    self?.deleteTappedAnnotation()
                }
            ))
        }
        actions.append(UIAction(
            title: localized("替换"),
            image: UIImage(systemName: "eraser"),
            handler: { [weak self] _ in
                self?.requestReplaceRule()
            }
        ))
        actions.append(UIAction(
            title: localized("重点"),
            image: UIImage(systemName: "highlighter"),
            handler: { [weak self] _ in
                self?.presentEmphasisEditMenu()
            }
        ))
        // 没订阅时项目照样留著，只换成锁头：点下去 ReaderView 会开付费墙。
        // 「这一点该开编辑页还是付费墙」的判断只有 ReaderView 那一处，这里纯显示。
        let canEditNote = premium.allowsParagraphNoteEditing
        actions.append(UIAction(
            title: localized(noteMenuTitleIsEdit ? "编辑笔记" : "笔记"),
            image: UIImage(systemName: canEditNote ? "note.text" : "lock.fill"),
            handler: { [weak self] _ in
                self?.requestNoteEdit()
            }
        ))

        if premium.showsAISelectionActions {
            for action in AIReadingAction.selectionMenu(for: interactor.selectedTextForCopy ?? "") {
                actions.append(aiSelectionAction(action))
            }
        }
        return UIMenu(children: actions)
    }

    private func aiSelectionAction(_ action: AIReadingAction) -> UIAction {
        UIAction(title: action.title, image: UIImage(systemName: "sparkles")) { [weak self] _ in
            guard let self, let layout, let range = interactor.selectionManager.selectedRange,
                  range.location >= 0, NSMaxRange(range) <= layout.attributedString.length else { return }
            let displayed = layout.attributedString.string
            let stored = bookRange(range)
            let request = CoreTextAISelectionRequest(spineIndex: layout.spineIndex, range: stored ?? range,
                text: (displayed as NSString).substring(with: range), action: action,
                context: AIWordLookup.context(in: displayed, range: range), isTranslation: stored == nil)
            pendingAISelection = request
            editMenuInteraction.dismissMenu()
        }
    }

    private var pendingAISelection: CoreTextAISelectionRequest?
    /// Where 重点's colour menu opens once the selection menu it replaces has gone.
    private var pendingEmphasisSourcePoint: CGPoint?
    private var isEditMenuVisible = false

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        isEditMenuVisible = true
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        animator.addCompletion { [weak self] in
            guard let self else { return }
            isEditMenuVisible = false
            if let sourcePoint = pendingEmphasisSourcePoint {
                pendingEmphasisSourcePoint = nil
                presentEmphasisEditMenu(at: sourcePoint)
                return
            }
            guard let request = pendingAISelection else { return }
            pendingAISelection = nil
            clearSelection()
            NotificationCenter.default.post(name: .coreTextAISelectionRequested, object: self, userInfo: ["request": request])
        }
    }

    private func presentSelectionEditMenu(at sourcePoint: CGPoint) {
        latestEditMenuSourcePoint = sourcePoint
        editMenuInteraction.presentEditMenu(with: UIEditMenuConfiguration(
            identifier: nil,
            sourcePoint: sourcePoint
        ))
    }

    /// The colour menu replaces the selection menu once that one has gone: UIKit's dismissal
    /// completion opens it (`willDismissMenuFor`), not a timed delay.
    private func presentEmphasisEditMenu() {
        let sourcePoint = latestEditMenuSourcePoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard isEditMenuVisible else {
            presentEmphasisEditMenu(at: sourcePoint)
            return
        }
        pendingEmphasisSourcePoint = sourcePoint
        editMenuInteraction.dismissMenu()
    }

    private func presentEmphasisEditMenu(at sourcePoint: CGPoint) {
        editMenuInteraction.presentEditMenu(with: UIEditMenuConfiguration(
            identifier: Self.emphasisEditMenuIdentifier,
            sourcePoint: sourcePoint
        ))
    }

    private func emphasisColorName(for color: AnnotationColor) -> String {
        switch color {
        case .yellow: return localized("黄色")
        case .green: return localized("绿色")
        case .blue: return localized("蓝色")
        case .pink: return localized("粉色")
        case .orange: return localized("橙色")
        }
    }

    private func emphasisColorImage(for color: AnnotationColor) -> UIImage? {
        let size = CGSize(width: 22, height: 22)
        let swatchRect = CGRect(x: 3, y: 3, width: 16, height: 16)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let path = UIBezierPath(roundedRect: swatchRect, cornerRadius: 3)
            color.uiColor.setFill()
            path.fill()
            UIColor.separator.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 1
            path.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        configureTapPriority()
    }

    /// 标注/播放/选取 overlay 的 rects 是依 bounds 计算的。正文会在 bounds 变动时
    /// 自动 draw(rect:) 重画，但 overlay 不会，所以这里在 bounds 改变时重算它们，
    /// 避免旋转进横屏双页跨页后高亮/标注用旧 bounds 的位置而错位。
    override func layoutSubviews() {
        super.layoutSubviews()
        bookmarkRibbonView.frame = ReaderBookmarkRibbon.frame(in: bounds)
        guard bounds != lastOverlayBounds else { return }
        syncReviewCardGlass()
        lastOverlayBounds = bounds
        updateAnnotationOverlay()
        updatePlaybackHighlightOverlay()
        if let context = makeInteractionContext() {
            updateSelectionOverlay(with: context)
        }
    }

    /// 页眉／页脚 for *this* page.
    ///
    /// Held on the view rather than folded into `ChapterLayout` because it changes
    /// on a different clock: the clock field ticks every minute and the battery
    /// whenever it moves, neither of which should invalidate a pagination.
    var pageBars: ReaderPageBars? {
        didSet {
            bookmarkRibbonView.setBookmarked(pageBars?.isBookmarked ?? false, animated: true)
            // The ribbon is a view on the live page, so a bookmark coming or going
            // costs no redraw of the text.
            guard pageBars?.removingBookmarkRibbon() != oldValue?.removingBookmarkRibbon() else { return }
            prerenderedPage = nil
            setNeedsDisplay()
            refreshBarAccessibilityContent()
        }
    }

    /// The live page's ribbon; snapshots draw theirs through `pageBars`.
    private let bookmarkRibbonView = ReaderBookmarkRibbonView()

    func beginInteractiveBookmarkRibbon() {
        bookmarkRibbonView.beginInteractive()
    }

    func setInteractiveBookmarkRibbonReveal(_ reveal: CGFloat) {
        bookmarkRibbonView.setInteractiveReveal(reveal)
    }

    func endInteractiveBookmarkRibbon(isBookmarked: Bool) {
        bookmarkRibbonView.endInteractive(isBookmarked: isBookmarked)
    }

    /// Puts the page on screen as the layer's contents.
    ///
    /// When the engine drew this page ahead of time, the bitmap goes straight in and
    /// nothing is drawn here: a turn's first frame no longer waits on 10–55ms of
    /// CoreText work on the main thread. Otherwise `draw(_:)` paints it now, as it
    /// always did. An offscreen `layer.render(in:)` composites only what this has
    /// already put in the layer, so render a page that was never on screen after
    /// `layer.displayIfNeeded()`.
    ///
    /// `override` only because Swift mirrors `CALayerDelegate` onto `UIView`; UIKit
    /// does not implement `displayLayer:`, so there is no `super` to call.
    override func display(_ layer: CALayer) {
        SourcePerfTrace.span("reader.page.display", thresholdMs: 50) { displayPage(on: layer) }
    }

    private func displayPage(on layer: CALayer) {
        let size = bounds.size
        guard let layout, localPageIndex < layout.pageRanges.count,
              size.width > 0, size.height > 0 else {
            layer.contents = nil
            return
        }
        let scale = contentScaleFactor
        let image: UIImage
        let signpostID = Self.displaySignposter.makeSignpostID()
        // A prerendered page is also the page's snapshot, glass cards baked in; on screen they
        // are `reviewCardGlassViews`, so such a page draws itself.
        let hasGlassCards = !layout.reviewCardGlassAttachments(onPage: localPageIndex).isEmpty
        let prerendered = hasGlassCards ? nil : prerenderedPage?()
        if let prerendered, prerendered.size == size, prerendered.scale == scale {
            Self.displaySignposter.emitEvent("PageDisplay", id: signpostID, "source=prerendered")
            image = prerendered
        } else {
            let reason = hasGlassCards
                ? "glassCards"
                : prerenderedPage == nil ? "noSource" : (prerendered == nil ? "notReady" : "mismatch")
            let interval = Self.displaySignposter.beginInterval(
                "PageDisplay", id: signpostID,
                "source=drawn reason=\(reason, privacy: .public) size=\(Int(size.width))x\(Int(size.height))"
            )
            let format = UIGraphicsImageRendererFormat.preferred()
            format.scale = scale
            image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                draw(CGRect(origin: .zero, size: size))
            }
            Self.displaySignposter.endInterval("PageDisplay", interval)
        }
        UIView.performWithoutAnimation {
            layer.contents = image.cgImage
        }
    }

    override func draw(_ rect: CGRect) {
        guard
            let layout,
            localPageIndex < layout.pageRanges.count,
            let ctx = UIGraphicsGetCurrentContext()
        else { return }

        Self.renderPage(
            layout: layout,
            pageIndex: localPageIndex,
            in: ctx,
            bounds: bounds,
            // `bookmarkRibbonView` shows the ribbon here — see `ReaderBookmarkRibbon`.
            bars: pageBars?.removingBookmarkRibbon(),
            glassCards: .liveViews
        )
    }

    /// - Parameter bars: 页眉／页脚 drawn as part of the page.
    ///   Everything that shows a page goes through here — the live view, curl
    ///   back-pages, cover-transition snapshots, the auto-read reveal image — so
    ///   drawing the bars here is what makes them turn with the page in every
    ///   animation. A UIKit subview on the page controller would have been visible
    ///   only on the first of those four.
    /// - Parameter frameSource: `.own` for every render off the main thread.
    /// - Parameter glassCards: `.liveViews` only for the page on screen, where
    ///   `reviewCardGlassViews` draw template cards with the system's glass.
    nonisolated static func renderPage(
        layout: CoreTextPaginator.ChapterLayout,
        pageIndex: Int,
        in ctx: CGContext,
        bounds: CGRect,
        bars: ReaderPageBars? = nil,
        frameSource: FrameSource = .layoutArtifact,
        glassCards: ReviewCardGlassDrawing = .baked
    ) {
        guard pageIndex < layout.pageRanges.count else { return }

        let renderTrace = ReaderPerfTrace.begin(
            .renderPage,
            metadata: ReaderPerfMetadata(
                spineIndex: layout.spineIndex,
                characterCount: layout.pageRanges[pageIndex].length,
                pageCount: layout.pageRanges.count,
                writingMode: String(describing: layout.writingMode),
                executor: Thread.isMainThread ? "main" : "background"
            )
        )
        defer { ReaderPerfTrace.end(renderTrace) }

        let layoutSize = CGSize(
            width: max(1, layout.renderSize.width),
            height: max(1, layout.renderSize.height)
        )
        let canonicalBounds = CGRect(origin: .zero, size: layoutSize)
        let scaleX = bounds.width / layoutSize.width
        let scaleY = bounds.height / layoutSize.height

        ctx.saveGState()
        ctx.translateBy(x: bounds.minX, y: bounds.minY)
        ctx.scaleBy(x: scaleX, y: scaleY)
        // Both text and image-only EPUB pages carry the configured bars. Keeping
        // this at the shared exit also covers curl/cover snapshot rendering.
        defer {
            bars?.draw(in: canonicalBounds, context: ctx)
            ctx.restoreGState()
        }

        ctx.setFillColor(layout.backgroundColor.cgColor)
        ctx.fill(canonicalBounds)

        if let backgroundImage = layout.readerBackgroundImage ?? layout.pageBackgroundImage {
            drawPageBackground(backgroundImage, in: canonicalBounds)
        }

        if layout.pageKinds[pageIndex] == .image {
            for attachment in layout.blockAttachments[pageIndex] ?? [] {
                attachment.draw(glassCards: glassCards)
            }
            return
        }

        // Phase 1: CG geometry operations (background colors, borders) — coordinate-system independent
        let pageBlockRenderables = layout.blockRenderables[pageIndex] ?? []
        drawBlockRenderables(
            pageBlockRenderables,
            writingMode: layout.writingMode,
            in: ctx,
            boundsHeight: layoutSize.height
        )

        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: layoutSize.height)
        ctx.scaleBy(x: 1.0, y: -1.0)

        let contentPathRect = CoreTextPaginator.coreTextContentPathRect(
            renderSize: layoutSize,
            contentInsets: layout.contentInsets,
            fontSize: layout.fontSize,
            writingMode: layout.writingMode
        )
        let frame = Self.frameForRendering(layout: layout, pageIndex: pageIndex, source: frameSource)

        // Collect ranges that will be redrawn by drawBlockRenderableText so drawLines can skip them.
        let suppressedRanges = pageBlockRenderables
            .flatMap { $0.suppressesSourceText ? $0.sourceRanges : [] }
        // ── Phase 2: text rendering ──────────────────────────────────────
        // Vertical (vertical-rl): CTFrameDraw handles glyph rotation
        // and right-to-left column progression automatically.
        // Horizontal: line-by-line drawing with CJK justification,
        // paragraph gap distribution, and HR divider lines.
        if layout.writingMode.isVertical {
            RegexHighlightDecorationRenderer.drawVertical(
                frame: frame,
                attributedString: layout.attributedString,
                contentOffset: CGPoint(x: contentPathRect.minX, y: contentPathRect.minY),
                layoutHeight: layoutSize.height,
                writingMode: layout.writingMode,
                suppressedRanges: suppressedRanges,
                context: ctx
            )
            drawVerticalFrame(
                frame,
                contentOffset: CGPoint(x: contentPathRect.minX, y: contentPathRect.minY),
                suppressedRanges: suppressedRanges,
                in: ctx
            )
        } else {
            drawHorizontalFrame(
                frame,
                contentPathRect: contentPathRect,
                // The artifact's origins carry 底部对齐; hand-built test layouts have none.
                lineOrigins: layout.pageArtifacts.indices.contains(pageIndex)
                    ? layout.pageArtifacts[pageIndex].lineOrigins
                    : nil,
                attributedString: layout.attributedString,
                suppressedRanges: suppressedRanges,
                in: ctx
            )
        }

        // Phase 3: after flip-back, draw all images using UIImage.draw()
        // UIImage.draw() requires the standard UIKit environment (origin top-left, Y downward)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.translateBy(x: 0, y: -layoutSize.height)

        // 3a. Inline annotations (span.small notes). The main frame only
        // reserves their space through CTRunDelegate placeholders.
        let pageAnnotations = layout.inlineAnnotations[pageIndex] ?? []
        let pageInlineImages = layout.inlineAttachments[pageIndex] ?? []
        if !pageAnnotations.isEmpty || !pageInlineImages.isEmpty {
            CoreTextPaginator.debugVerticalLog("EPUBFLOW pageView.drawOverlays page=\(pageIndex) inlineAnnotations=\(pageAnnotations.count) inlineImages=\(pageInlineImages.count)")
        }
        drawInlineAnnotations(pageAnnotations)
        if let cells = layout.combinedUprightCells[pageIndex] {
            Self.drawCombinedUpright(cells, from: layout.attributedString, in: ctx)
        }

        // 3b. Block attachments (block images without blockRenderStyle)
        Self.drawAttachments(layout.blockAttachments[pageIndex] ?? [], glassCards: glassCards)

        // 3c. Inline attachments (inline images)
        for attachment in pageInlineImages {
            attachment.draw(glassCards: glassCards)
        }

        // 3d. Block images (decorative images with blockRenderStyle, e.g. watermarks)
        for item in pageBlockRenderables {
            if let attachment = item.imageAttachment {
                attachment.draw(glassCards: glassCards)
            }
        }

        // 3e. Explicit block text (page/card-level geometry text, independent of the main text frame)
        for item in pageBlockRenderables {
            guard let text = item.attributedText else { continue }
            let style = item.style
            drawBlockRenderableText(
                text,
                in: item.rect,
                paddingTop: style.paddingTop,
                paddingLeft: style.paddingLeft,
                paddingBottom: style.paddingBottom,
                paddingRight: style.paddingRight,
                boundsHeight: layoutSize.height,
                context: ctx
            )
        }

    }

    nonisolated static func drawAttachments(
        _ attachments: [CoreTextPaginator.RenderedAttachment],
        glassCards: ReviewCardGlassDrawing = .baked
    ) {
        for attachment in attachments {
            attachment.draw(glassCards: glassCards)
        }
    }

    /// Draws authored 縦中横 cells, in UIKit coordinates, from the laid-out string: each
    /// cell's text horizontal and centred in its em square (`CombinedUpright.line`).
    nonisolated static func drawCombinedUpright(
        _ cells: [CoreTextPaginator.RenderedCombinedUpright],
        from attributedString: NSAttributedString,
        in ctx: CGContext
    ) {
        for cell in cells where NSMaxRange(cell.range) <= attributedString.length {
            let line = CombinedUpright.line(attributedString.attributedSubstring(from: cell.range), em: cell.em)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: cell.uiRect.midX - width / 2,
                            y: cell.uiRect.minY + (cell.em + ascent - descent) / 2)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    nonisolated static func drawInlineAnnotations(
        _ annotations: [CoreTextPaginator.RenderedInlineAnnotation]
    ) {
        guard !annotations.isEmpty else { return }
        CoreTextPaginator.debugVerticalLog("EPUBFLOW drawInlineAnnotations count=\(annotations.count)")
        for (index, annotation) in annotations.enumerated() where annotation.attributedString.length > 0 {
            CoreTextPaginator.debugVerticalLog("EPUBFLOW drawInlineAnnotation[\(index)] uiRect=\(annotation.uiRect) len=\(annotation.attributedString.length) text=\"\(inlineAnnotationDebugPreview(annotation.attributedString.string, limit: 80))\"")
            drawInlineAnnotationContent(annotation.attributedString, in: annotation.uiRect)
        }
    }

    private nonisolated static func drawInlineAnnotationContent(
        _ attributedString: NSAttributedString,
        in rect: CGRect
    ) {
        let items = inlineAnnotationItems(from: attributedString)
        guard !items.isEmpty else { return }
        CoreTextPaginator.debugVerticalLog("EPUBFLOW drawInlineAnnotationContent rect=\(rect) itemCount=\(items.count) centerX=\(rect.midX) topY=\(rect.minY) maxY=\(rect.maxY)")
        drawInlineAnnotationColumn(items, centerX: rect.midX, topY: rect.minY, maxY: rect.maxY)
    }

    private struct InlineAnnotationItem {
        enum Content {
            case image(UIImage, CGSize, CGFloat)
            case text(NSAttributedString)
        }

        let content: Content
        let advance: CGFloat
    }

    private nonisolated static func inlineAnnotationItems(from attributedString: NSAttributedString) -> [InlineAnnotationItem] {
        let delegateKey = NSAttributedString.Key(kCTRunDelegateAttributeName as String)
        let nsString = attributedString.string as NSString
        var result: [InlineAnnotationItem] = []
        var index = 0

        while index < attributedString.length {
            var effectiveRange = NSRange(location: 0, length: 0)
            if let delegate = attributedString.attribute(delegateKey, at: index, effectiveRange: &effectiveRange) {
                let ctDelegate = delegate as! CTRunDelegate
                let ptr = CTRunDelegateGetRefCon(ctDelegate)
                let info = Unmanaged<ImageRunInfo>.fromOpaque(ptr).takeUnretainedValue()
                if let image = info.image {
                    result.append(InlineAnnotationItem(
                        content: .image(image, CGSize(width: info.drawWidth, height: info.drawHeight), info.opacity),
                        advance: max(1, info.width)
                    ))
                }
                index = max(index + 1, effectiveRange.location + effectiveRange.length)
                continue
            }

            let characterRange = nsString.rangeOfComposedCharacterSequence(at: index)
            let char = NSMutableAttributedString(attributedString: attributedString.attributedSubstring(from: characterRange))
            if !char.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(InlineAnnotationItem(
                    content: .text(char),
                    advance: verticalAnnotationAdvance(for: char)
                ))
            }
            index = characterRange.location + characterRange.length
        }

        return result
    }

    private nonisolated static func drawInlineAnnotationColumn(
        _ items: [InlineAnnotationItem],
        centerX: CGFloat,
        topY: CGFloat,
        maxY: CGFloat
    ) {
        var cursorY = topY
        for item in items where cursorY < maxY {
            switch item.content {
            case .image(let image, let size, let opacity):
                let y = cursorY + max(0, (item.advance - size.height) / 2)
                let imageRect = CGRect(
                    x: centerX - size.width / 2,
                    y: y,
                    width: size.width,
                    height: size.height
                )
                image.draw(in: imageRect, blendMode: .normal, alpha: opacity)
            case .text(let text):
                let drawAdvance = verticalAnnotationAdvance(for: text)
                let drawRect = CGRect(
                    x: centerX - drawAdvance / 2,
                    y: cursorY,
                    width: drawAdvance,
                    height: drawAdvance
                )
                centeredInlineAnnotationText(text).draw(with: drawRect, options: [.usesLineFragmentOrigin], context: nil)
            }
            cursorY += item.advance
        }
    }

    private nonisolated static func verticalAnnotationAdvance(for attributedString: NSAttributedString) -> CGFloat {
        RunDelegateProvider.inlineAnnotationTextAdvance(for: attributedString)
    }

    private nonisolated static func centeredInlineAnnotationText(_ attributedString: NSAttributedString) -> NSAttributedString {
        guard attributedString.length > 0 else { return attributedString }
        let mutable = NSMutableAttributedString(attributedString: RunDelegateProvider.sanitizedInlineAnnotationString(attributedString))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
        return mutable
    }

    private nonisolated static func inlineAnnotationDebugPreview(_ text: String, limit: Int) -> String {
        let normalized = text
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "\u{FFFC}", with: "OBJ")
            .replacingOccurrences(of: "\u{3000}", with: "IDEOSPACE")
        return String(normalized.prefix(limit))
    }

    // MARK: - Phase 2a: Vertical text rendering

    /// Draw a CTFrame in vertical-rl mode.
    /// CoreText handles glyph rotation and RTL column progression internally.
    nonisolated static func drawVerticalFrame(
        _ frame: CTFrame,
        contentOffset: CGPoint,
        suppressedRanges: [NSRange],
        in ctx: CGContext
    ) {
        // 縦中横 cells keep their characters in the frame; only they take the context's
        // fill colour, so a clear fill hides them, and `drawCombinedUpright` draws them
        // horizontally afterwards.
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(UIColor.clear.cgColor)
        guard !suppressedRanges.isEmpty else {
            CTFrameDraw(frame, ctx)
            return
        }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, lines.count), &origins)
        for (index, line) in lines.enumerated() {
            let range = CTLineGetStringRange(line)
            let nsRange = NSRange(location: range.location, length: max(0, range.length))
            guard !suppressedRanges.contains(where: {
                NSIntersectionRange($0, nsRange).length > 0
            }) else { continue }
            ctx.textPosition = CGPoint(
                x: contentOffset.x + origins[index].x,
                y: contentOffset.y + origins[index].y
            )
            CTLineDraw(line, ctx)
        }
    }

    // MARK: - Phase 2b: Horizontal text rendering

    /// Draw a CTFrame in horizontal mode: line-by-line with CJK justification,
    /// paragraph gap distribution, and HR divider lines.
    private nonisolated static func drawHorizontalFrame(
        _ frame: CTFrame,
        contentPathRect: CGRect,
        lineOrigins: [CGPoint]?,
        attributedString: NSAttributedString,
        suppressedRanges: [NSRange],
        in ctx: CGContext
    ) {
        CoreTextHorizontalLineDrawer.drawLines(
            of: frame,
            contentWidth: contentPathRect.width,
            contentMinX: contentPathRect.minX,
            contentMinY: contentPathRect.minY,
            lineOrigins: lineOrigins,
            attrStr: attributedString,
            suppressedRanges: suppressedRanges,
            hrDividerKey: HTMLAttributedStringBuilder.hrDividerAttribute,
            in: ctx
        )
    }

    // isCJKDominant moved to CoreTextHorizontalLineDrawer

    nonisolated static func drawBlockRenderables(
        _ renderables: [CoreTextPaginator.RenderedBlockRenderable],
        writingMode: ReaderWritingMode = .horizontal,
        in ctx: CGContext,
        boundsHeight: CGFloat
    ) {
        for item in renderables {
            if let plan = item.chapterTitlePlan {
                ChapterTitleCanvasPainter.draw(
                    plan,
                    in: item.rect,
                    writingMode: writingMode,
                    context: ctx
                )
                continue
            }
            let s = item.style
            ctx.saveGState()
            let borderRect = CGRect(
                x: item.rect.minX - s.borderLeftWidth - s.paddingLeft,
                y: item.rect.minY - s.borderTopWidth - s.paddingTop,
                width: item.rect.width + s.borderLeftWidth + s.borderRightWidth + s.paddingLeft + s.paddingRight,
                height: item.rect.height + s.borderTopWidth + s.borderBottomWidth + s.paddingTop + s.paddingBottom
            )


            let radius = min(s.borderRadius, min(borderRect.width, borderRect.height) / 2)
            let hasBorder = s.borderTopWidth > 0 || s.borderBottomWidth > 0 || s.borderLeftWidth > 0 || s.borderRightWidth > 0
            if radius > 0 {
                let path = UIBezierPath(roundedRect: borderRect, cornerRadius: radius)
                if let fillColor = s.backgroundFillColor {
                    ctx.setFillColor(fillColor.cgColor)
                    ctx.addPath(path.cgPath)
                    ctx.fillPath()
                }
                if let backgroundImage = s.backgroundImage {
                    drawBoxBackgroundImage(backgroundImage, in: ctx, rect: borderRect, radius: radius)
                }
                if hasBorder {
                    if let borderColor = s.borderTopColor ?? s.borderLeftColor ?? s.borderRightColor ?? s.borderBottomColor {
                        ctx.setStrokeColor(borderColor.cgColor)
                    } else {
                        ctx.setStrokeColor(UIColor.label.cgColor)
                    }
                    ctx.setLineWidth(s.borderTopWidth > 0 ? s.borderTopWidth : (s.borderBottomWidth > 0 ? s.borderBottomWidth : (s.borderLeftWidth > 0 ? s.borderLeftWidth : s.borderRightWidth)))
                    ctx.addPath(path.cgPath)
                    ctx.strokePath()
                }
            } else {
                if let fillColor = s.backgroundFillColor {
                    ctx.setFillColor(fillColor.cgColor)
                    ctx.fill(borderRect)
                }
                if let backgroundImage = s.backgroundImage {
                    drawBoxBackgroundImage(backgroundImage, in: ctx, rect: borderRect, radius: 0)
                }
                if s.borderTopWidth > 0 {
                    let lineW = s.borderTopWidth
                    let y = borderRect.minY + lineW / 2
                    ctx.setStrokeColor((s.borderTopColor ?? .label).cgColor)
                    ctx.setLineWidth(lineW)
                    let (bx, bw) = borderXAndWidth(for: item, borderRect: borderRect)
                    ctx.move(to: CGPoint(x: bx, y: y))
                    ctx.addLine(to: CGPoint(x: bx + bw, y: y))
                    ctx.strokePath()
                }
                if s.borderBottomWidth > 0 {
                    let lineW = s.borderBottomWidth
                    let y = borderRect.maxY - lineW / 2
                    ctx.setStrokeColor((s.borderBottomColor ?? .label).cgColor)
                    ctx.setLineWidth(lineW)
                    let (bx, bw) = borderXAndWidth(for: item, borderRect: borderRect)
                    ctx.move(to: CGPoint(x: bx, y: y))
                    ctx.addLine(to: CGPoint(x: bx + bw, y: y))
                    ctx.strokePath()
                }
                if s.borderLeftWidth > 0 {
                    let lineW = s.borderLeftWidth
                    let x = borderRect.minX + lineW / 2
                    ctx.setStrokeColor((s.borderLeftColor ?? .label).cgColor)
                    ctx.setLineWidth(lineW)
                    ctx.move(to: CGPoint(x: x, y: borderRect.minY))
                    ctx.addLine(to: CGPoint(x: x, y: borderRect.maxY))
                    ctx.strokePath()
                }
                if s.borderRightWidth > 0 {
                    let lineW = s.borderRightWidth
                    let x = borderRect.maxX - lineW / 2
                    ctx.setStrokeColor((s.borderRightColor ?? .label).cgColor)
                    ctx.setLineWidth(lineW)
                    ctx.move(to: CGPoint(x: x, y: borderRect.minY))
                    ctx.addLine(to: CGPoint(x: x, y: borderRect.maxY))
                    ctx.strokePath()
                }
            }
            // Block images are drawn uniformly in Phase 3 (after flip-back) using UIImage.draw()
            ctx.restoreGState()
        }
    }

    /// Draws a block's CSS `background-image` inside its decoration box: fixed-size centered
    /// (`background-size: 3em 3em; background-position: center`, duokan section-number frames),
    /// stretched (`100% 100%` / `cover` frame borders), or tiled (`background-repeat: repeat`
    /// textures). Runs in Phase 1, after the fill and before the border stroke — behind the text.
    private nonisolated static func drawBoxBackgroundImage(
        _ backgroundImage: HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage,
        in ctx: CGContext,
        rect: CGRect,
        radius: CGFloat
    ) {
        guard let image = backgroundImage.image, rect.width > 0.5, rect.height > 0.5 else { return }
        ctx.saveGState()
        if radius > 0 {
            ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath)
            ctx.clip()
        } else {
            ctx.clip(to: rect)
        }
        UIGraphicsPushContext(ctx)
        if backgroundImage.repeats {
            let tile = backgroundImage.size ?? image.size
            if tile.width > 0.5, tile.height > 0.5 {
                var y = rect.minY
                while y < rect.maxY {
                    var x = rect.minX
                    while x < rect.maxX {
                        image.draw(in: CGRect(x: x, y: y, width: tile.width, height: tile.height))
                        x += tile.width
                    }
                    y += tile.height
                }
            }
        } else if backgroundImage.stretches || backgroundImage.size == nil {
            image.draw(in: rect)
        } else if let size = backgroundImage.size {
            let drawSize = CGSize(
                width: min(size.width, rect.width),
                height: min(size.height, rect.height)
            )
            image.draw(in: CGRect(
                x: rect.minX + (rect.width - drawSize.width) / 2,
                y: rect.minY + (rect.height - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            ))
        }
        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    // Calculates the starting x and width for border rendering based on style.width and textAlign
    private nonisolated static func borderXAndWidth(for item: CoreTextPaginator.RenderedBlockRenderable, borderRect: CGRect? = nil) -> (CGFloat, CGFloat) {
        let rect = borderRect ?? item.rect
        let style = item.style
        guard let constrainedWidth = style.width else {
            return (rect.minX, rect.width)
        }
        let bw = min(constrainedWidth, rect.width)
        let bx: CGFloat
        switch style.textAlign {
        case .center:
            bx = rect.minX + max(0, (rect.width - bw) / 2)
        case .right:
            bx = rect.minX + max(0, rect.width - bw)
        default:
            bx = rect.minX
        }
        return (bx, bw)
    }

    nonisolated static func drawBlockRenderableText(
        _ text: NSAttributedString,
        in rect: CGRect,
        paddingTop: CGFloat,
        paddingLeft: CGFloat,
        paddingBottom: CGFloat,
        paddingRight: CGFloat,
        boundsHeight: CGFloat,
        context ctx: CGContext
    ) {
        let contentRect = CGRect(
            x: rect.minX + paddingLeft,
            y: rect.minY + paddingTop,
            width: max(1, rect.width - paddingLeft - paddingRight),
            height: max(1, rect.height - paddingTop - paddingBottom)
        )
        let framesetter = CoreTextFramesetterFactory.make(for: text)
        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: text.length),
            nil,
            CGSize(width: contentRect.width, height: .greatestFiniteMagnitude),
            nil
        )
        let measuredHeight = ceil(suggestedSize.height)
        let drawRect = CGRect(
            x: contentRect.minX,
            y: contentRect.minY + max(0, (contentRect.height - measuredHeight) / 2),
            width: contentRect.width,
            height: min(contentRect.height, measuredHeight)
        )
        let coreTextRect = CGRect(
            x: drawRect.minX,
            y: boundsHeight - drawRect.maxY,
            width: drawRect.width,
            height: drawRect.height
        )
        let path = CGPath(rect: coreTextRect, transform: nil)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: text.length),
            path,
            nil
        )

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: boundsHeight)
        ctx.scaleBy(x: 1, y: -1)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    nonisolated static func drawPageBackground(_ image: UIImage, in bounds: CGRect) {
        let drawRect = backgroundImageRect(for: image.size, in: bounds)
        image.draw(in: drawRect)
    }

    nonisolated static func backgroundImageRect(for imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let ratio = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
        return CGRect(
            x: bounds.minX + (bounds.width - size.width) / 2,
            y: bounds.minY + (bounds.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    @objc override func copy(_ sender: Any?) {
        guard let text = interactor.selectedTextForCopy, !text.isEmpty else { return }
        UIPasteboard.general.string = text
    }

    @objc private func underlineSelection(_ sender: Any?) {
        toggleUnderlineSelection(removesExistingUnderline: selectedRangeHasExactUnderline())
    }

    private func requestReplaceRule() {
        guard let selectedText = interactor.selectedTextForCopy, !selectedText.isEmpty else { return }
        NotificationCenter.default.post(
            name: .coreTextReplaceSelectionRequested,
            object: self,
            userInfo: ["request": CoreTextReplaceSelectionRequest(selectedText: selectedText)]
        )
        clearSelection()
    }

    private func toggleUnderlineSelection(removesExistingUnderline: Bool, style: AnnotationStyle = .underline, color: AnnotationColor = .yellow) {
        guard let layout,
              let range = interactor.selectionManager.selectedRange,
              range.length > 0,
              range.location >= 0,
              range.location + range.length <= layout.attributedString.length
        else { return }
        guard let stored = bookRange(range) else { return }
        let excerpt = interactor.selectedTextForCopy ?? interactor.selectionManager.selectedText(in: layout.attributedString) ?? ""
        if removesExistingUnderline {
            let (remaining, _) = AnnotationStore.removeExact(
                spineIndex: layout.spineIndex,
                range: range,
                from: textAnnotations
            )
            textAnnotations = remaining
        } else {
            let newAnnotation = CoreTextTextAnnotation(
                spineIndex: layout.spineIndex,
                range: range,
                style: style,
                color: color
            )
            let (merged, _) = AnnotationStore.merge(newAnnotation, into: textAnnotations)
            textAnnotations = merged
        }
        updateAnnotationOverlay()
        NotificationCenter.default.post(
            name: .coreTextUnderlineSelectionRequested,
            object: self,
            userInfo: [
                "request": CoreTextUnderlineSelectionRequest(
                    position: CoreTextReadingPosition(
                        spineIndex: layout.spineIndex,
                        charOffset: stored.location
                    ),
                    length: stored.length,
                    excerpt: excerpt.trimmingCharacters(in: .whitespacesAndNewlines),
                    removesExistingUnderline: removesExistingUnderline,
                    style: style,
                    color: color
                )
            ]
        )
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended,
              let layout,
              localPageIndex < layout.pageRanges.count
        else {
            return
        }

        handleTap(at: gesture.location(in: self))
    }

    private func handleTap(at point: CGPoint) {
        guard let layout,
              localPageIndex < layout.pageRanges.count
        else { return }

        // 笔记圆圈排在最前面：它画在正文之上，落在它上面的点击就是要开笔记，
        // 不该再往下走连结／图片／选字那几条路。
        if !interactor.selectionManager.hasSelection, requestNoteEditFromMarker(at: point) {
            return
        }

        if interactor.selectionManager.hasSelection {
            // If tap is on the existing selection, keep it and show menu again
            if let context = makeInteractionContext(),
               let index = stringIndex(at: point, in: context),
               let selRange = interactor.selectionManager.selectedRange,
               index >= selRange.location,
               index < selRange.location + selRange.length {
                interactor.selectedTextForCopy = interactor.selectionManager.selectedText(in: layout.attributedString)
                interactor.tappedAnnotation = AnnotationStore.annotationAt(
                    spineIndex: layout.spineIndex,
                    charOffset: index,
                    in: textAnnotations,
                    tolerance: 3
                )
                becomeFirstResponder()
                presentSelectionEditMenu(at: point)
                return
            }
            clearSelection()
            return
        }

        if let attachment = imageAttachment(at: point) {
            // A *linked* inline image (e.g. a duokan footnote marker `<a href="#note"><img/></a>`)
            // must follow its link, not open the image viewer. The attachment already carries the
            // resolved `linkHref`, so trust it directly — a 1em footnote glyph is too small to
            // reliably reverse-map a tap point back to its placeholder character.
            let renderPoint = pointInRenderCoordinates(point, layout: layout)
            if let target = attachment.linkTarget(at: renderPoint), !target.href.isEmpty {
                let href = target.href
                // Duokan footnote → anchored popover at the marker (not a page jump / bottom sheet).
                if let note = FootnoteStore.text(spineIndex: layout.spineIndex, href: href) {
                    onFootnoteTap?(note, viewRect(forRenderRect: target.rect))
                    return
                }
                // 段评 comment badge → the attachment handler (which opens the review sheet).
                // Internal-link navigation must not swallow it: the online paged reader's link
                // handler doesn't understand review hrefs, so the tap would die there.
                if ReaderHTMLUtilities.reviewTarget(fromHref: href) != nil {
                    onImageAttachmentTap?(attachment)
                    return
                }
                onInternalLinkTap?(href)
                return
            }
            // Rasterized tables are interaction surfaces, not standalone illustrations. A tap
            // outside a table link must not open a full-screen preview of the table bitmap.
            if attachment.allowsPreview {
                onImageAttachmentTap?(attachment)
            }
            return
        }

        guard let context = makeInteractionContext(),
              let index = stringIndex(at: point, in: context, snapsToNearestLine: false)
        else {
            return
        }

        // Hit-test existing annotation first
        if let annotation = AnnotationStore.annotationAt(
            spineIndex: layout.spineIndex,
            charOffset: index,
            in: textAnnotations,
            tolerance: 3
        ) {
            interactor.tappedAnnotation = annotation
            interactor.selectionManager.setSelection(range: annotation.range, maxLength: layout.attributedString.length)
            updateSelectionOverlay(with: context)
            interactor.selectedTextForCopy = interactor.selectionManager.selectedText(in: layout.attributedString)
            becomeFirstResponder()
            presentSelectionEditMenu(at: point)
            return
        }

        // Fall through to link detection
        guard let href = HTMLAttributedStringBuilder.linkHref(at: index, in: layout.attributedString) else {
            return
        }

        // A footnote whose marker is TEXT (a numeral, not the 多看 icon image)
        // gets the same anchored popover as the image marker above. It used to
        // fall through to `onInternalLinkTap`, which routed it up to the reader
        // as a bottom sheet — two presentations for one concept.
        if let note = FootnoteStore.text(spineIndex: layout.spineIndex, href: href) {
            onFootnoteTap?(note, Self.tapAnchorRect(around: point))
            return
        }

        // A review link reached through its text rather than its badge image: the same sheet
        // the image branch above opens. Page navigation cannot resolve `ydreview://`; handed
        // there, the tap only logged `link.tap unresolved` (feedback #86).
        if let review = ReaderHTMLUtilities.reviewTarget(fromHref: href) {
            onReviewTap?(review)
            return
        }

        onInternalLinkTap?(href)
    }

    /// A small box around the tap point, for anchoring a popover when the
    /// marker's own rect is not to hand. Same 12pt convention the scroll
    /// reader's `footnoteAnchor(at:)` uses, so the arrow lands identically.
    static func tapAnchorRect(around point: CGPoint) -> CGRect {
        let size: CGFloat = 12
        return CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
    }

    /// Test seam for exercising the same tap path used by the gesture recognizer.
    func debugHandleTap(at point: CGPoint) {
        handleTap(at: point)
    }

    /// Test seam for the gate in front of `debugHandleTap`: `false` is a touch the reader's
    /// tap zones receive (page turn / menu).
    func debugShouldHandleTap(at point: CGPoint) -> Bool {
        shouldHandleTap(at: point)
    }

    private func pointInRenderCoordinates(
        _ point: CGPoint,
        layout: CoreTextPaginator.ChapterLayout
    ) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return point }
        return CGPoint(
            x: (point.x - bounds.minX) * layout.renderSize.width / bounds.width,
            y: (point.y - bounds.minY) * layout.renderSize.height / bounds.height
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === linkTapGesture else { return true }
        return shouldHandleTap(at: touch.location(in: self))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === selectionHandlePanGesture {
            return interactor.selectionManager.hasSelection
                && nearestHandle(to: selectionHandlePanGesture.location(in: self)) != nil
        }
        return true
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard let layout,
              localPageIndex < layout.pageRanges.count,
              let context = makeInteractionContext(),
              let index = stringIndex(at: gesture.location(in: self), in: context)
        else {
            if gesture.state == .cancelled || gesture.state == .failed {
                clearSelection()
            }
            return
        }

        switch gesture.state {
        case .began:
            let paragraphRange = defaultSelectionRange(around: index, in: layout.attributedString)
            // Snap selection to nearby annotations
            let snappedRange = AnnotationStore.expandedSelectionRange(
                spineIndex: layout.spineIndex,
                start: paragraphRange.location,
                end: paragraphRange.location + paragraphRange.length,
                in: textAnnotations,
                tolerance: 2
            )
            // If selection is fully inside an existing annotation, mark it for edit
            interactor.tappedAnnotation = AnnotationStore.annotationFullyContaining(
                spineIndex: layout.spineIndex,
                range: snappedRange,
                in: textAnnotations
            )
            interactor.selectionManager.setSelection(range: snappedRange, maxLength: layout.attributedString.length)
            updateSelectionOverlay(with: context)
        case .ended:
            updateSelectionOverlay(with: context)
            guard interactor.selectionManager.hasSelection else { return }
            interactor.selectedTextForCopy = interactor.selectionManager.selectedText(in: layout.attributedString)
            // If no tapped annotation found yet, check if selection is on an annotation
            if interactor.tappedAnnotation == nil, let selRange = interactor.selectionManager.selectedRange {
                interactor.tappedAnnotation = AnnotationStore.annotationAt(
                    spineIndex: layout.spineIndex,
                    charOffset: selRange.location,
                    in: textAnnotations,
                    tolerance: 0
                )
            }
            becomeFirstResponder()
            let point = gesture.location(in: self)
            presentSelectionEditMenu(at: point)
        case .cancelled, .failed:
            clearSelection()
        default:
            break
        }
    }

    @objc private func handleSelectionHandlePan(_ gesture: UIPanGestureRecognizer) {
        guard interactor.selectionManager.hasSelection,
              let layout,
              localPageIndex < layout.pageRanges.count,
              let context = makeInteractionContext()
        else {
            activeDragHandle = nil
            activeDragEndpoint = nil
            return
        }

        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            activeDragHandle = nearestHandle(to: point)
            activeDragEndpoint = activeDragHandle.flatMap {
                interactor.selectionManager.endpoint(for: $0)
            }
        case .changed:
            guard let activeDragEndpoint,
                  let index = stringIndex(at: point, in: context) else { return }
            interactor.selectionManager.updateSelection(
                activeDragEndpoint,
                to: index,
                maxLength: layout.attributedString.length
            )
            // Snap to annotation boundaries
            if let selRange = interactor.selectionManager.selectedRange {
                let snapped = AnnotationStore.expandedSelectionRange(
                    spineIndex: layout.spineIndex,
                    start: selRange.location,
                    end: selRange.location + selRange.length,
                    in: textAnnotations,
                    tolerance: 3
                )
                if snapped != selRange,
                   let anchor = interactor.selectionManager.anchorIndex,
                   let focus = interactor.selectionManager.focusIndex {
                    let activeEndpointIsVisualStart = switch activeDragEndpoint {
                    case .anchor: anchor <= focus
                    case .focus: focus <= anchor
                    }
                    interactor.selectionManager.setSelection(range: snapped, maxLength: layout.attributedString.length)
                    // setSelection normalizes anchor/focus. Keep the gesture attached to
                    // the same visual boundary after annotation snapping replaces the range.
                    self.activeDragEndpoint = activeEndpointIsVisualStart ? .anchor : .focus
                }
            }
            updateSelectionOverlay(with: context)
            interactor.selectedTextForCopy = interactor.selectionManager.selectedText(in: layout.attributedString)
        case .ended:
            interactor.selectedTextForCopy = interactor.selectionManager.selectedText(in: layout.attributedString)
            if let selRange = interactor.selectionManager.selectedRange {
                interactor.tappedAnnotation = AnnotationStore.annotationFullyContaining(
                    spineIndex: layout.spineIndex,
                    range: selRange,
                    in: textAnnotations
                )
            }
            becomeFirstResponder()
            presentSelectionEditMenu(at: point)
            activeDragHandle = nil
            activeDragEndpoint = nil
        case .cancelled, .failed:
            activeDragHandle = nil
            activeDragEndpoint = nil
        default:
            break
        }
    }

    private func configureTapPriority() {
        var current: UIView? = superview
        while let view = current {
            for recognizer in view.gestureRecognizers ?? [] {
                guard recognizer !== linkTapGesture,
                      recognizer is UITapGestureRecognizer
                else { continue }
                recognizer.require(toFail: linkTapGesture)
            }
            current = view.superview
        }
    }

    /// Whether this touch belongs to the page's own content.
    ///
    /// Returning `false` drops the touch through to the reader's tap zones — page turn or
    /// menu. So a wrong `false` here does not look like a tap bug, it looks like "the page
    /// turned when I tapped my note". Nothing recorded which branch decided, which made
    /// that class of report unanswerable; `trace`, because it fires on every tap and its
    /// value is being in the flight recorder when someone says the tap did the wrong thing.
    private func shouldHandleTap(at point: CGPoint) -> Bool {
        func decide(_ verdict: Bool, _ because: String) -> Bool {
            AppLogger.render("[TapTrace] shouldHandleTap=\(verdict) because=\(because)")
            return verdict
        }

        if interactor.selectionManager.hasSelection {
            return decide(true, "hasSelection")
        }

        // 这是 linkTapGesture 收不收这个触控的闸门，回 false 就整个落到阅读器的
        // 点击区（翻页／选单）。笔记圆圈既不是连结也不是图片，不在这里宣告就永远点不到。
        if noteMarkerHitTargets.contains(where: { $0.rect.contains(point) }) {
            return decide(true, "noteMarker")
        }

        if imageAttachment(at: point) != nil {
            return decide(true, "imageAttachment")
        }

        guard let layout,
              localPageIndex < layout.pageRanges.count,
              let context = makeInteractionContext(),
              let index = stringIndex(at: point, in: context, snapsToNearestLine: false),
              HTMLAttributedStringBuilder.linkHref(at: index, in: layout.attributedString) != nil
        else {
            // Names which precondition failed, because "no link here" and "no layout at
            // all" send the touch to the same place while meaning completely different
            // things about the state of the reader.
            let because: String
            if layout == nil { because = "noLayout" }
            else if localPageIndex >= (layout?.pageRanges.count ?? 0) { because = "pageOutOfRange" }
            else if makeInteractionContext() == nil { because = "noInteractionContext" }
            else if stringIndex(at: point, in: makeInteractionContext()!, snapsToNearestLine: false) == nil {
                because = "noCharacterAtPoint"
            }
            else { because = "notALink" }
            return decide(false, because)
        }
        return true
    }

    /// Converts an attachment rect (in the layout's render coordinate space) to this view's
    /// coordinate space, so a popover can be anchored to an on-screen marker.
    func viewRect(forRenderRect rect: CGRect) -> CGRect {
        guard let layout, layout.renderSize.width > 0, layout.renderSize.height > 0 else { return rect }
        let scaleX = bounds.width / layout.renderSize.width
        let scaleY = bounds.height / layout.renderSize.height
        return CGRect(
            x: bounds.minX + rect.minX * scaleX,
            y: bounds.minY + rect.minY * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    private func imageAttachment(at point: CGPoint) -> CoreTextPaginator.RenderedAttachment? {
        guard let layout,
              localPageIndex < layout.pageRanges.count,
              layout.renderSize.width > 0,
              layout.renderSize.height > 0
        else {
            return nil
        }

        let scaleX = bounds.width / layout.renderSize.width
        let scaleY = bounds.height / layout.renderSize.height
        let attachments = (layout.inlineAttachments[localPageIndex] ?? [])
            + (layout.blockAttachments[localPageIndex] ?? [])
            + (layout.blockRenderables[localPageIndex] ?? []).compactMap(\.imageAttachment)

        return attachments.first { attachment in
            let rect = CGRect(
                x: bounds.minX + attachment.rect.minX * scaleX,
                y: bounds.minY + attachment.rect.minY * scaleY,
                width: attachment.rect.width * scaleX,
                height: attachment.rect.height * scaleY
            )
            return rect.insetBy(dx: -8, dy: -8).contains(point)
        }
    }

    private func clearSelection() {
        interactor.selectionManager.clear()
        interactor.selectedTextForCopy = nil
        interactor.tappedAnnotation = nil
        activeDragHandle = nil
        activeDragEndpoint = nil
        interactionOverlay.clearSelection()
        editMenuInteraction.dismissMenu()
    }

    private func defaultSelectionRange(around index: Int, in attributedString: NSAttributedString) -> NSRange {
        guard attributedString.length > 0 else { return NSRange(location: 0, length: 0) }
        let nsString = attributedString.string as NSString
        var range = nsString.paragraphRange(for: NSRange(location: min(max(index, 0), attributedString.length - 1), length: 0))
        // `character(at:)` returns a single UTF-16 code unit; for an emoji or non-BMP glyph
        // that is a lone surrogate half (0xD800–0xDFFF), which `UnicodeScalar(_:)` maps to nil.
        // A surrogate half is never whitespace, so treat a failed conversion as "stop trimming"
        // rather than force-unwrapping into a crash.
        while range.length > 0 {
            let first = nsString.character(at: range.location)
            guard let scalar = UnicodeScalar(first),
                  CharacterSet.whitespacesAndNewlines.contains(scalar) else { break }
            range.location += 1
            range.length -= 1
        }
        while range.length > 0 {
            let lastIndex = range.location + range.length - 1
            let last = nsString.character(at: lastIndex)
            guard let scalar = UnicodeScalar(last),
                  CharacterSet.whitespacesAndNewlines.contains(scalar) else { break }
            range.length -= 1
        }
        if range.length > 0 { return range }
        return NSRange(location: min(max(index, 0), attributedString.length - 1), length: 1)
    }

    private func nearestHandle(to point: CGPoint) -> TextSelectionHandle? {
        let hitRadius: CGFloat = 36
        let start = interactionOverlay.startHandlePoint
        let end = interactionOverlay.endHandlePoint
        let startDistance = start.map { hypot($0.x - point.x, $0.y - point.y) } ?? .greatestFiniteMagnitude
        let endDistance = end.map { hypot($0.x - point.x, $0.y - point.y) } ?? .greatestFiniteMagnitude
        let best = min(startDistance, endDistance)
        guard best <= hitRadius else { return nil }
        return startDistance <= endDistance ? .start : .end
    }

    private func makeInteractionContext() -> InteractionContext? {
        guard let layout,
              localPageIndex < layout.pageRanges.count,
              bounds.width > 0,
              bounds.height > 0
        else {
            return nil
        }

        let layoutSize = CGSize(
            width: max(1, layout.renderSize.width),
            height: max(1, layout.renderSize.height)
        )
        let contentPathRect = CoreTextPaginator.coreTextContentPathRect(
            renderSize: layoutSize,
            contentInsets: layout.contentInsets,
            fontSize: layout.fontSize,
            writingMode: layout.writingMode
        )
        let frame = Self.frameForRendering(layout: layout, pageIndex: localPageIndex)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let origins: [CGPoint]
        if layout.pageArtifacts.indices.contains(localPageIndex) {
            origins = layout.pageArtifacts[localPageIndex].lineOrigins
        } else {
            var fallbackOrigins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRangeMake(0, lines.count), &fallbackOrigins)
            origins = fallbackOrigins
        }

        return InteractionContext(
            frame: frame,
            lines: lines,
            origins: origins,
            painted: CoreTextHorizontalLineDrawer.PaintedLines(
                lines: lines, origins: origins, contentWidth: contentPathRect.width,
                attributedString: layout.attributedString
            ),
            contentPathRect: contentPathRect,
            layoutSize: layoutSize,
            scaleX: bounds.width / layoutSize.width,
            scaleY: bounds.height / layoutSize.height,
            writingMode: layout.writingMode
        )
    }

    /// - Parameter snapsToNearestLine: selection gestures (long-press, dragging a handle) take the
    ///   nearest line even from a paragraph gap or the blank under the last line, so a handle
    ///   dragged past the text keeps following it. A tap passes `false`: it counts only on a line
    ///   it landed on, give or take the same tolerance as the x axis. Snapped, a page holding
    ///   nothing but a 本章说 card claimed every tap on its blank space as the card's link, and
    ///   the page never turned (feedback #86). Vertical text already applies the tolerance to
    ///   every gesture.
    private func stringIndex(
        at point: CGPoint,
        in context: InteractionContext,
        snapsToNearestLine: Bool = true
    ) -> Int? {
        let canonical = CGPoint(
            x: (point.x - bounds.minX) / context.scaleX,
            y: (point.y - bounds.minY) / context.scaleY
        )
        if context.writingMode.isVertical {
            return verticalStringIndex(atCanonicalPoint: canonical, in: context)
        }
        // Allow small fudge for touch precision, but not the entire margin
        let tapTolerance: CGFloat = 10
        let coreY = context.layoutSize.height - canonical.y
        guard let lineIdx = nearestLineIndex(
            for: coreY,
            in: context,
            maxDistance: snapsToNearestLine ? .greatestFiniteMagnitude : tapTolerance
        ) else { return nil }

        let line = context.lines[lineIdx]
        let painted = context.painted[lineIdx]
        let lineX = context.contentPathRect.minX + painted.x

        // Check horizontal bounds: tap must be within the line's actual typographic width.
        // CTLineGetStringIndexForPosition returns the nearest character even for taps far to the right,
        // which makes blank space trigger links and blocks page-turning.
        let textEndX = lineX + painted.width
        guard canonical.x >= lineX - tapTolerance,
              canonical.x <= textEndX + tapTolerance
        else {
            return nil
        }

        let relativeX = canonical.x - lineX
        let index = painted.index(at: painted.x + max(0, relativeX))
        if index != kCFNotFound {
            return max(0, index)
        }

        let range = CTLineGetStringRange(line)
        guard range.length > 0 else { return nil }
        if relativeX <= 0 {
            return max(0, range.location)
        }
        return max(0, range.location + range.length - 1)
    }

    private func verticalStringIndex(atCanonicalPoint point: CGPoint, in context: InteractionContext) -> Int? {
        guard let lineIdx = nearestVerticalLineIndex(forCanonicalX: point.x, in: context) else { return nil }
        let line = context.lines[lineIdx]
        let lineOrigin = context.origins[lineIdx]

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let lineAdvance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let baselineX = context.contentPathRect.minX + lineOrigin.x
        let x1 = baselineX - descent
        let x2 = baselineX + ascent
        let minX = min(x1, x2)
        let maxX = max(x1, x2)
        let tapTolerance: CGFloat = 10
        guard point.x >= minX - tapTolerance,
              point.x <= maxX + tapTolerance
        else {
            return nil
        }

        let lineTopY = context.layoutSize.height - (context.contentPathRect.minY + lineOrigin.y)
        let relativeAdvance = point.y - lineTopY
        guard relativeAdvance >= -tapTolerance,
              relativeAdvance <= lineAdvance + tapTolerance
        else {
            return nil
        }

        let index = GlyphBoundary.index(line, at: max(0, min(lineAdvance, relativeAdvance)))
        if index != kCFNotFound {
            return max(0, index)
        }

        let range = CTLineGetStringRange(line)
        guard range.length > 0 else { return nil }
        if relativeAdvance <= 0 {
            return max(0, range.location)
        }
        return max(0, range.location + range.length - 1)
    }

    /// `nil` when even the nearest line is more than `maxDistance` away.
    private func nearestLineIndex(
        for coreY: CGFloat,
        in context: InteractionContext,
        maxDistance: CGFloat
    ) -> Int? {
        guard !context.lines.isEmpty else { return nil }

        var bestIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for idx in context.lines.indices {
            let line = context.lines[idx]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let baselineY = context.contentPathRect.minY + context.origins[idx].y
            let minY = baselineY - descent
            let maxY = baselineY + ascent

            if coreY >= minY && coreY <= maxY {
                return idx
            }

            let distance: CGFloat
            if coreY < minY {
                distance = minY - coreY
            } else {
                distance = coreY - maxY
            }

            if distance < bestDistance {
                bestDistance = distance
                bestIndex = idx
            }
        }

        guard bestDistance <= maxDistance else { return nil }
        return bestIndex
    }

    private func nearestVerticalLineIndex(forCanonicalX x: CGFloat, in context: InteractionContext) -> Int? {
        guard !context.lines.isEmpty else { return nil }

        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        let tapTolerance: CGFloat = 10

        for idx in context.lines.indices {
            let line = context.lines[idx]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let baselineX = context.contentPathRect.minX + context.origins[idx].x
            let x1 = baselineX - descent
            let x2 = baselineX + ascent
            let minX = min(x1, x2)
            let maxX = max(x1, x2)

            if x >= minX && x <= maxX {
                return idx
            }

            let distance = x < minX ? minX - x : x - maxX
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = idx
            }
        }

        guard bestDistance <= tapTolerance else { return nil }
        return bestIndex
    }

    private func updateSelectionOverlay(with context: InteractionContext) {
        guard let range = interactor.selectionManager.selectedRange,
              range.length > 0
        else {
            interactionOverlay.clearSelection()
            return
        }

        let rects = selectionRects(for: range, in: context)
        #if DEBUG
        AppLogger.render("[ANNOT-DIAG] SELECTION range=\(range) rects=\(rects)")
        #endif
        interactionOverlay.selectionRects = rects
        interactionOverlay.startHandlePoint = rects.first.map { CGPoint(x: $0.minX, y: $0.minY) }
        interactionOverlay.endHandlePoint = rects.last.map { CGPoint(x: $0.maxX, y: $0.maxY) }
    }

    private func updateAnnotationOverlay() {
        guard let layout,
              localPageIndex < layout.pageRanges.count,
              let context = makeInteractionContext()
        else {
            for overlay in annotationOverlays.values {
                overlay.clearSelection()
                overlay.isHidden = true
            }
            noteMarkerOverlay.markers = []
            noteMarkerHitTargets = []
            return
        }
        let pageCFRange = layout.pageRanges[localPageIndex]
        let pageRange = NSRange(location: pageCFRange.location, length: pageCFRange.length)

        let layers = CoreTextAnnotationRenderer.render(
            annotations: textAnnotations,
            spineIndex: layout.spineIndex,
            pageCharRange: pageRange,
            lines: context.lines,
            lineOrigins: context.origins,
            painted: context.painted,
            contentOffset: CGPoint(x: context.contentPathRect.minX, y: context.contentPathRect.minY),
            layoutHeight: context.layoutSize.height,
            writingMode: context.writingMode
        )

        #if DEBUG
        let annRanges = textAnnotations.filter { $0.spineIndex == layout.spineIndex }.map { $0.range }
        AppLogger.render("[ANNOT-DIAG] ANNOTATION pageRange=\(pageRange) annRanges=\(annRanges) layerRects=\(layers.map { $0.rects })")
        #endif

        // Scale rects to view coordinates
        let scaledLayers = layers.map { layer -> CoreTextAnnotationRenderer.Layer in
            let scaledRects = layer.rects.map { rect in
                CGRect(
                    x: rect.minX * context.scaleX + bounds.minX,
                    y: rect.minY * context.scaleY + bounds.minY,
                    width: rect.width * context.scaleX,
                    height: rect.height * context.scaleY
                )
            }
            return CoreTextAnnotationRenderer.Layer(rects: scaledRects, style: layer.style, color: layer.color)
        }

        // Update or create overlay for each layer
        var activeKeys = Set<LayerKey>()
        for layer in scaledLayers {
            let key = LayerKey(style: layer.style, color: layer.color)
            activeKeys.insert(key)
            let overlay = annotationOverlay(for: layer)
            overlay.frame = bounds
            overlay.apply(layer: layer, isVertical: layout.writingMode.isVertical)
        }

        // Hide unused overlays
        for (key, overlay) in annotationOverlays where !activeKeys.contains(key) {
            overlay.isHidden = true
            overlay.clearSelection()
        }

        updateNoteMarkerOverlay(pageRange: pageRange, context: context)
    }

    private func updateNoteMarkerOverlay(pageRange: NSRange, context: InteractionContext) {
        guard let layout else { return }
        let markers = CoreTextAnnotationRenderer.noteMarkers(
            annotations: textAnnotations,
            spineIndex: layout.spineIndex,
            pageCharRange: pageRange,
            lines: context.lines,
            lineOrigins: context.origins,
            painted: context.painted,
            contentOffset: CGPoint(x: context.contentPathRect.minX, y: context.contentPathRect.minY),
            layoutHeight: context.layoutSize.height,
            writingMode: context.writingMode
        )

        let scaled = markers.map { marker in
            CoreTextAnnotationRenderer.NoteMarker(
                annotationID: marker.annotationID,
                badgeRect: viewRect(forRenderRect: marker.badgeRect)
            )
        }

        noteMarkerOverlay.frame = bounds
        noteMarkerOverlay.markers = scaled
        // 标注 overlay 是后来才 addSubview 的，会盖在圆圈上面；每次更新后把圆圈拉回最上层。
        bringSubviewToFront(noteMarkerOverlay)
        noteMarkerHitTargets = scaled.map {
            ($0.annotationID, NoteMarkerGeometry.tapRect(for: $0.badgeRect))
        }
    }

    // MARK: - 笔记

    /// 点在笔记圆圈上 → 开该标注的笔记编辑页。回传是否吃掉了这次点击。
    private func requestNoteEditFromMarker(at point: CGPoint) -> Bool {
        guard !noteMarkerHitTargets.isEmpty else { return false }
        guard let hit = noteMarkerHitTargets.first(where: { $0.rect.contains(point) }),
              let annotation = textAnnotations.first(where: { $0.id == hit.annotationID })
        else { return false }
        postNoteEditRequest(for: annotation)
        return true
    }

    /// 选字选单的「笔记」。已有标注就编辑它的笔记；纯选取则把选取范围送出去，
    /// 由阅读器补上预设标注后再开编辑页。
    private func requestNoteEdit() {
        if let annotation = interactor.tappedAnnotation
            ?? annotationCoveringSelection() {
            postNoteEditRequest(for: annotation)
            clearSelection()
            return
        }

        guard let layout,
              let range = interactor.selectionManager.selectedRange,
              range.length > 0,
              range.location >= 0,
              range.location + range.length <= layout.attributedString.length
        else { return }

        guard let stored = bookRange(range) else { return }
        let excerpt = interactor.selectedTextForCopy
            ?? interactor.selectionManager.selectedText(in: layout.attributedString)
            ?? ""
        NotificationCenter.default.post(
            name: .coreTextNoteEditRequested,
            object: self,
            userInfo: [
                "request": CoreTextNoteEditRequest(
                    position: CoreTextReadingPosition(
                        spineIndex: layout.spineIndex,
                        charOffset: stored.location
                    ),
                    length: stored.length,
                    excerpt: excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            ]
        )
        clearSelection()
    }

    private func annotationCoveringSelection() -> CoreTextTextAnnotation? {
        guard let layout,
              let range = interactor.selectionManager.selectedRange,
              range.length > 0
        else { return nil }
        return AnnotationStore.annotationFullyContaining(
            spineIndex: layout.spineIndex,
            range: range,
            in: textAnnotations
        )
    }

    private func postNoteEditRequest(for annotation: CoreTextTextAnnotation) {
        guard let stored = bookRange(annotation.range, annotationID: annotation.id) else { return }
        NotificationCenter.default.post(
            name: .coreTextNoteEditRequested,
            object: self,
            userInfo: [
                "request": CoreTextNoteEditRequest(
                    position: CoreTextReadingPosition(
                        spineIndex: annotation.spineIndex,
                        charOffset: stored.location
                    ),
                    length: stored.length,
                    excerpt: annotationExcerpt(annotation),
                    existingNote: annotation.note ?? "",
                    style: annotation.style,
                    color: annotation.color
                )
            ]
        )
    }

    private func annotationExcerpt(_ annotation: CoreTextTextAnnotation) -> String {
        guard let layout else { return "" }
        let clamped = NSIntersectionRange(
            annotation.range,
            NSRange(location: 0, length: layout.attributedString.length)
        )
        guard clamped.length > 0 else { return "" }
        return layout.attributedString
            .attributedSubstring(from: clamped)
            .string
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func selectedRangeHasExactUnderline() -> Bool {
        guard let layout,
              let range = interactor.selectionManager.selectedRange,
              range.length > 0
        else { return false }
        return textAnnotations.contains {
            $0.spineIndex == layout.spineIndex && NSEqualRanges($0.range, range)
        }
    }

    private func deleteTappedAnnotation() {
        guard let annotation = interactor.tappedAnnotation,
              let stored = bookRange(annotation.range, annotationID: annotation.id) else { return }

        // 这段写过笔记：删掉标注等于一并丢掉笔记，必须先让使用者选。引擎层没有 alert，
        // 所以只送请求，实际删除由阅读器在使用者回答后执行。
        if let note = annotation.note,
           !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            NotificationCenter.default.post(
                name: .coreTextNoteDeleteRequested,
                object: self,
                userInfo: [
                    "request": CoreTextNoteDeleteRequest(
                        position: CoreTextReadingPosition(
                            spineIndex: annotation.spineIndex,
                            charOffset: stored.location
                        ),
                        length: stored.length,
                        excerpt: annotationExcerpt(annotation),
                        note: note,
                        style: annotation.style,
                        color: annotation.color
                    )
                ]
            )
            clearSelection()
            return
        }

        textAnnotations.removeAll { $0.id == annotation.id }
        updateAnnotationOverlay()
        NotificationCenter.default.post(
            name: .coreTextUnderlineSelectionRequested,
            object: self,
            userInfo: [
                "request": CoreTextUnderlineSelectionRequest(
                    position: CoreTextReadingPosition(
                        spineIndex: annotation.spineIndex,
                        charOffset: stored.location
                    ),
                    length: stored.length,
                    excerpt: interactor.selectedTextForCopy ?? "",
                    removesExistingUnderline: true,
                    style: annotation.style,
                    color: annotation.color
                )
            ]
        )
        clearSelection()
    }

    /// Recolours / restyles the tapped annotation in one pass. The old layer is
    /// removed before merging the new one, otherwise both layers coexist and the
    /// change looks like it had no effect.
    private func updateTappedAnnotation(style: AnnotationStyle, color: AnnotationColor) {
        guard var annotation = interactor.tappedAnnotation,
              layout != nil,
              let context = makeInteractionContext()
        else { return }
        annotation.style = style
        annotation.color = color
        let withoutOld = AnnotationStore.remove(annotationID: annotation.id, from: textAnnotations)
        let (merged, _) = AnnotationStore.merge(annotation, into: withoutOld)
        textAnnotations = merged
        interactor.tappedAnnotation = textAnnotations.first { $0.spineIndex == annotation.spineIndex && $0.range == annotation.range }
        updateAnnotationOverlay()
        updateSelectionOverlay(with: context)
        notifyAnnotationChange()
    }

    private func notifyAnnotationChange() {
        guard let annotation = interactor.tappedAnnotation,
              let stored = bookRange(annotation.range, annotationID: annotation.id) else { return }
        NotificationCenter.default.post(
            name: .coreTextUnderlineSelectionRequested,
            object: self,
            userInfo: [
                "request": CoreTextUnderlineSelectionRequest(
                    position: CoreTextReadingPosition(
                        spineIndex: annotation.spineIndex,
                        charOffset: stored.location
                    ),
                    length: stored.length,
                    excerpt: interactor.selectedTextForCopy ?? "",
                    removesExistingUnderline: false,
                    style: annotation.style,
                    color: annotation.color
                )
            ]
        )
    }

    private func updatePlaybackHighlightOverlay() {
        let s = GlobalSettings.shared
        guard s.ttsHighlightEnabled || playbackHighlight?.isSearchHit == true else {
            playbackOverlay.clearSelection()
            playbackOverlay.boxStyle = nil
            playbackOverlay.boxColor = nil
            playbackOverlay.fillColor = .clear
            playbackOverlay.isHidden = true
            return
        }
        guard let layout,
              let playbackHighlight,
              localPageIndex < layout.pageRanges.count
        else {
            playbackOverlay.clearSelection()
            playbackOverlay.isHidden = false
            return
        }

        let pageCFRange = layout.pageRanges[localPageIndex]
        let pageRange = NSRange(location: pageCFRange.location, length: pageCFRange.length)
        guard pageRange.location >= 0,
              pageRange.length > 0,
              pageRange.location + pageRange.length <= layout.attributedString.length
        else {
            playbackOverlay.clearSelection()
            playbackOverlay.isHidden = false
            return
        }

        // Searched in chapter coordinates, restricted to this page, so the offset the
        // reader derived from the narration unit can pick between repeated lines.
        guard let found = playbackHighlight.displayed(in: layout).occurrence(
            in: layout.attributedString.string as NSString,
            searchRange: pageRange,
            chapterIndex: layout.spineIndex
        ) else {
            playbackOverlay.clearSelection()
            playbackOverlay.isHidden = false
            return
        }

        guard let context = makeInteractionContext() else {
            playbackOverlay.clearSelection()
            playbackOverlay.isHidden = false
            return
        }
        let rects = selectionRects(for: found, in: context)
        Self.applyPlaybackStyle(for: playbackHighlight, to: playbackOverlay)
        playbackOverlay.selectionRects = rects
        playbackOverlay.startHandlePoint = nil
        playbackOverlay.endHandlePoint = nil
    }

    /// A search hit in its fixed wash, shown whatever 朗读高亮 is set to; narration in the
    /// style 朗读高亮 sets (`applyTTSPlaybackStyle`).
    static func applyPlaybackStyle(for highlight: ReaderPlaybackHighlight, to overlay: InteractionOverlayView) {
        guard highlight.isSearchHit else {
            applyTTSPlaybackStyle(to: overlay)
            return
        }
        overlay.isHidden = false
        overlay.boxStyle = nil
        overlay.boxColor = nil
        overlay.fillColor = DSUIColor.readerSearchHit
    }

    /// Reads the TTS-highlight GlobalSettings and configures an overlay's fill/box style,
    /// or clears + hides it when the TTS highlight is disabled.
    static func applyTTSPlaybackStyle(to overlay: InteractionOverlayView) {
        let s = GlobalSettings.shared
        guard s.ttsHighlightEnabled else {
            overlay.boxStyle = nil
            overlay.boxColor = nil
            overlay.fillColor = .clear
            overlay.isHidden = true
            return
        }
        overlay.isHidden = false
        if s.ttsHighlightBoxEnabled {
            overlay.boxStyle = CoreTextDialogueBox.Style(rawValue: s.ttsHighlightBoxStyleRaw) ?? .gradientPill
            overlay.boxColor = GlobalSettings.uiColor(rgbHex: s.ttsHighlightBoxColorHex)
            overlay.fillColor = GlobalSettings.uiColor(rgbHex: s.ttsHighlightColorHex).withAlphaComponent(0.28)
        } else {
            overlay.boxStyle = nil
            overlay.boxColor = nil
            overlay.fillColor = GlobalSettings.uiColor(rgbHex: s.ttsHighlightColorHex).withAlphaComponent(0.28)
        }
    }

    private func selectionRects(for range: NSRange, in context: InteractionContext) -> [CGRect] {
        let rects = CoreTextAnnotationRenderer.rects(
            forRange: range,
            lines: context.lines,
            lineOrigins: context.origins,
            painted: context.painted,
            contentOffset: CGPoint(x: context.contentPathRect.minX, y: context.contentPathRect.minY),
            layoutHeight: context.layoutSize.height,
            writingMode: context.writingMode
        )
        return rects.map { rect in
            CGRect(
                x: rect.minX * context.scaleX + bounds.minX,
                y: rect.minY * context.scaleY + bounds.minY,
                width: rect.width * context.scaleX,
                height: rect.height * context.scaleY
            )
        }
    }

    #if DEBUG
    func debugStringIndex(at point: CGPoint) -> Int? {
        guard let context = makeInteractionContext() else { return nil }
        return stringIndex(at: point, in: context)
    }

    func debugSelectionRects(for range: NSRange) -> [CGRect] {
        guard let context = makeInteractionContext() else { return [] }
        return selectionRects(for: range, in: context)
    }
    #endif

}

/// Single-page ViewController wrapping CoreTextPageView, for use with UIPageViewController.
final class CoreTextPageViewController: UIViewController, ReaderBookmarkRibbonHosting,
    UISheetPresentationControllerDelegate {
    /// 段评面板外那层透明的点击区（`installOutsideTapDismiss`）。
    private weak var reviewOutsideTapView: UIView?
    /// 当前这段评面板。关它时只认这一个对象：这页自己 `dismiss(_:)` 在它没呈现任何东西时会
    /// 沿呈现链上溯，而阅读页本身正是「被呈现的那一层」（首页与书架都用 fullScreenCover 开
    /// 阅读页），于是点一下面板外就把整本书退掉了。
    private weak var reviewSheetHost: UIViewController?
    /// 当前的段评面板（自定义覆盖层，不是系统 sheet）。
    private var reviewPanel: ReviewPanelOverlayController?
    private let pageView = CoreTextPageView()
    private(set) var globalPageIndex: Int = 0
    private(set) var coreTextReadingPosition: CoreTextReadingPosition?
    /// Composite engines have their own page sequence. Rebase presentation
    /// identity only; the displayed local page and source position stay intact.
    func rebaseGlobalPageIndex(to index: Int) { globalPageIndex = index }
    var onInternalLinkTap: ((String) -> Void)? {
        didSet {
            if isViewLoaded {
                pageView.onInternalLinkTap = onInternalLinkTap
            }
        }
    }
    /// Decides whether this page takes VoiceOver's focus when it appears; set by the
    /// paged reader's VoiceOver funnel. Without one the page never moves focus.
    weak var voiceOverFocus: ReaderPageVoiceOverFocus?
    /// VoiceOver-originated reader commands (menu, page turn, TOC) — see
    /// `CoreTextPageView.onAccessibilityAction`.
    var onAccessibilityAction: ((TouchAction) -> Void)? {
        didSet {
            if isViewLoaded {
                pageView.onAccessibilityAction = onAccessibilityAction
            }
        }
    }
    var accessibilityUsesRTLPageOrder = false {
        didSet {
            if isViewLoaded {
                pageView.accessibilityUsesRTLPageOrder = accessibilityUsesRTLPageOrder
            }
        }
    }

    /// 页眉／页脚 for the page this controller shows. Settable after `configure`
    /// so a clock tick or a battery change can refresh the bars without touching
    /// the layout.
    var pageBars: ReaderPageBars? {
        didSet {
            if isViewLoaded {
                pageView.pageBars = pageBars
            }
        }
    }

    private var pendingLayout: CoreTextPaginator.ChapterLayout?
    private var pendingLocalPage: Int = 0
    private var pendingPrerenderedPage: PrerenderedPageSource?
    private var pendingFallbackColor: UIColor = .systemBackground
    private var pendingPlaybackHighlight: ReaderPlaybackHighlight?
    private var pendingTextAnnotations: [CoreTextTextAnnotation] = []

    /// The layout/page this controller is currently showing, retained so inline video views can be
    /// (re)positioned and re-bound to their live players whenever the page is rebuilt.
    private var currentLayout: CoreTextPaginator.ChapterLayout?
    private var currentLocalPage: Int = 0
    /// Live views (video players, `<iframe>` pages) over this page's placeholders.
    private lazy var liveViews = InlineLiveViewHost(owner: self)

    func configure(
        layout: CoreTextPaginator.ChapterLayout,
        localPage: Int,
        globalPage: Int,
        readingPosition: CoreTextReadingPosition? = nil,
        fallbackBackgroundColor: UIColor = .systemBackground,
        prerenderedPage: PrerenderedPageSource? = nil
    ) {
        self.globalPageIndex = globalPage
        self.coreTextReadingPosition = readingPosition
        self.pendingFallbackColor = fallbackBackgroundColor
        self.currentLayout = layout
        self.currentLocalPage = localPage
        if isViewLoaded {
            pageView.onInternalLinkTap = onInternalLinkTap
            pageView.onAccessibilityAction = onAccessibilityAction
            pageView.accessibilityUsesRTLPageOrder = accessibilityUsesRTLPageOrder
            pageView.pageBars = pageBars
            installImageTapHandler()
            pageView.configure(
                layout: layout,
                pageIndex: localPage,
                fallbackBackgroundColor: fallbackBackgroundColor,
                prerenderedPage: prerenderedPage
            )
            pageView.setTextAnnotations(pendingTextAnnotations)
            pageView.setPlaybackHighlight(pendingPlaybackHighlight)
            syncInlineLiveViews()
        } else {
            pendingLayout = layout
            pendingLocalPage = localPage
            pendingPrerenderedPage = prerenderedPage
        }
    }

    func setPlaybackHighlight(_ highlight: ReaderPlaybackHighlight?) {
        pendingPlaybackHighlight = highlight
        guard isViewLoaded else { return }
        pageView.setPlaybackHighlight(highlight)
    }

    // MARK: ReaderBookmarkRibbonHosting

    func beginInteractiveBookmarkRibbon() {
        pageView.beginInteractiveBookmarkRibbon()
    }

    func setInteractiveBookmarkRibbonReveal(_ reveal: CGFloat) {
        pageView.setInteractiveBookmarkRibbonReveal(reveal)
    }

    func endInteractiveBookmarkRibbon(isBookmarked: Bool) {
        pageView.endInteractiveBookmarkRibbon(isBookmarked: isBookmarked)
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        pendingTextAnnotations = annotations
        guard isViewLoaded else { return }
        pageView.setTextAnnotations(annotations)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pageView.frame = view.bounds
        pageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageView.onInternalLinkTap = onInternalLinkTap
        pageView.onAccessibilityAction = onAccessibilityAction
        pageView.accessibilityUsesRTLPageOrder = accessibilityUsesRTLPageOrder
        installImageTapHandler()
        pageView.pageBars = pageBars
        view.addSubview(pageView)
        if let layout = pendingLayout {
            pageView.configure(
                layout: layout,
                pageIndex: pendingLocalPage,
                fallbackBackgroundColor: pendingFallbackColor,
                prerenderedPage: pendingPrerenderedPage
            )
            pageView.setTextAnnotations(pendingTextAnnotations)
            pageView.setPlaybackHighlight(pendingPlaybackHighlight)
            pendingLayout = nil
            pendingPrerenderedPage = nil
            syncInlineLiveViews()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep live views aligned with their (bounds-relative) attachment rects.
        liveViews.reconcile(currentLiveAttachments())
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A turn moves VoiceOver to the page that just became visible; otherwise focus
        // stays on the previous (now offscreen) page and reads nothing. Whether this
        // appearance is one is `ReaderPageVoiceOverFocus`'s call, not this page's.
        voiceOverFocus?.pageDidAppear(pageView, at: coreTextReadingPosition)
    }

    private func installImageTapHandler() {
        pageView.onFootnoteTap = { [weak self] text, sourceRect in
            self?.presentFootnotePopover(text: text, sourceRect: sourceRect)
        }
        pageView.onImageAttachmentTap = { [weak self] attachment in
            guard let self else { return }
            if let content = InlineLiveContent(attachment) {
                // Inline, in place: a video plays, an <iframe> page loads — see syncInlineLiveViews.
                self.startInline(content)
            } else if let media = attachment.mediaAttachment {
                self.presentEPUBMedia(media)
            } else if let href = attachment.linkHref,
               let target = ReaderHTMLUtilities.reviewTarget(fromHref: href) {
                self.presentReviewSheet(target: target)
            } else {
                self.presentImagePreview(for: attachment)
            }
        }
        pageView.onReviewTap = { [weak self] target in
            self?.presentReviewSheet(target: target)
        }
    }

    // MARK: - Inline live content

    /// Videos and `<iframe>` pages on the current page, paired with their on-page rect.
    private func currentLiveAttachments() -> [(content: InlineLiveContent, frame: CGRect)] {
        guard let layout = currentLayout else { return [] }
        let attachments = (layout.inlineAttachments[currentLocalPage] ?? [])
            + (layout.blockAttachments[currentLocalPage] ?? [])
        return attachments.compactMap { attachment in
            InlineLiveContent(attachment).map { ($0, attachment.rect) }
        }
    }

    /// A live view is only embedded once the reader has started its content; until then the
    /// page shows the drawn placeholder and a tap starts it. Views for content no longer on this
    /// page go, but what they showed lives on in its manager (a video keeps sounding).
    private func syncInlineLiveViews() {
        let live = currentLiveAttachments()
        pageView.mediaAccessibilityActions = live.map { item in
            let content = item.content
            return UIAccessibilityCustomAction(name: content.accessibilityActionName) { [weak self] _ in
                self?.startInline(content)
                return true
            }
        }
        liveViews.reconcile(live)
    }

    private func startInline(_ content: InlineLiveContent) {
        guard let frame = currentLiveAttachments().first(where: { $0.content.key == content.key })?.frame else { return }
        liveViews.start(content, frame: frame)
    }

    private func presentEPUBMedia(_ media: EPUBMediaAttachment) {
        let controller = UIHostingController(rootView: EPUBMediaPlayerView(media: media))
        // Play in a contained sheet rather than forcing fullscreen. AVKit's own expand control
        // (top-left arrows) still lets the user enlarge to fullscreen on demand.
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = media.kind == .video ? [.medium(), .large()] : [.medium()]
            sheet.prefersGrabberVisible = true
        }
        present(controller, animated: true)
    }

    private func presentImagePreview(for attachment: CoreTextPaginator.RenderedAttachment) {
        let controller = CoreTextImagePreviewController(attachment: attachment)
        present(controller, animated: true)
    }

    /// Presents a duokan footnote as an arrow popover anchored to its marker (multi-看 style),
    /// keeping the reader in place instead of jumping to the chapter tail.
    private func presentFootnotePopover(text: String, sourceRect: CGRect) {
        FootnotePopoverHost.present(
            text: text,
            from: self,
            sourceView: pageView,
            sourceRect: sourceRect
        )
    }

    /// Presents the book source's paragraph-review (段评) web page in a bottom sheet.
    ///
    /// Some sources don't publish a review URL — they publish a jsLib call that builds one at tap
    /// time (同人小说网 signs it with the user's shared token). Those resolve through the source's
    /// runtime first; the failure is reported rather than swallowed, because a bubble that does
    /// nothing when tapped is indistinguishable from a broken reader.
    private func presentReviewSheet(target: ReaderHTMLUtilities.ReviewTarget) {
        guard !target.requiresSourceJS else {
            Task { @MainActor in
                do {
                    let resolved = try await LegadoReviewActionRunner.shared.resolve(target)
                    self.presentReviewSheet(target: resolved)
                } catch {
                    self.presentReviewFailure(error)
                }
            }
            return
        }
        // ★ 浏览器原网页模式（forceWebPage 角色卡/彩蛋、或设置里选「显示原网页」）：
        //   照抄上游——系统 .sheet（UIPresentationController + detents + grabber），
        //   网页上方没有任何自定义手势层，配图/默认/排序等标签天然可点。
        //   native 玻璃评论模式仍走下面的 ReviewPanelOverlayController，一点不动。
        let isWebPage = LegadoReviewBrowserView.prefersWebPresentation(target: target)
        let view = LegadoReviewBrowserView(
            target: target,
            backdrop: nil,
            usesOuterGlass: true
        ) { [weak self] _ in
            self?.dismissReviewSheet()
        }
        if isWebPage {
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = .clear
            host.view.isOpaque = false
            reviewSheetHost = host
            if let sheet = host.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
                sheet.prefersEdgeAttachedInCompactHeight = true
                sheet.largestUndimmedDetentIdentifier = .large
            }
            // 关掉系统 sheet 自带的点击背景关闭：面板外点按由阅读页自己处理。
            let hostForPresent = ReviewPanelOverlayController.topPresentedViewController(in: self.view.window) ?? self
            hostForPresent.present(host, animated: true)
            return
        }

        // native 玻璃评论模式：沿用 fork 的自定义 overlay，玻璃实时采样 + 拖拽 + 左滑退出。
        // 上一张面板若还挂着（换源/连续点开），先无动画清掉，避免叠两层玻璃。
        if let stale = reviewPanel {
            stale.view.removeFromSuperview()
            stale.removeFromParent()
            reviewPanel = nil
        }
        let panel = ReviewPanelOverlayController(content: view) { [weak self] in
            self?.reviewPanel = nil
        }
        reviewPanel = panel
        let host = ReviewPanelOverlayController.topPresentedViewController(in: self.view.window) ?? self
        panel.present(in: host)
    }

    /// 点面板外收起段评面板。
    ///
    /// `largestUndimmedDetentIdentifier = .large` 把系统那层遮罩（连同它自带的「点击
    /// 关闭」）在半屏与全屏都去掉了，透明就靠这个换来；全屏也不再补白底。这里补一层透明视图垫在面板下面：它盖住整屏，
    /// 面板自己的区域仍由面板接收，落在面板外的点按才到它，于是 dismiss。比往 window 上
    /// 挂手势可靠：阅读页的翻页手势挂得更深，UIKit 会把识别机会让给它。
    private func installOutsideTapDismiss(for controller: UIViewController, isEnabled: Bool) {
        // 上一张面板留下的点击区可能还在（面板被下拉关掉时它随容器一起走，但换页、换源
        // 重新打开时不一定），先扫干净再舖新的，免得一个残留的全屏透明视图吃掉下一次点按。
        reviewOutsideTapView?.removeFromSuperview()
        reviewOutsideTapView = nil
        guard isEnabled,
              let presentation = controller.presentationController,
              let container = presentation.containerView,
              let presented = presentation.presentedView else { return }
        let veil = UIView(frame: container.bounds)
        veil.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        veil.backgroundColor = .clear
        veil.accessibilityIdentifier = "review.outsideTap"
        veil.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(reviewOutsideTapRecognized))
        )
        container.insertSubview(veil, belowSubview: presented)
        reviewOutsideTapView = veil
    }

    @objc private func reviewOutsideTapRecognized() {
        reviewOutsideTapView?.removeFromSuperview()
        reviewOutsideTapView = nil
        dismissReviewSheet()
    }

    /// 关掉当前段评面板，且只关它。
    ///
    /// 这里不能用 `dismiss(animated:)`：这页只是阅读页里的一页正文，段评面板的呈现是 UIKit
    /// 从上层发起的，这页自己的 `presentedViewController` 通常是 nil；`dismiss(_:)` 于是沿
    /// 呈现链往上走，找到的「有 presented」的祖先正是开阅读页的那个 fullScreenCover / push，
    /// 面板连同整本书一起被关掉。改成在**面板自己**身上调 dismiss —— UIKit 的规矩是「在
    /// presented 控制器上调，等于请它的 presenter 关掉它」，关掉的只有这一层。
    private func dismissReviewSheet() {
        reviewOutsideTapView?.removeFromSuperview()
        reviewOutsideTapView = nil
        // 系统 sheet 分支（浏览器原网页）：在 presented 控制器上 dismiss，只关这一层。
        if let host = reviewSheetHost {
            reviewSheetHost = nil
            host.dismiss(animated: true)
            return
        }
        // native 玻璃面板分支：自定义 overlay 的收起动画。
        reviewPanel?.dismissPanel()
    }

    /// 用户直接把面板往下拖关掉时不会走 dismissReviewSheet，这里收尾：
    /// 否则窗口级玻璃会一直挂在阅读页上，CADisplayLink 也会空转。
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        reviewOutsideTapView?.removeFromSuperview()
        reviewOutsideTapView = nil
        reviewSheetHost = nil
    }

    /// 半屏/全屏切换时 UIKit 会重建系统材质视图（`UIVisualEffectView`），
    /// 只在弹出时清一次不够；这里在每次档位变化后再清一遍，并补一帧后清算动画。
    func sheetPresentationControllerDidChangeSelectedDetentIdentifier(
        _ sheetPresentationController: UISheetPresentationController
    ) {
        clearPresentedSheetChrome()
        // 用 Task 回到主 actor，避开 Swift 6 严格并发下 GCD 闭包的隔离检查。
        Task { @MainActor [weak self] in self?.clearPresentedSheetChrome() }
    }

    private func clearPresentedSheetChrome() {
        guard let host = reviewSheetHost else { return }
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.layer.isOpaque = false
        let container = host.presentationController?.containerView
        let presented = host.presentationController?.presentedView
        Self.clearSheetChrome(container, keepingContentOf: presented)
        Self.dumpSheetChrome(container, presented: presented)
    }

    /// 把段评 sheet 的视图层级打进诊断日志。
    ///
    /// 面板背景反复是白的，而代码里所有"该透明"的地方都已设透明——只有把系统
    /// 真正挂上去的那几层（类名、背景色、透明度、是否含材质、frame）打出来，
    /// 才能确定白是来自哪一层，而不是再猜一轮。层级只在打开面板时打一次。
    private static func dumpSheetChrome(_ container: UIView?, presented: UIView?) {
        guard let container else {
            AppLogger.info("⟐ review sheet chrome: 没有 containerView")
            return
        }
        var lines: [String] = []
        func walk(_ view: UIView, depth: Int) {
            guard depth <= 9 else { return }
            let pad = String(repeating: "·", count: depth)
            let bg = view.backgroundColor.map { "\($0)" } ?? "nil"
            let isProtected = presented.map { view === $0 || $0.isDescendant(of: view) } ?? false
            let effect = view is UIVisualEffectView ? " EFFECT" : ""
            let frame = "\(Int(view.frame.origin.x)),\(Int(view.frame.origin.y)) \(Int(view.frame.width))x\(Int(view.frame.height))"
            lines.append("\(pad)\(type(of: view))\(effect) a=\(String(format: "%.2f", view.alpha)) hid=\(view.isHidden) bg=\(bg) \(frame)\(isProtected ? " [含面板]" : "")")
            for sub in view.subviews { walk(sub, depth: depth + 1) }
        }
        walk(container, depth: 0)
        AppLogger.info("⟐ review sheet chrome dump:\n" + lines.joined(separator: "\n"))
    }

    /// 把 sheet 容器上的系统材质与底色清成透明，只留内容本身。
    ///
    /// `protected` 是被呈现的面板视图（连同它自己的玻璃层）：整棵跳过。
    /// 半屏/全屏切换时 UIKit 会重建容器上的材质视图，需要再清一次；但面板
    /// 自己那层玻璃也在容器链上，旧实作递回把它 `effect = nil`，拉到 large
    /// 就变成全透明、背后正文直接透上来。现在只清系统装饰层。
    private static func clearSheetChrome(_ view: UIView?, keepingContentOf protected: UIView?) {
        guard let view else { return }
        if let protected, view === protected || view.isDescendant(of: protected) { return }
        // 这一支子树里没有面板内容 —— 是系统加的装饰（Liquid Glass 的玻璃底、
        // 变暗层、白雾材质）。iOS 26/27 的系统 sheet 背景已经不是
        // UIVisualEffectView，清 effect / 背景色全都无效，只有整支隐藏才干净。
        // 这正是「半屏玻璃正常、拉到全屏整片纯白」的根源：全屏时系统重建了
        // 这层装饰，而旧清理手段对新实现没有作用。
        if let protected, !protected.isDescendant(of: view) {
            // 整支不含面板内容的子树 = 系统装饰（Liquid Glass 玻璃底、白雾材质、
            // 变暗层）。alpha=0 比 isHidden 更彻底：系统会在档位切换时重设
            // isHidden / 重建这层，但重建出来的新视图同样会被下一帧再清一次。
            view.alpha = 0
            view.isHidden = true
            view.backgroundColor = .clear
            view.isOpaque = false
            view.layer.isOpaque = false
            return
        }
        if let effect = view as? UIVisualEffectView {
            effect.effect = nil
        }
        view.backgroundColor = .clear
        view.isOpaque = false
        view.layer.isOpaque = false
        for sub in view.subviews {
            clearSheetChrome(sub, keepingContentOf: protected)
        }
    }

    private func presentReviewFailure(_ error: Error) {
        let alert = UIAlertController(
            title: localized("段评"),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: localized("好"), style: .default))
        present(alert, animated: true)
    }
}

extension CoreTextPageViewController: PageIndexProviding {}

// MARK: - 段评面板（自定义覆盖层，不走系统 sheet）

/// 段评面板的呈现容器：**不用系统 sheet**。
///
/// 系统的 sheet 会把内容放进它自己的呈现容器，那个容器在真机上挂着一层不透明
/// 装饰（Liquid Glass 底 + 白雾），而且每次档位切换都会重建。面板里的
/// `UIVisualEffectView` 采样到的是那层白，不是阅读页 —— 这就是「半屏白、全屏
/// 更白、滑杆怎么拉都没变化」的唯一真因；往容器上做清理治不好，因为系统会重建。
///
/// 这里把面板直接挂到**阅读页自己的视图**上：同一个窗口、同一棵渲染树，玻璃
/// 采样的就是下面那张真实书页。翻页、滚动、换书都实时跟得上，半屏和全屏用的
/// 是同一块玻璃。
final class ReviewPanelOverlayController: UIViewController, UIGestureRecognizerDelegate {

    private let content: UIHostingController<LegadoReviewBrowserView>
    private let onDismiss: () -> Void

    /// 面板外的一层透明接收区：点一下就收起。
    private let dimming = UIControl()
    private let card = UIView()
    /// 玻璃本体。iOS 26+ 走系统的 Liquid Glass（`UIGlassEffect`）——它与页内段评
    /// 卡片气泡（`ReviewCardGlassView`）是同一套、同一台设备上实测能实时采样背后
    /// 书页的实现；旧的 `UIBlurEffect` 材质在这套系统上会渲染成一层实心浅色板，
    /// 采样不到书页，面板就成了白板。旧系统退回系统材质。
    private let blur = UIVisualEffectView(effect: ReviewPanelOverlayController.makeGlassEffect())
    private let tint = UIView()
    private let grabber = UIView()
    /// 顶部拖拽区：上拉全屏、下拉收起。只占把手那一带，列表照常滚动。
    private let dragArea = UIView()

    private var currentHeight: CGFloat = 0
    private var panStartHeight: CGFloat = 0
    private var isDismissing = false
    private var isAnimatingLayout = false
    private var tintLink: CADisplayLink?
    private var lastLevel: Double = -1

    /// 半屏档：约屏幕一半；全屏档：顶到安全区上方。
    private var mediumHeight: CGFloat { max(view.bounds.height * 0.52, 320) }
    private var largeHeight: CGFloat { max(view.bounds.height - view.safeAreaInsets.top - 8, mediumHeight) }

    /// 玻璃本体：保持上个成功构建（3eea09b / 070595d）的那一档不动 ——
    /// 覆盖层 + `.regular` 是「半屏/展开都是同一块实时玻璃」已经验证过的组合，
    /// 这里不改样式，只让上面那层 tint 真正跟着滑杆走。
    static func makeGlassEffect() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            return UIGlassEffect(style: .regular)
        }
        return UIBlurEffect(style: .systemUltraThinMaterial)
    }

    /// 「不透明度 / 玻璃浓淡」的唯一换算：0 = 最透、1 = 最实。
    ///
    /// 以前是 `0.7 * 滑杆 + 0.3 * 全局透明度`，全局那项默认值就把结果压在 0.3 上下，
    /// 拉滑杆只在自己那 0.7 里动，加上 tint 又封在 0.22 以内，白纸书页上白叠白，
    /// 视觉上几乎没有差别 —— 这就是「这个不透明度调节根本看不出来」。
    /// 现在滑杆占 0.85、全局只做微调，下游 tint 用满量程 0~1。
    static func glassLevel(sheet: Double, globalTransparency: Double) -> Double {
        let s = min(max(sheet, 0), 1)
        let g = 1 - min(max(globalTransparency, 0), 1)
        return min(max(0.85 * s + 0.15 * g, 0), 1)
    }

    static var currentGlassLevel: Double {
        let settings = GlobalSettings.shared
        return glassLevel(
            sheet: settings.reviewSheetOpacity,
            globalTransparency: settings.interfaceGlassTransparency
        )
    }

    init(content: LegadoReviewBrowserView, onDismiss: @escaping () -> Void) {
        self.content = UIHostingController(rootView: content)
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimming.backgroundColor = .clear
        dimming.accessibilityIdentifier = "review.outsideTap"
        dimming.addTarget(self, action: #selector(handleTapOutside), for: .touchUpInside)
        view.addSubview(dimming)

        card.backgroundColor = .clear
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        // 不裁 card：给玻璃的祖先加 masksToBounds 会让 UIVisualEffectView 失去
        // 背景采样（这是「一块死白」最经典的成因）。圆角由玻璃自己和内容层各自裁。
        card.layer.masksToBounds = false
        view.addSubview(card)

        blur.isUserInteractionEnabled = false
        card.addSubview(blur)

        tint.isUserInteractionEnabled = false
        card.addSubview(tint)

        addChild(content)
        content.view.backgroundColor = .clear
        content.view.isOpaque = false
        content.view.layer.isOpaque = false
        content.view.layer.cornerRadius = 22
        content.view.layer.cornerCurve = .continuous
        content.view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        content.view.layer.masksToBounds = true
        card.addSubview(content.view)
        content.didMove(toParent: self)

        grabber.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.45)
        grabber.layer.cornerRadius = 2.5
        card.addSubview(grabber)

        dragArea.backgroundColor = .clear
        card.addSubview(dragArea)
        dragArea.addGestureRecognizer(
            UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        )
        dragArea.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(toggleDetent))
        )
        // 按住面板向左滑退出：挂在整块 card 上， delegate 里只放行横向占优的手势。
        card.addGestureRecognizer(swipeOffPan)
    }

    /// 挂到阅读页视图上，从底部升到半屏。
    func present(in parent: UIViewController) {
        parent.addChild(self)
        view.frame = parent.view.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.view.addSubview(view)
        didMove(toParent: parent)

        currentHeight = 0
        layoutCard(height: 0)
        isAnimatingLayout = true
        UIView.animate(withDuration: 0.36, delay: 0,
                       usingSpringWithDamping: 0.88, initialSpringVelocity: 0.25,
                       options: [.curveEaseOut]) {
            self.currentHeight = self.mediumHeight
            self.layoutCard(height: self.mediumHeight)
        } completion: { _ in
            self.isAnimatingLayout = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            logDiagnostics(tag: "presented")
            try? await Task.sleep(for: .seconds(1))
            logDiagnostics(tag: "settled")
        }
    }

    /// 一次诊断：把这层玻璃与内容树的实况写进日志，用户导出后就能定位
    /// 「白到底来自哪一层」，不用再靠截图猜。
    private func logDiagnostics(tag: String) {
        guard view.window != nil else { return }
        let effect = blur.effect.map { "\(type(of: $0))" } ?? "nil"
        var lines: [String] = []
        lines.append("tag=\(tag) effect=\(effect) blurAlpha=\(String(format: "%.2f", blur.alpha)) card=\(Int(card.frame.width))x\(Int(card.frame.height))@\(Int(card.frame.origin.y)) tint=\(tint.backgroundColor.map { "\($0)" } ?? "nil")")
        var count = 0
        func walk(_ node: UIView, depth: Int) {
            guard depth <= 8, count < 26 else { return }
            let bg = node.backgroundColor
            let alpha = bg?.cgColor.alpha ?? 0
            let isEffect = node is UIVisualEffectView
            if alpha > 0.5 || isEffect {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                _ = bg?.getRed(&r, green: &g, blue: &b, alpha: &a)
                let frame = "\(Int(node.frame.width))x\(Int(node.frame.height))"
                let pad = String(repeating: "·", count: depth)
                lines.append("\(pad)\(type(of: node))\(isEffect ? " EFFECT" : "") bg=\(String(format: "%.2f/%.2f/%.2f a%.2f", r, g, b, a)) \(frame) op=\(node.isOpaque)")
                count += 1
            }
            for sub in node.subviews { walk(sub, depth: depth + 1) }
        }
        walk(content.view, depth: 1)
        AppLogger.info("⟐ review overlay glass:\n" + lines.joined(separator: "\n"))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard tintLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tickTint))
        link.add(to: .main, forMode: .common)
        tintLink = link
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        tintLink?.invalidate()
        tintLink = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimming.frame = view.bounds
        // 动画进行中不要重设 frame，否则会把动画直接掐到终点；左滑跟手中同理。
        guard !isAnimatingLayout, !isSwipeTracking, currentHeight > 0 else { return }
        currentHeight = min(currentHeight, largeHeight)
        layoutCard(height: currentHeight)
    }

    private func layoutCard(height: CGFloat) {
        let maxHeight = view.bounds.height
        let clamped = min(max(height, 0), maxHeight)
        card.frame = CGRect(x: 0, y: maxHeight - clamped, width: view.bounds.width, height: clamped)
        card.isHidden = clamped < 1
        blur.frame = card.bounds
        if #available(iOS 26.0, *) {
            blur.cornerConfiguration = .corners(radius: .fixed(22))
        } else {
            blur.layer.cornerRadius = 22
            blur.layer.cornerCurve = .continuous
            blur.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            blur.clipsToBounds = true
        }
        tint.frame = card.bounds
        content.view.frame = card.bounds
        grabber.frame = CGRect(x: (card.bounds.width - 36) / 2, y: 6, width: 36, height: 5)
        dragArea.frame = CGRect(x: 0, y: 0, width: card.bounds.width, height: 44)
        applyTint()
    }

    @objc private func tickTint() {
        applyTint()
    }

    /// 玻璃浓淡跟「外观 › 界面效果」的滑杆走；玻璃本体样式不动，
    /// 浓淡全部由这层膜承担，且是**满量程**：level 0 → 完全透明（裸玻璃），
    /// level 1 → 纯白/纯黑（最实）。中间线性，拉到哪就是哪，不再压缩到 0.4 封顶。
    private func applyTint() {
        let level = ReviewPanelOverlayController.currentGlassLevel
        guard abs(level - lastLevel) > 0.001 || tint.backgroundColor == nil else { return }
        lastLevel = level
        // 绝不给 UIVisualEffectView 设 alpha：透明度小于 1 时系统会停止绘制玻璃
        // 本身，只留一层底色 —— 看上去就是「一块死白」。浓淡全部交给上面这层膜。
        blur.alpha = 1
        let dark = traitCollection.userInterfaceStyle == .dark
        if level <= 0.001 {
            // 最透端就是裸玻璃，那层膜一点都不要。
            tint.backgroundColor = .clear
        } else {
            tint.backgroundColor = (dark ? UIColor.black : UIColor.white)
                .withAlphaComponent(min(level, 1))
        }
    }

    @objc private func handleTapOutside() {
        dismissPanel()
    }

    /// 点一下把手在半屏 / 全屏之间切换。
    @objc private func toggleDetent() {
        let target = currentHeight >= (mediumHeight + largeHeight) / 2 ? mediumHeight : largeHeight
        currentHeight = target
        isAnimatingLayout = true
        UIView.animate(withDuration: 0.32, delay: 0,
                       usingSpringWithDamping: 0.9, initialSpringVelocity: 0.2) {
            self.layoutCard(height: target)
        } completion: { _ in
            self.isAnimatingLayout = false
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view).y
        switch gesture.state {
        case .began:
            panStartHeight = currentHeight
        case .changed:
            // 拖动中直接跟手，不做动画。
            let proposed = panStartHeight - translation
            currentHeight = min(max(proposed, 60), largeHeight)
            layoutCard(height: currentHeight)
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: view).y
            if currentHeight < mediumHeight * 0.8 || velocity > 1100 {
                dismissPanel()
                return
            }
            let target = (currentHeight > (mediumHeight + largeHeight) / 2 || velocity < -700)
                ? largeHeight
                : mediumHeight
            currentHeight = target
            isAnimatingLayout = true
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.92, initialSpringVelocity: 0.2) {
                self.layoutCard(height: target)
            } completion: { _ in
                self.isAnimatingLayout = false
            }
        default:
            break
        }
    }

    func dismissPanel(swipeOff: Bool = false) {
        guard !isDismissing else { return }
        isDismissing = true
        tintLink?.invalidate()
        tintLink = nil
        isAnimatingLayout = true
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn]) {
            if swipeOff {
                // 左滑退出：面板整体滑出屏幕左缘，而不是向下收。
                self.card.frame.origin.x = -self.view.bounds.width
                self.card.alpha = 0
            } else {
                self.layoutCard(height: 0)
            }
            self.dimming.alpha = 0
        } completion: { _ in
            self.card.alpha = 1
            self.isAnimatingLayout = false
            self.willMove(toParent: nil)
            self.view.removeFromSuperview()
            self.removeFromParent()
            self.onDismiss()
        }
    }

    // MARK: 按住面板向左滑退出

    /// 按住面板向左滑退出面板。挂在整块 card 上：列表的竖向滚动（UIScrollView 的
    /// pan）与这里的横向手势互不抢——竖向动先到，横向手势识别失败照常滚动；
    /// 横向动先到，这里接管并退出。顶部拖拽区的竖向 pan 也一样互斥。
    private lazy var swipeOffPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSwipeOffPan(_:)))
        pan.delegate = self
        return pan
    }()

    private var swipeOffStartX: CGFloat = 0
    /// 左滑跟手中：布局回调不要重设 card 的 frame，否则横移会被弹回。
    private var isSwipeTracking = false

    /// 只接「向左、且横向明显占优」的手势；其余（竖向拖高度、列表滚动）一律不接。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === swipeOffPan, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let translation = pan.translation(in: view)
        let velocity = pan.velocity(in: view)
        // 横向位移占优且朝左（也放行快速左甩），竖向的一律让给拖拽与滚动。
        return translation.x < 0 && (abs(translation.x) > abs(translation.y) * 1.5 || velocity.x < -900)
    }

    @objc private func handleSwipeOffPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            swipeOffStartX = card.frame.origin.x
            isSwipeTracking = true
        case .changed:
            let translation = gesture.translation(in: view).x
            // 只跟手往左，不往右越过头。
            let offsetX = min(0, translation)
            card.frame.origin.x = swipeOffStartX + offsetX
            dimming.alpha = max(0, 1 + offsetX / max(view.bounds.width, 1))
        case .ended, .cancelled:
            isSwipeTracking = false
            let translation = gesture.translation(in: view).x
            let velocity = gesture.velocity(in: view).x
            if translation < -80 || velocity < -600 {
                dismissPanel(swipeOff: true)
            } else {
                // 没到位：弹回原位，面板继续留着。
                isAnimatingLayout = true
                UIView.animate(withDuration: 0.28, delay: 0,
                               usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3) {
                    self.card.frame.origin.x = 0
                    self.dimming.alpha = 1
                } completion: { _ in
                    self.isAnimatingLayout = false
                }
            }
        default:
            break
        }
    }

    /// 阅读器的最外层控制器：沿 presented 链走到头。段评面板挂在这里——它盖得住
    /// 阅读器的一切 SwiftUI 层级（底部栏菜单），也不再垫在翻页容器的子树里被
    /// 翻页点击分区手势连按带收（点面板=收面板+呼菜单的老毛病）。
    static func topPresentedViewController(in window: UIWindow?) -> UIViewController? {
        guard let window else { return nil }
        var top = window.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

// MARK: - 从 SwiftUI 挂载段评覆盖层

/// 段评面板的 SwiftUI 入口：`reviewTarget` 一有值，就在**窗口最上层**挂一块
/// 覆盖层，而不是 `.sheet`。
///
/// 为什么不能用 `.sheet`：系统 sheet 的呈现容器在 iOS 26/27 上挂着一层不透明的
/// Liquid Glass 底。半屏还看得过去，拉到全屏整片渲染成纯白（实测 254,254,254），
/// 面板里的玻璃采样到的就是那层白。清理治不好——系统每次档位切换都会重建它。
/// 覆盖层直接挂在阅读页自己的视图上：同一个窗口、同一棵渲染树，玻璃采样的就是
/// 下面那张真实书页，半屏和全屏是同一块玻璃。
struct ReviewPanelOverlayPresenter: UIViewControllerRepresentable {
    let target: ReaderHTMLUtilities.ReviewTarget
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> ReviewPanelOverlayAnchor {
        let anchor = ReviewPanelOverlayAnchor()
        anchor.target = target
        anchor.onDismiss = onDismiss
        return anchor
    }

    func updateUIViewController(_ anchor: ReviewPanelOverlayAnchor, context: Context) {
        anchor.target = target
        anchor.onDismiss = onDismiss
        anchor.presentIfNeeded()
    }

    static func dismantleUIViewController(_ anchor: ReviewPanelOverlayAnchor, coordinator: Void) {
        anchor.tearDown()
    }
}

final class ReviewPanelOverlayAnchor: UIViewController {
    var target: ReaderHTMLUtilities.ReviewTarget?
    var onDismiss: (() -> Void)?

    private weak var panel: ReviewPanelOverlayController?
    private var attempts = 0

    override func loadView() {
        let holder = UIView(frame: .zero)
        holder.isUserInteractionEnabled = false
        holder.backgroundColor = .clear
        view = holder
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        presentIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentIfNeeded()
    }

    func presentIfNeeded() {
        guard panel == nil else { return }
        guard let target else { return }
        guard let window = view.window else {
            // 视图刚进树时 window 还是 nil：隔一帧再试，别把面板丢掉。
            guard attempts < 24 else { return }
            attempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.presentIfNeeded()
            }
            return
        }
        guard let host = Self.topViewController(in: window) else { return }
        let content = LegadoReviewBrowserView(
            target: target,
            backdrop: nil,
            usesOuterGlass: true
        ) { [weak self] _ in
            self?.onDismiss?()
        }
        let panel = ReviewPanelOverlayController(content: content) { [weak self] in
            self?.panel = nil
            self?.onDismiss?()
        }
        self.panel = panel
        AppLogger.info("⟐ review overlay attach | host=\(type(of: host))")
        panel.present(in: host)
    }

    /// SwiftUI 把这块桥接视图移出视图树了（`reviewTarget` 被置空）：面板跟着收。
    func tearDown() {
        panel?.dismissPanel()
        panel = nil
    }

    /// 沿 presented 链找到真正盖在最上面的控制器——阅读页通常是被 present 出来的，
    /// 挂在根控制器上会被它整个盖住。实现移到了 `ReviewPanelOverlayController.topPresentedViewController`，
    /// 两条挂载路径（SwiftUI 入口与书源页面的 UIKit 入口）共用同一个挂载点。
    private static func topViewController(in window: UIWindow) -> UIViewController? {
        ReviewPanelOverlayController.topPresentedViewController(in: window)
    }
}

final class CoreTextImagePreviewController: UIViewController, UIScrollViewDelegate {
    private let attachment: CoreTextPaginator.RenderedAttachment
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()

    init(attachment: CoreTextPaginator.RenderedAttachment) {
        self.attachment = attachment
        super.init(nibName: nil, bundle: nil)
        coversFullScreen()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        view.addSubview(scrollView)

        imageView.image = attachment.image
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = attachment.alt ?? attachment.sourceHref ?? "Image"
        scrollView.addSubview(imageView)

        let closeButton = UIButton(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        closeButton.layer.cornerRadius = 18
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            closeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImageView()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
    }

    private func layoutImageView() {
        let boundsSize = scrollView.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }
        let imageSize = attachment.image.size
        let scale = min(
            boundsSize.width / max(imageSize.width, 1),
            boundsSize.height / max(imageSize.height, 1)
        )
        let fittedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        imageView.frame = CGRect(origin: .zero, size: fittedSize)
        scrollView.contentSize = fittedSize
        centerImageView()
    }

    private func centerImageView() {
        let boundsSize = scrollView.bounds.size
        let frame = imageView.frame
        let x = max((boundsSize.width - frame.width) / 2, 0)
        let y = max((boundsSize.height - frame.height) / 2, 0)
        imageView.center = CGPoint(
            x: frame.width / 2 + x,
            y: frame.height / 2 + y
        )
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }

        let point = recognizer.location(in: imageView)
        let zoomScale = min(scrollView.maximumZoomScale, 2.5)
        let width = scrollView.bounds.width / zoomScale
        let height = scrollView.bounds.height / zoomScale
        let rect = CGRect(
            x: point.x - width / 2,
            y: point.y - height / 2,
            width: width,
            height: height
        )
        scrollView.zoom(to: rect, animated: true)
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
extension CoreTextPageViewController: CoreTextReadingPositionProviding {}

/// Mirrored back of the same logical page for UIKit's double-sided curl.
final class PageBackViewController: UIViewController {
    let virtualIndex: Int
    let logicalPageIndex: Int
    let globalPageIndex: Int
    let coreTextReadingPosition: CoreTextReadingPosition?

    private let pageBackgroundColor: UIColor
    private let renderedPageImage: UIImage?
    private let imageView = UIImageView()

    init(
        virtualIndex: Int,
        logicalPageIndex: Int,
        globalPageIndex: Int,
        backgroundColor: UIColor,
        renderedPageImage: UIImage?,
        readingPosition: CoreTextReadingPosition? = nil
    ) {
        self.virtualIndex = virtualIndex
        self.logicalPageIndex = logicalPageIndex
        self.globalPageIndex = globalPageIndex
        self.coreTextReadingPosition = readingPosition
        self.pageBackgroundColor = backgroundColor
        self.renderedPageImage = renderedPageImage
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = backgroundColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pageBackgroundColor
        view.isOpaque = true

        if let renderedPageImage {
            imageView.image = renderedPageImage
            imageView.contentMode = .scaleToFill
            imageView.clipsToBounds = true
            imageView.frame = view.bounds
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.transform = CGAffineTransform(scaleX: -1, y: 1)
            view.addSubview(imageView)
        }

        view.accessibilityElementsHidden = true
    }
}

extension PageBackViewController: PageIndexProviding {}
extension PageBackViewController: CoreTextReadingPositionProviding {}

/// Placeholder ViewController shown when a chapter's layout has not yet been computed (displays chapter title + loading indicator).
final class PlaceholderPageViewController: UIViewController {
    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private(set) var globalPageIndex: Int
    private(set) var coreTextReadingPosition: CoreTextReadingPosition?
    func rebaseGlobalPageIndex(to index: Int) { globalPageIndex = index }
    /// VoiceOver-originated reader commands — see `configureAccessibility`.
    var onAccessibilityAction: ((TouchAction) -> Void)?
    /// See `CoreTextPageViewController.voiceOverFocus`.
    weak var voiceOverFocus: ReaderPageVoiceOverFocus?

    private let themeBackgroundColor: UIColor
    private let themeTextColor: UIColor
    /// The reader background artwork, when one is set. A laid-out page draws it
    /// itself (`CoreTextPageView.draw`), so without it here the 载入中 page was the
    /// one surface in the book still painted a flat colour.
    private let readerBackgroundImage: UIImage?

    init(
        chapterTitle: String = "",
        globalPage: Int = 0,
        readingPosition: CoreTextReadingPosition? = nil,
        themeBackgroundColor: UIColor = .systemBackground,
        themeTextColor: UIColor = .label,
        readerBackgroundImage: UIImage? = nil
    ) {
        self.globalPageIndex = globalPage
        self.coreTextReadingPosition = readingPosition
        self.themeBackgroundColor = themeBackgroundColor
        self.themeTextColor = themeTextColor
        self.readerBackgroundImage = readerBackgroundImage
        super.init(nibName: nil, bundle: nil)
        titleLabel.text = chapterTitle
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = themeBackgroundColor
        installBackgroundImageIfNeeded()

        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.textColor = themeTextColor.withAlphaComponent(0.5)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.color = themeTextColor.withAlphaComponent(0.6)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(titleLabel)
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        spinner.startAnimating()
        configureAccessibility()
    }

    /// Aspect-fill and centred, matching `CoreTextPageView.backgroundImageRect`
    /// exactly so the artwork does not jump when the real page replaces this one.
    private func installBackgroundImageIfNeeded() {
        guard let readerBackgroundImage else { return }
        let imageView = UIImageView(image: readerBackgroundImage)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isAccessibilityElement = false
        view.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Read as one element so VoiceOver announces "<chapter> 载入中…" instead of
    /// landing on a silent spinner, and keep the reader commands reachable — a
    /// blind user must not be stranded on a loading page with no way back to the
    /// toolbar. Mirrors `CoreTextPageView`'s accessibility contract.
    private func configureAccessibility() {
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        let title = titleLabel.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let loading = localized("载入中…")
        view.accessibilityLabel = title.isEmpty ? loading : "\(title)，\(loading)"
        view.accessibilityHint = localized("点两下展开阅读工具，三指左右滑动翻页")
        view.accessibilityCustomActions = [
            accessibilityAction(named: localized("选单"), action: .toggleMenu),
            accessibilityAction(named: localized("目录"), action: .tableOfContents),
        ]
    }

    private func accessibilityAction(
        named name: String,
        action: TouchAction
    ) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let handler = self?.onAccessibilityAction else { return false }
            handler(action)
            return true
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        voiceOverFocus?.pageDidAppear(view, at: coreTextReadingPosition, isPlaceholder: true)
    }
}

extension PlaceholderPageViewController: PageIndexProviding {}
extension PlaceholderPageViewController: CoreTextReadingPositionProviding {}
