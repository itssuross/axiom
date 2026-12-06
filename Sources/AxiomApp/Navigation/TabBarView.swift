import AppKit
import AxiomRender

@MainActor
public final class TabBarView: NSView {
    public static let height: CGFloat = 32.0

    public var onSelectTab: ((Int) -> Void)?
    public var onCloseTab: ((Int) -> Void)?
    public var onCloseOtherTabs: ((Int) -> Void)?
    public var onCloseTabsToRight: ((Int) -> Void)?
    public var onMoveTab: ((Int, Int) -> Void)?

    private final class TabScrollView: NSScrollView {
        override func scrollWheel(with event: NSEvent) {
            let delta = event.scrollingDeltaX == 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            scrollHorizontally(by: -delta * (event.hasPreciseScrollingDeltas ? 1 : 16))
        }

        func scrollHorizontally(by amount: CGFloat) {
            let clip = contentView
            let maximum = max(0, (documentView?.frame.width ?? 0) - clip.bounds.width)
            let x = min(max(clip.bounds.minX + amount, 0), maximum)
            clip.scroll(to: NSPoint(x: x, y: 0))
            reflectScrolledClipView(clip)
        }
    }

    private struct TabSignature: Equatable {
        let id: ObjectIdentifier
        let title: String
        let isDirty: Bool
        let filePath: String?
    }

    private struct RenderSignature: Equatable {
        let tabs: [TabSignature]
        let activeIndex: Int
        let theme: EditorTheme
        let isPaneFocused: Bool
        let showPaneFocusIndicator: Bool
    }

    private let glassView = NSGlassEffectView(chromeCornerRadius: 12)
    private let scrollView = TabScrollView()
    private let clipContainer = NSView()
    private let dropIndicator = NSView()
    private weak var activeTab: EditorController?
    private weak var activeItem: TabItemView?
    private var pendingReveal = false
    private var previousClipWidth: CGFloat = 0
    private var dropIndex: Int?
    private var lastRenderSignature: RenderSignature?
    internal private(set) var rebuildCount: Int = 0
    private let stackView = NSStackView()
    private let focusIndicatorBar = NSView()
    private let bottomBorder = NSView()

    private final class TabItemView: NSView {
        private let index: Int
        private let onSelect: (Int) -> Void
        private let onDrag: (Int, NSPoint) -> Void
        private let onDrop: (Int) -> Void
        private var dragOrigin: NSPoint?
        private var isDragging = false
        private let onClose: (Int) -> Void
        private let onCloseOthers: (Int) -> Void
        private let onCloseToRight: (Int) -> Void
        private let tab: EditorController
        private let tabCount: Int

        private let titleLabel = NSTextField(labelWithString: "")
        private let dirtyIndicator = NSView()
        private let closeButton = NSButton()
        private let rightDivider = NSView()

        init(
            index: Int,
            tab: EditorController,
            tabCount: Int,
            isActive: Bool,
            theme: EditorTheme,
            onSelect: @escaping (Int) -> Void,
            onDrag: @escaping (Int, NSPoint) -> Void,
            onDrop: @escaping (Int) -> Void,
            onClose: @escaping (Int) -> Void,
            onCloseOthers: @escaping (Int) -> Void,
            onCloseToRight: @escaping (Int) -> Void
        ) {
            self.index = index
            self.tab = tab
            self.tabCount = tabCount
            self.onSelect = onSelect
            self.onDrag = onDrag
            self.onDrop = onDrop
            self.onClose = onClose
            self.onCloseOthers = onCloseOthers
            self.onCloseToRight = onCloseToRight
            super.init(frame: .zero)

            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false

            layer?.cornerRadius = 11

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            let isDirty = tab.document.isDirty
            titleLabel.stringValue = tab.displayTitle
            if isDirty {
                titleLabel.setAccessibilityLabel("\(tab.displayTitle), unsaved changes")
            }
            titleLabel.font = NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular)
            titleLabel.lineBreakMode = .byTruncatingMiddle
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(titleLabel)

            dirtyIndicator.translatesAutoresizingMaskIntoConstraints = false
            dirtyIndicator.wantsLayer = true
            dirtyIndicator.layer?.cornerRadius = 3
            dirtyIndicator.isHidden = !isDirty
            addSubview(dirtyIndicator)

            closeButton.translatesAutoresizingMaskIntoConstraints = false
            let closeLabel = "Close \(tab.displayTitle)"
            closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: closeLabel)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            closeButton.imagePosition = .imageOnly
            closeButton.setAccessibilityLabel(closeLabel)
            closeButton.toolTip = closeLabel
            closeButton.isBordered = false
            closeButton.target = self
            closeButton.action = #selector(closeClicked(_:))
            closeButton.setContentHuggingPriority(.required, for: .horizontal)
            closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(closeButton)

            rightDivider.translatesAutoresizingMaskIntoConstraints = false
            rightDivider.wantsLayer = true
            addSubview(rightDivider)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: TabBarView.height - 7),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
                widthAnchor.constraint(lessThanOrEqualToConstant: 210),

                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: dirtyIndicator.leadingAnchor, constant: -6),

                dirtyIndicator.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: isDirty ? -5 : 0),
                dirtyIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
                dirtyIndicator.widthAnchor.constraint(equalToConstant: isDirty ? 6 : 0),
                dirtyIndicator.heightAnchor.constraint(equalToConstant: 6),

                closeButton.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor, constant: -6),
                closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                closeButton.widthAnchor.constraint(equalToConstant: 16),
                closeButton.heightAnchor.constraint(equalToConstant: 16),

                rightDivider.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                rightDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
                rightDivider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
                rightDivider.widthAnchor.constraint(equalToConstant: 0.5),
            ])

            applyStyle(isActive: isActive, theme: theme)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let hit = super.hitTest(point) else { return nil }
            return hit === closeButton || hit.isDescendant(of: closeButton) ? hit : self
        }

        override func mouseDown(with event: NSEvent) {
            dragOrigin = event.locationInWindow
            isDragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragOrigin else { return }
            if abs(event.locationInWindow.x - dragOrigin.x) >= 4 {
                isDragging = true
            }
            if isDragging {
                onDrag(index, event.locationInWindow)
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard dragOrigin != nil else { return }
            dragOrigin = nil
            if isDragging {
                isDragging = false
                onDrop(index)
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onSelect(index)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let actions: [(title: String, selector: Selector, isEnabled: Bool)] = [
                ("Close", #selector(closeClicked(_:)), true),
                ("Close Others", #selector(closeOthersClicked(_:)), tabCount > 1),
                ("Close Tabs to the Right", #selector(closeToRightClicked(_:)), index + 1 < tabCount),
                ("Copy Path", #selector(copyPath(_:)), tab.fileURL != nil),
                ("Reveal in Finder", #selector(revealInFinder(_:)), tab.fileURL != nil),
            ]
            for action in actions {
                let item = menu.addItem(withTitle: action.title, action: action.selector, keyEquivalent: "")
                item.target = self
                item.isEnabled = action.isEnabled
            }
            return menu
        }

        @objc private func closeOthersClicked(_ sender: Any?) {
            onCloseOthers(index)
        }

        @objc private func closeToRightClicked(_ sender: Any?) {
            onCloseToRight(index)
        }

        @objc private func copyPath(_ sender: Any?) {
            guard let url = tab.fileURL else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(url.path, forType: .string)
        }

        @objc private func revealInFinder(_ sender: Any?) {
            guard let url = tab.fileURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }

        @objc private func closeClicked(_ sender: Any?) {
            onClose(index)
        }

        private func applyStyle(isActive: Bool, theme: EditorTheme) {
            let accent = NSColor(themeColor: theme.uiAccent)
            layer?.backgroundColor = isActive ? accent.withAlphaComponent(0.16).cgColor : nil
            rightDivider.layer?.backgroundColor = NSColor(themeColor: theme.gutterSeparator)
                .withAlphaComponent(0.6).cgColor
            let textColor = NSColor(themeColor: isActive ? theme.foreground : theme.activeLineNumber)
            dirtyIndicator.layer?.backgroundColor = NSColor(themeColor: theme.foreground).cgColor
            titleLabel.textColor = textColor
            closeButton.contentTintColor = textColor
        }
    }

    public override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        let content = NSView()
        content.autoresizingMask = [.width, .height]
        glassView.contentView = content

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 2
        stackView.translatesAutoresizingMaskIntoConstraints = false

        clipContainer.addSubview(stackView)
        dropIndicator.wantsLayer = true
        dropIndicator.isHidden = true
        clipContainer.addSubview(dropIndicator)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = clipContainer
        content.addSubview(scrollView)

        focusIndicatorBar.translatesAutoresizingMaskIntoConstraints = false
        focusIndicatorBar.wantsLayer = true
        focusIndicatorBar.isHidden = true
        content.addSubview(focusIndicatorBar)

        bottomBorder.translatesAutoresizingMaskIntoConstraints = false
        bottomBorder.wantsLayer = true
        content.addSubview(bottomBorder)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            glassView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            focusIndicatorBar.topAnchor.constraint(equalTo: content.topAnchor),
            focusIndicatorBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            focusIndicatorBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            focusIndicatorBar.heightAnchor.constraint(equalToConstant: 2),

            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 3),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -3),
            scrollView.bottomAnchor.constraint(equalTo: bottomBorder.topAnchor),

            stackView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            stackView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor, constant: -2),

            bottomBorder.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            bottomBorder.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bottomBorder.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottomBorder.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func layout() {
        super.layout()
        let clip = scrollView.contentView
        let width = clip.bounds.width
        let position = clip.bounds.minX
        let size = NSSize(width: max(width, stackView.fittingSize.width), height: clip.bounds.height)
        if clipContainer.frame.size != size {
            clipContainer.setFrameSize(size)
        }
        clipContainer.layoutSubtreeIfNeeded()
        scrollView.scrollHorizontally(by: position - clip.bounds.minX)
        if pendingReveal || previousClipWidth != width {
            pendingReveal = false
            previousClipWidth = width
            if let activeItem, width > 0 {
                let frame = activeItem.convert(activeItem.bounds, to: clipContainer)
                let visible = scrollView.documentVisibleRect
                if frame.minX < visible.minX || frame.width >= visible.width {
                    scrollView.scrollHorizontally(by: frame.minX - visible.minX)
                } else if frame.maxX > visible.maxX {
                    scrollView.scrollHorizontally(by: frame.maxX - visible.maxX)
                }
            }
        }
    }

    private func updateDropTarget(from source: Int, at windowPoint: NSPoint) {
        let pointInClip = scrollView.contentView.convert(windowPoint, from: nil)
        let visible = scrollView.contentView.bounds
        guard pointInClip.y >= visible.minY - 16, pointInClip.y <= visible.maxY + 16 else {
            dropIndex = nil
            dropIndicator.isHidden = true
            return
        }
        if pointInClip.x < visible.minX + 20 {
            scrollView.scrollHorizontally(by: -12)
        } else if pointInClip.x > visible.maxX - 20 {
            scrollView.scrollHorizontally(by: 12)
        }
        let x = stackView.convert(windowPoint, from: nil).x
        let items = stackView.arrangedSubviews
        let insertion = items.firstIndex { $0.frame.midX > x } ?? items.count
        let destination = insertion > source ? insertion - 1 : insertion
        dropIndex = destination
        dropIndicator.isHidden = destination == source
        let lineX = insertion < items.count ? items[insertion].frame.minX : (items.last?.frame.maxX ?? 0)
        dropIndicator.frame = NSRect(x: max(0, lineX - 1), y: 3, width: 2, height: max(0, bounds.height - 7))
    }

    public func update(
        tabs: [EditorController],
        activeIndex: Int,
        theme: EditorTheme,
        isPaneFocused: Bool = true,
        showPaneFocusIndicator: Bool = false
    ) {
        let signature = RenderSignature(
            tabs: tabs.map {
                TabSignature(
                    id: ObjectIdentifier($0),
                    title: $0.displayTitle,
                    isDirty: $0.document.isDirty,
                    filePath: $0.fileURL?.path
                )
            },
            activeIndex: activeIndex,
            theme: theme,
            isPaneFocused: isPaneFocused,
            showPaneFocusIndicator: showPaneFocusIndicator
        )
        if lastRenderSignature == signature {
            return
        }
        lastRenderSignature = signature
        rebuildCount += 1

        glassView.applyChromeTheme(theme)
        bottomBorder.layer?.backgroundColor = NSColor(themeColor: theme.gutterSeparator).withAlphaComponent(0.55).cgColor
        focusIndicatorBar.layer?.backgroundColor = NSColor(themeColor: theme.uiAccent).cgColor
        focusIndicatorBar.isHidden = !(showPaneFocusIndicator && isPaneFocused)
        dropIndicator.layer?.backgroundColor = NSColor(themeColor: theme.uiAccent).cgColor
        dropIndicator.isHidden = true
        dropIndex = nil
        let selected = tabs.indices.contains(activeIndex) ? tabs[activeIndex] : nil
        pendingReveal = pendingReveal || activeTab !== selected
        activeTab = selected

        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (index, tab) in tabs.enumerated() {
            let item = TabItemView(
                index: index,
                tab: tab,
                tabCount: tabs.count,
                isActive: index == activeIndex,
                theme: theme,
                onSelect: { [weak self] selected in
                    self?.onSelectTab?(selected)
                },
                onDrag: { [weak self] source, point in
                    self?.updateDropTarget(from: source, at: point)
                },
                onDrop: { [weak self] source in
                    guard let self else { return }
                    defer {
                        dropIndex = nil
                        dropIndicator.isHidden = true
                    }
                    if let dropIndex, dropIndex != source {
                        onMoveTab?(source, dropIndex)
                    }
                },
                onClose: { [weak self] closed in
                    self?.onCloseTab?(closed)
                },
                onCloseOthers: { [weak self] kept in
                    self?.onCloseOtherTabs?(kept)
                },
                onCloseToRight: { [weak self] kept in
                    self?.onCloseTabsToRight?(kept)
                }
            )
            stackView.addArrangedSubview(item)
            if index == activeIndex { activeItem = item }
        }
        needsLayout = true
    }
}
