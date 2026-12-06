import AppKit
import AxiomFS
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class BreadcrumbBarView: NSView {
    public static let height: CGFloat = 24.0

    public enum SegmentKind: Sendable, Equatable {
        case directory(URL)
        case file(URL?)
        case symbol(LSPDocumentSymbol)
    }

    public struct Segment: Sendable, Equatable {
        public let title: String
        public let kind: SegmentKind

        public init(title: String, kind: SegmentKind) {
            self.title = title
            self.kind = kind
        }
    }

    public var onSelectFile: ((URL) -> Void)?
    public var onSelectSymbol: ((LSPDocumentSymbol) -> Void)?

    public private(set) var displayedSegments: [Segment] = []

    private let glassView = NSGlassEffectView(chromeCornerRadius: 8)
    private let scrollView = NSScrollView()
    private let clipContainer = NSView()
    private let stackView = NSStackView()
    private let bottomBorder = NSView()

    private var currentTheme: EditorTheme = .axiomDark
    private var currentProjectIndex: ProjectIndex?
    private var allSymbols: [LSPDocumentSymbol] = []
    private var segmentButtons: [NSButton] = []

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

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = clipContainer
        content.addSubview(scrollView)

        bottomBorder.translatesAutoresizingMaskIntoConstraints = false
        bottomBorder.wantsLayer = true
        content.addSubview(bottomBorder)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            glassView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),

            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            scrollView.bottomAnchor.constraint(equalTo: bottomBorder.topAnchor),

            stackView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            stackView.centerYAnchor.constraint(equalTo: clipContainer.centerYAnchor),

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
        let width = max(clip.bounds.width, stackView.fittingSize.width)
        let size = NSSize(width: width, height: clip.bounds.height)
        if clipContainer.frame.size != size {
            clipContainer.setFrameSize(size)
        }
        clipContainer.layoutSubtreeIfNeeded()
    }

    public func update(
        fileURL: URL?,
        workspaceRoot: URL?,
        projectIndex: ProjectIndex?,
        allSymbols: [LSPDocumentSymbol],
        enclosingSymbols: [LSPDocumentSymbol],
        theme: EditorTheme
    ) {
        let segments = Self.buildSegments(
            fileURL: fileURL,
            workspaceRoot: workspaceRoot,
            enclosingSymbols: enclosingSymbols
        )
        let themeChanged = currentTheme != theme
        let segmentsChanged = displayedSegments != segments
        currentTheme = theme
        currentProjectIndex = projectIndex
        self.allSymbols = allSymbols

        if themeChanged {
            glassView.applyChromeTheme(theme)
            bottomBorder.layer?.backgroundColor = NSColor(themeColor: theme.gutterSeparator)
                .withAlphaComponent(0.45).cgColor
        }

        guard segmentsChanged || themeChanged else { return }
        displayedSegments = segments
        rebuildButtons()
    }

    public func activateSegment(at index: Int) {
        guard displayedSegments.indices.contains(index) else { return }
        let segment = displayedSegments[index]
        switch segment.kind {
        case .symbol(let symbol):
            let children = LSPDocumentSymbol.childSymbols(of: symbol, in: allSymbols)
            if children.isEmpty {
                onSelectSymbol?(symbol)
                return
            }
            if segmentButtons.indices.contains(index) {
                presentMenu(forSegmentAt: index, relativeTo: segmentButtons[index])
            } else {
                onSelectSymbol?(symbol)
            }
        case .directory, .file:
            if segmentButtons.indices.contains(index) {
                presentMenu(forSegmentAt: index, relativeTo: segmentButtons[index])
            }
        }
    }

    public func menuItems(forSegmentAt index: Int) -> [NSMenuItem] {
        guard let menu = buildMenu(forSegmentAt: index) else { return [] }
        return menu.items
    }

    public static func buildSegments(
        fileURL: URL?,
        workspaceRoot: URL?,
        enclosingSymbols: [LSPDocumentSymbol]
    ) -> [Segment] {
        var segments: [Segment] = []

        if let fileURL = fileURL?.standardizedFileURL {
            if let root = workspaceRoot?.standardizedFileURL {
                let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
                if fileURL.path.hasPrefix(rootPath) {
                    let relative = String(fileURL.path.dropFirst(rootPath.count))
                    let components = relative.split(separator: "/").map(String.init)
                    if components.count > 1 {
                        var currentDir = root
                        for component in components.dropLast() {
                            currentDir = currentDir.appending(path: component).standardizedFileURL
                            segments.append(Segment(title: component, kind: .directory(currentDir)))
                        }
                    }
                    let fileName = components.last ?? fileURL.lastPathComponent
                    segments.append(Segment(title: fileName, kind: .file(fileURL)))
                } else {
                    segments.append(Segment(title: fileURL.lastPathComponent, kind: .file(fileURL)))
                }
            } else {
                segments.append(Segment(title: fileURL.lastPathComponent, kind: .file(fileURL)))
            }
        } else {
            segments.append(Segment(title: "Untitled", kind: .file(nil)))
        }

        for symbol in enclosingSymbols {
            segments.append(Segment(title: symbol.name, kind: .symbol(symbol)))
        }

        return segments
    }

    private func rebuildButtons() {
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        segmentButtons = []

        let primaryColor = NSColor(themeColor: currentTheme.foreground)
        let secondaryColor = NSColor(themeColor: currentTheme.activeLineNumber)
        let separatorColor = NSColor.secondaryLabelColor

        for (index, segment) in displayedSegments.enumerated() {
            if index > 0 {
                let chevron = NSImageView()
                chevron.translatesAutoresizingMaskIntoConstraints = false
                chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
                chevron.contentTintColor = separatorColor
                stackView.addArrangedSubview(chevron)
            }

            let isLast = index == displayedSegments.count - 1
            let button = NSButton()
            button.translatesAutoresizingMaskIntoConstraints = false
            button.isBordered = false
            button.bezelStyle = .inline
            button.controlSize = .small
            button.tag = index
            button.target = self
            button.action = #selector(handleSegmentClicked(_:))
            button.font = NSFont.systemFont(ofSize: 11, weight: isLast ? .medium : .regular)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.title = segment.title
            button.contentTintColor = isLast ? primaryColor : secondaryColor
            button.attributedTitle = NSAttributedString(
                string: segment.title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: isLast ? .medium : .regular),
                    .foregroundColor: isLast ? primaryColor : secondaryColor,
                ]
            )
            button.image = Self.icon(for: segment.kind)
            button.setAccessibilityLabel(segment.title)
            button.setContentHuggingPriority(.required, for: .horizontal)
            stackView.addArrangedSubview(button)
            segmentButtons.append(button)
        }

        needsLayout = true
    }

    @objc private func handleSegmentClicked(_ sender: NSButton) {
        activateSegment(at: sender.tag)
    }

    private func presentMenu(forSegmentAt index: Int, relativeTo button: NSButton) {
        guard let menu = buildMenu(forSegmentAt: index), !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
    }

    private func buildMenu(forSegmentAt index: Int) -> NSMenu? {
        guard displayedSegments.indices.contains(index) else { return nil }
        let segment = displayedSegments[index]
        let menu = NSMenu()
        menu.autoenablesItems = false

        switch segment.kind {
        case .directory(let directoryURL):
            let files = filesInDirectory(directoryURL)
            for file in files {
                let item = NSMenuItem(
                    title: file.lastPathComponent,
                    action: #selector(handleFileMenuItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = file
                item.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
                menu.addItem(item)
            }
            return menu

        case .file(let fileURL):
            if let fileURL {
                let parentDir = fileURL.deletingLastPathComponent().standardizedFileURL
                let siblings = filesInDirectory(parentDir)
                for sibling in siblings {
                    let item = NSMenuItem(
                        title: sibling.lastPathComponent,
                        action: #selector(handleFileMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = sibling
                    item.state = sibling.standardizedFileURL == fileURL.standardizedFileURL ? .on : .off
                    item.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
                    menu.addItem(item)
                }
            }

            let topLevelSymbols = LSPDocumentSymbol.childSymbols(of: nil, in: allSymbols)
            if !topLevelSymbols.isEmpty {
                if !menu.items.isEmpty {
                    menu.addItem(.separator())
                }
                for symbol in topLevelSymbols {
                    menu.addItem(makeSymbolMenuItem(symbol: symbol, titlePrefix: nil))
                }
            }
            return menu

        case .symbol(let symbol):
            menu.addItem(makeSymbolMenuItem(symbol: symbol, titlePrefix: "Go to "))
            let children = LSPDocumentSymbol.childSymbols(of: symbol, in: allSymbols)
            if !children.isEmpty {
                menu.addItem(.separator())
                for child in children {
                    menu.addItem(makeSymbolMenuItem(symbol: child, titlePrefix: nil))
                }
            }
            return menu
        }
    }

    private func makeSymbolMenuItem(symbol: LSPDocumentSymbol, titlePrefix: String?) -> NSMenuItem {
        let title = titlePrefix.map { "\($0)\(symbol.name)" } ?? "\(symbol.name)  [\(symbol.kind.shortBadge)]"
        let item = NSMenuItem(
            title: title,
            action: #selector(handleSymbolMenuItem(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = symbol
        item.image = Self.icon(for: .symbol(symbol))
        return item
    }

    private func filesInDirectory(_ directoryURL: URL) -> [URL] {
        let standardizedDir = directoryURL.standardizedFileURL
        if let currentProjectIndex {
            let matching = currentProjectIndex.allFiles
                .map(\.url)
                .filter { $0.deletingLastPathComponent().standardizedFileURL == standardizedDir }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if !matching.isEmpty {
                return matching
            }
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: standardizedDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @objc private func handleFileMenuItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onSelectFile?(url)
    }

    @objc private func handleSymbolMenuItem(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? LSPDocumentSymbol else { return }
        onSelectSymbol?(symbol)
    }

    private static func icon(for kind: SegmentKind) -> NSImage? {
        let symbolName: String
        switch kind {
        case .directory:
            symbolName = "folder"
        case .file:
            symbolName = "doc.text"
        case .symbol(let symbol):
            switch symbol.kind {
            case .class, .struct, .interface:
                symbolName = "cube"
            case .enum, .enumMember:
                symbolName = "list.bullet.rectangle"
            case .function, .method, .constructor:
                symbolName = "f.cursive"
            case .property, .field, .variable, .constant:
                symbolName = "v.square"
            case .module, .namespace, .package:
                symbolName = "shippingbox"
            default:
                symbolName = "chevron.left.forwardslash.chevron.right"
            }
        }
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
    }
}
