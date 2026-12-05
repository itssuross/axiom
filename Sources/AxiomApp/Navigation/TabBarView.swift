import AppKit
import AxiomRender

@MainActor
public final class TabBarView: NSView {
    public static let height: CGFloat = 28.0

    public var onSelectTab: ((Int) -> Void)?
    public var onCloseTab: ((Int) -> Void)?

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private let focusIndicatorBar = NSView()
    private let bottomBorder = NSView()

    private final class TabItemView: NSView {
        private let index: Int
        private let onSelect: (Int) -> Void
        private let onClose: (Int) -> Void

        private let accentBar = NSView()
        private let titleLabel = NSTextField(labelWithString: "")
        private let closeButton = NSButton()
        private let rightDivider = NSView()

        init(
            index: Int,
            title: String,
            isDirty: Bool,
            isActive: Bool,
            theme: EditorTheme,
            onSelect: @escaping (Int) -> Void,
            onClose: @escaping (Int) -> Void
        ) {
            self.index = index
            self.onSelect = onSelect
            self.onClose = onClose
            super.init(frame: .zero)

            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false

            accentBar.translatesAutoresizingMaskIntoConstraints = false
            accentBar.wantsLayer = true
            addSubview(accentBar)

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.stringValue = isDirty ? "\(title) •" : title
            titleLabel.font = NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular)
            titleLabel.lineBreakMode = .byTruncatingMiddle
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(titleLabel)

            closeButton.translatesAutoresizingMaskIntoConstraints = false
            closeButton.title = "×"
            closeButton.isBordered = false
            closeButton.bezelStyle = .inline
            closeButton.font = NSFont.systemFont(ofSize: 13, weight: .regular)
            closeButton.target = self
            closeButton.action = #selector(closeClicked(_:))
            closeButton.setContentHuggingPriority(.required, for: .horizontal)
            closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(closeButton)

            rightDivider.translatesAutoresizingMaskIntoConstraints = false
            rightDivider.wantsLayer = true
            addSubview(rightDivider)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: TabBarView.height - 1),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
                widthAnchor.constraint(lessThanOrEqualToConstant: 210),

                accentBar.topAnchor.constraint(equalTo: topAnchor),
                accentBar.leadingAnchor.constraint(equalTo: leadingAnchor),
                accentBar.trailingAnchor.constraint(equalTo: trailingAnchor),
                accentBar.heightAnchor.constraint(equalToConstant: 2),

                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -6),

                closeButton.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor, constant: -6),
                closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                closeButton.widthAnchor.constraint(equalToConstant: 16),
                closeButton.heightAnchor.constraint(equalToConstant: 16),

                rightDivider.topAnchor.constraint(equalTo: topAnchor),
                rightDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
                rightDivider.bottomAnchor.constraint(equalTo: bottomAnchor),
                rightDivider.widthAnchor.constraint(equalToConstant: 1),
            ])

            applyStyle(isActive: isActive, theme: theme)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func mouseDown(with event: NSEvent) {
            let location = convert(event.locationInWindow, from: nil)
            if closeButton.frame.contains(location) {
                super.mouseDown(with: event)
                return
            }
            onSelect(index)
        }

        @objc private func closeClicked(_ sender: Any?) {
            onClose(index)
        }

        private func applyStyle(isActive: Bool, theme: EditorTheme) {
            let bgColor = isActive ? TabBarView.nsColor(theme.background) : TabBarView.nsColor(theme.gutterBackground)
            layer?.backgroundColor = bgColor.cgColor

            accentBar.layer?.backgroundColor = isActive
                ? TabBarView.nsColor(theme.cursor).cgColor
                : NSColor.clear.cgColor

            rightDivider.layer?.backgroundColor = TabBarView.nsColor(theme.gutterSeparator).cgColor

            let textColor = isActive
                ? TabBarView.nsColor(theme.foreground)
                : TabBarView.nsColor(theme.lineNumber)
            titleLabel.textColor = textColor
            closeButton.contentTintColor = textColor
        }
    }

    public override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        wantsLayer = true

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 0
        stackView.translatesAutoresizingMaskIntoConstraints = false

        let clipContainer = NSView()
        clipContainer.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.addSubview(stackView)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = clipContainer
        addSubview(scrollView)

        focusIndicatorBar.translatesAutoresizingMaskIntoConstraints = false
        focusIndicatorBar.wantsLayer = true
        focusIndicatorBar.isHidden = true
        addSubview(focusIndicatorBar)

        bottomBorder.translatesAutoresizingMaskIntoConstraints = false
        bottomBorder.wantsLayer = true
        addSubview(bottomBorder)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            focusIndicatorBar.topAnchor.constraint(equalTo: topAnchor),
            focusIndicatorBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            focusIndicatorBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            focusIndicatorBar.heightAnchor.constraint(equalToConstant: 2),

            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomBorder.topAnchor),

            clipContainer.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            clipContainer.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),
            clipContainer.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            clipContainer.heightAnchor.constraint(equalTo: scrollView.heightAnchor),

            stackView.topAnchor.constraint(equalTo: clipContainer.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: clipContainer.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor),

            bottomBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBorder.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomBorder.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func update(
        tabs: [EditorController],
        activeIndex: Int,
        theme: EditorTheme,
        isPaneFocused: Bool = true,
        showPaneFocusIndicator: Bool = false
    ) {
        layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        bottomBorder.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        focusIndicatorBar.layer?.backgroundColor = Self.nsColor(theme.cursor).cgColor
        focusIndicatorBar.isHidden = !(showPaneFocusIndicator && isPaneFocused)

        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (index, tab) in tabs.enumerated() {
            let item = TabItemView(
                index: index,
                title: tab.displayTitle,
                isDirty: tab.document.isDirty,
                isActive: index == activeIndex,
                theme: theme,
                onSelect: { [weak self] selected in
                    self?.onSelectTab?(selected)
                },
                onClose: { [weak self] closed in
                    self?.onCloseTab?(closed)
                }
            )
            stackView.addArrangedSubview(item)
        }
    }

    private static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(color.r),
            green: CGFloat(color.g),
            blue: CGFloat(color.b),
            alpha: CGFloat(color.a)
        )
    }
}
