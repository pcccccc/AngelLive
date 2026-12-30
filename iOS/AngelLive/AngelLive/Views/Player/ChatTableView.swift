//
//  ChatTableView.swift
//  AngelLive
//
//  UIKit-based chat list for smoother scrolling
//

import SwiftUI
import UIKit
import AngelLiveCore

struct ChatTableView: UIViewRepresentable {
    let messages: LiveChatHistory
    let safeBottom: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var showJumpToLatest: Bool
    @Binding var scrollToBottomRequest: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(initial: messages, safeBottom: safeBottom)
    }

    func makeUIView(context: Context) -> UITableView {
        let tableView = ChatListTableView(frame: .zero, style: .plain)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.keyboardDismissMode = .interactive
        tableView.estimatedRowHeight = 44
        tableView.rowHeight = UITableView.automaticDimension
        tableView.selfSizingInvalidation = .enabled
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.register(ChatBubbleCell.self, forCellReuseIdentifier: ChatBubbleCell.reuseIdentifier)
        tableView.layoutDidChange = { [weak coordinator = context.coordinator] tableView in
            coordinator?.restoreLatestPosition(afterLayout: tableView)
        }
        return tableView
    }

    func updateUIView(_ uiView: UITableView, context: Context) {
        context.coordinator.setShowJumpToLatest = { [binding = $showJumpToLatest, reduceMotion] value in
            guard binding.wrappedValue != value else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                binding.wrappedValue = value
            }
        }
        context.coordinator.update(messages: messages, safeBottom: safeBottom, tableView: uiView)
        if showJumpToLatest != context.coordinator.userHasScrolledUp {
            context.coordinator.publishJumpVisibility()
        }
        if scrollToBottomRequest {
            context.coordinator.scrollToBottom(in: uiView, animated: !reduceMotion)
            Task { @MainActor [request = $scrollToBottomRequest] in
                request.wrappedValue = false
            }
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        private var displayed: LiveChatHistory
        private var pending: LiveChatHistory?
        private var safeBottom: CGFloat
        private var messages: [ChatMessage] { displayed.rows }
        private(set) var userHasScrolledUp = false {
            didSet {
                if oldValue != userHasScrolledUp { publishJumpVisibility() }
            }
        }
        private var isScrollingToLatest = false
        private var lastTableWidth: CGFloat = 0
        private var resources = ChatBubbleResources(traits: .current)
        var setShowJumpToLatest: ((Bool) -> Void)?

        init(initial: LiveChatHistory, safeBottom: CGFloat) {
            displayed = initial
            self.safeBottom = safeBottom
        }

        func publishJumpVisibility() {
            Task { @MainActor [weak self] in
                guard let self else { return }
                setShowJumpToLatest?(userHasScrolledUp)
            }
        }

        func update(messages next: LiveChatHistory, safeBottom: CGFloat, tableView: UITableView) {
            #if DEBUG
            defer { trace(tableView) }
            #endif
            if self.safeBottom != safeBottom {
                self.safeBottom = safeBottom
                restoreLatestPosition(afterLayout: tableView)
            }
            if next.generation != displayed.generation || next.endIndex < displayed.endIndex {
                pending = nil
                userHasScrolledUp = false
                isScrollingToLatest = false
                resources = ChatBubbleResources(traits: tableView.traitCollection)
                self.displayed = next
                tableView.reloadData()
                programmaticScrollToBottom(in: tableView, animated: false)
                return
            }
            guard next.endIndex != displayed.endIndex else { return }
            if userHasScrolledUp || isScrollingToLatest {
                // The latest bounded snapshot subsumes all earlier batches, even after a full turnover.
                pending = next
                return
            }
            apply(next, to: tableView, animated: false)
        }

        private func apply(_ next: LiveChatHistory, to tableView: UITableView, animated: Bool) {
            let arrivals = next.endIndex - displayed.endIndex
            let retained = max(0, next.rows.count - arrivals)
            let removed = messages.count - retained
            for message in messages.prefix(removed) {
                resources.evict(message.id)
            }

            let deletions = (0..<removed).map { IndexPath(row: $0, section: 0) }
            let insertions = (retained..<next.rows.count).map { IndexPath(row: $0, section: 0) }
            UIView.performWithoutAnimation {
                tableView.performBatchUpdates {
                    displayed = next
                    if !deletions.isEmpty { tableView.deleteRows(at: deletions, with: .none) }
                    if !insertions.isEmpty { tableView.insertRows(at: insertions, with: .none) }
                }
            }
            programmaticScrollToBottom(in: tableView, animated: animated)
        }

        private func viewport(in tableView: UITableView) -> PlayerChromeLayoutGeometry.LiveChatViewport {
            // The cell contributes the other half of the bottom gap.
            .init(height: tableView.bounds.height, rowsHeight: tableView.chatRowsHeight,
                  edgeInset: AppConstants.Spacing.xs, safeBottom: safeBottom)
        }

        private func programmaticScrollToBottom(in tableView: UITableView, animated: Bool) {
            guard tableView.bounds.height > 0 else { return }
            let layout = viewport(in: tableView)
            let insets = UIEdgeInsets(top: layout.topInset, left: 0, bottom: layout.bottomInset, right: 0)
            if tableView.contentInset != insets { tableView.contentInset = insets }
            guard !messages.isEmpty, !userHasScrolledUp, !isScrollingToLatest else { return }

            // A row crossing the top edge can be as tall as the viewport. Snapping it to
            // the next row would move the last message up by the entire visible fragment.
            let distance = layout.latestOffset - tableView.bounds.minY
            guard abs(distance) >= 0.5 else { return }
            if layout.latestOffset == -layout.topInset {
                tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
                return
            }
            isScrollingToLatest = animated && distance > 0
            tableView.scrollToRow(at: IndexPath(row: messages.count - 1, section: 0),
                                  at: .bottom, animated: isScrollingToLatest)
        }

        #if DEBUG
        private static let tracing = ProcessInfo.processInfo.arguments.contains("-AngelLiveChatTrace")

        private func trace(_ table: UITableView) {
            guard Self.tracing, let window = table.window else { return }
            let frame = table.convert(table.bounds, to: window)
            let last = table.indexPathsForVisibleRows?.max()
            let cell = last.flatMap { table.cellForRow(at: $0) as? ChatBubbleCell }
            let bottom = cell.map { $0.bubbleView.convert($0.bubbleView.bounds, to: window).maxY }
            print("[LiveChat] received=\(pending?.endIndex ?? displayed.endIndex) rows=\(messages.count)" +
                  " history=\(userHasScrolledUp) jumping=\(isScrollingToLatest) window=\(window.bounds.height)" +
                  " table=\(frame.minY)...\(frame.maxY) safe=\(safeBottom) inset=\(table.contentInset.bottom)" +
                  " lastRow=\(last?.row ?? -1) bubbleBottom=\(bottom ?? -1)")
        }
        #endif

        func restoreLatestPosition(afterLayout tableView: UITableView) {
            #if DEBUG
            defer { trace(tableView) }
            #endif
            let traits = tableView.traitCollection
            let fontChanged = !resources.matches(traits)
            if fontChanged || tableView.bounds.width != lastTableWidth {
                lastTableWidth = tableView.bounds.width
                if fontChanged { resources = ChatBubbleResources(traits: traits) }
                if let visible = tableView.indexPathsForVisibleRows, !visible.isEmpty {
                    UIView.performWithoutAnimation {
                        tableView.reloadRows(at: visible, with: .none)
                    }
                }
            }
            // A resize or attachment reflow can make the entire history fit again.
            // There is then no scrollable distance left to trigger the drag-end callback.
            if userHasScrolledUp, !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating {
                let layout = viewport(in: tableView)
                if layout.latestOffset == -layout.topInset {
                    scrollToBottom(in: tableView, animated: false)
                    return
                }
            }
            programmaticScrollToBottom(in: tableView, animated: false)
        }

        private func rowAlignedOffset(_ proposed: CGFloat, in tableView: UITableView) -> CGFloat {
            let top = tableView.adjustedContentInset.top
            let y = proposed + top
            guard y > 0, let index = tableView.indexPathForRow(at: CGPoint(x: tableView.bounds.midX, y: y)) else {
                return proposed
            }
            let row = tableView.rectForRow(at: index)
            let viewportHeight = tableView.bounds.height - top
            guard row.height <= viewportHeight else { return proposed }
            if y - row.minY < 0.5 { return row.minY - top }
            let next = IndexPath(row: index.row + 1, section: index.section)
            guard next.row < messages.count, tableView.rectForRow(at: next).height <= viewportHeight else {
                return proposed
            }
            return row.maxY - top
        }
        
        /// 外部请求滚动到底部（点击"查看最新评论"）
        func scrollToBottom(in tableView: UITableView, animated: Bool) {
            userHasScrolledUp = false
            isScrollingToLatest = false
            if let pending {
                self.pending = nil
                apply(pending, to: tableView, animated: animated)
            } else {
                programmaticScrollToBottom(in: tableView, animated: animated)
            }
        }
        
        // MARK: - UITableViewDataSource

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            messages.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            guard let cell = tableView.dequeueReusableCell(withIdentifier: ChatBubbleCell.reuseIdentifier,
                                                            for: indexPath) as? ChatBubbleCell else {
                return UITableViewCell()
            }
            cell.configure(with: messages[indexPath.row], resources: resources)
            return cell
        }

        // MARK: - UITableViewDelegate

        /// 用户开始手动拖拽 → 标记为用户主动滚动
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            // 只有用户手指触发的拖拽才标记
            isScrollingToLatest = false
            userHasScrolledUp = true
        }

        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard let tableView = scrollView as? UITableView else { return }
            let proposed = targetContentOffset.pointee.y
            let layout = viewport(in: tableView)
            // Keep row snapping only while reading history. It must never push a drag
            // ending at the latest message back outside the follow threshold.
            guard !layout.isNearLatest(offset: proposed) else { return }
            let aligned = rowAlignedOffset(proposed, in: tableView)
            if !layout.isNearLatest(offset: aligned) { targetContentOffset.pointee.y = aligned }
        }
        
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                checkIfAtBottom(scrollView)
            }
        }
        
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            checkIfAtBottom(scrollView)
        }
        
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            if isScrollingToLatest, let tableView = scrollView as? UITableView {
                scrollToBottom(in: tableView, animated: false)
            }
        }
        
        /// 用户拖拽结束后，检查是否已经滚到底部附近，如果是则恢复自动滚动
        private func checkIfAtBottom(_ scrollView: UIScrollView) {
            guard let tableView = scrollView as? UITableView else { return }
            if viewport(in: tableView).isNearLatest(offset: scrollView.bounds.minY) {
                scrollToBottom(in: tableView, animated: false)
            }
        }
    }
}

private extension UITableView {
    var chatRowsHeight: CGFloat {
        numberOfSections > 0 ? rect(forSection: 0).maxY : 0
    }
}

private final class ChatListTableView: UITableView {
    var layoutDidChange: ((UITableView) -> Void)?
    private var viewportSize = CGSize.zero
    private var contentHeight: CGFloat = 0
    private var contentSizeCategory: UIContentSizeCategory?
    private var legibilityWeight: UILegibilityWeight?
    private var layoutPending = false

    override func layoutSubviews() {
        super.layoutSubviews()
        // Recheck alignment after self-sizing rows settle, without forcing extra layout passes.
        let rowsHeight = chatRowsHeight
        guard bounds.size != viewportSize || contentHeight != rowsHeight ||
                contentSizeCategory != traitCollection.preferredContentSizeCategory ||
                legibilityWeight != traitCollection.legibilityWeight else { return }
        viewportSize = bounds.size
        contentHeight = rowsHeight
        contentSizeCategory = traitCollection.preferredContentSizeCategory
        legibilityWeight = traitCollection.legibilityWeight
        guard !layoutPending else { return }
        layoutPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            layoutPending = false
            layoutDidChange?(self)
        }
    }
}

// MARK: - Text resources for a single table and Dynamic Type setting

private final class ChatBubbleResources {
    private let traits: UITraitCollection
    let font: UIFont
    let userNameFont: UIFont
    let systemFont: UIFont
    let textColor = UIColor(white: 0.9, alpha: 1)
    private let content = NSCache<NSUUID, ChatBubbleContent>()

    init(traits: UITraitCollection) {
        self.traits = traits
        font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        userNameFont = font.withWeight(.semibold)
        systemFont = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
    }

    func matches(_ traits: UITraitCollection) -> Bool {
        self.traits.preferredContentSizeCategory == traits.preferredContentSizeCategory &&
            self.traits.legibilityWeight == traits.legibilityWeight
    }

    func content(for message: ChatMessage) -> ChatBubbleContent {
        if let cached = content.object(forKey: message.id as NSUUID) { return cached }
        let value = ChatBubbleContent(message: message, resources: self)
        content.setObject(value, forKey: message.id as NSUUID)
        return value
    }

    func evict(_ id: UUID) {
        content.removeObject(forKey: id as NSUUID)
    }
}

// MARK: - Chat bubbles

private final class ChatBubbleCell: UITableViewCell {
    static let reuseIdentifier = "ChatBubbleCell"
    let bubbleView = UIView()
    let stackView = UIStackView()
    let iconView = UIImageView()
    let messageLabel = UILabel()
    private var representedContent: ChatBubbleContent? {
        didSet {
            if oldValue?.cell === self { oldValue?.cell = nil }
            representedContent?.cell = self
        }
    }
    
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupUI()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedContent = nil
        messageLabel.attributedText = nil
    }
    
    func setupUI() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        let horizontalPadding: CGFloat = 16
        let verticalPadding = AppConstants.Spacing.xs

        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        // 纯色背景 + 边框的圆角由 cornerRadius 本身绘制,无需 masksToBounds 裁剪。
        // 关掉 masksToBounds 避免每个气泡触发离屏渲染(offscreen rendering)——
        // 这是快速滚动弹幕列表「强制圆角」的主要性能开销。标签有内边距不会溢出圆角弧,安全。
        bubbleView.layer.masksToBounds = false
        bubbleView.layer.cornerCurve = .continuous
        contentView.addSubview(bubbleView)

        stackView.axis = .horizontal
        stackView.spacing = 8
        stackView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(stackView)
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(messageLabel)

        iconView.image = UIImage(systemName: "info.circle.fill")
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = UIColor.systemYellow.withAlphaComponent(0.8)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // Allow UIStackView's zero-width constraint to take precedence when hidden.
        let iconWidth = iconView.widthAnchor.constraint(equalToConstant: 14)
        iconWidth.priority = UILayoutPriority(999)

        messageLabel.numberOfLines = 0
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            bubbleView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: verticalPadding),
            bubbleView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -verticalPadding),
            bubbleView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: horizontalPadding),
            bubbleView.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -horizontalPadding),

            stackView.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 8),
            stackView.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -8),
            stackView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12),
            stackView.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12),

            iconWidth,
            iconView.heightAnchor.constraint(equalToConstant: 14)
        ])
    }
    
    func configure(with message: ChatMessage, resources: ChatBubbleResources) {
        // A hidden leading image still supplies a zero first baseline. Let ordinary
        // messages size the stack to the entire paragraph, including attachments.
        stackView.alignment = message.isSystemMessage ? .firstBaseline : .center
        iconView.isHidden = !message.isSystemMessage

        if message.isSystemMessage {
            representedContent = nil
            messageLabel.text = message.message
            messageLabel.textColor = UIColor.systemYellow.withAlphaComponent(0.9)
            messageLabel.font = resources.systemFont

            bubbleView.backgroundColor = UIColor.black.withAlphaComponent(AppConstants.PlayerUI.Opacity.overlayMedium)
            bubbleView.layer.borderColor = UIColor.systemYellow.withAlphaComponent(0.3).cgColor
            bubbleView.layer.borderWidth = 0.5
        } else {
            messageLabel.font = resources.font
            messageLabel.textColor = resources.textColor
            let content = resources.content(for: message)
            representedContent = content
            messageLabel.attributedText = content.text

            bubbleView.backgroundColor = UIColor.black.withAlphaComponent(1 / 3)
            bubbleView.layer.borderColor = UIColor.white.withAlphaComponent(0.086).cgColor
            bubbleView.layer.borderWidth = 0.5
        }
        // Bounds can still be zero on the first layout after leaving fullscreen.
        bubbleView.layer.cornerRadius = (ceil(messageLabel.font.lineHeight) + 16) / 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bubbleView.bounds.height > 0 else { return }
        // Use the laid-out paragraph, including actual attachment sizes and explicit line breaks.
        let wraps = messageLabel.bounds.height >= 2 * floor(messageLabel.font.lineHeight)
        bubbleView.layer.cornerRadius = wraps ? 12 : bubbleView.bounds.height / 2
    }
}

/// A message keeps its resolved text (or in-flight request) across cell reuse and resizing.
private final class ChatBubbleContent {
    weak var cell: ChatBubbleCell?
    private(set) var text: NSAttributedString
    private var contentTask: Task<Void, Never>?

    private static func chatUserColor(for userName: String) -> UIColor {
        let colors: [UIColor] = [
            .systemBlue, .systemGreen, .systemOrange, .systemPurple,
            .systemPink, .systemCyan, .systemMint, .systemIndigo
        ]
        let index = abs(userName.hashValue % colors.count)
        return colors[index]
    }

    init(message: ChatMessage, resources: ChatBubbleResources) {
        let font = resources.font
        let color = resources.textColor
        // A single paragraph lets long names wrap and gives the body the full width on
        // subsequent lines. Keep the original gap between the name and the first segment.
        let name = NSMutableAttributedString(string: message.userName, attributes: [
            .font: resources.userNameFont, .foregroundColor: Self.chatUserColor(for: message.userName)
        ])
        if !message.userName.isEmpty {
            let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
            name.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: 8 - spaceWidth]))
        }
        let initial = NSMutableAttributedString(attributedString: name)
        initial.append(Self.fallbackAttributedText(
            segments: message.segments,
            message: message.message,
            font: font,
            color: color
        ))
        text = initial

        guard message.segments.contains(where: { segment in
            if case .image = segment { return true }
            return false
        }) else { return }

        let segments = message.segments
        let fallback = message.message
        contentTask = Task { [weak self] in
            let resolved = await DanmakuContentResolver.resolve(segments)
            guard !Task.isCancelled, let self else { return }
            let updated = NSMutableAttributedString(attributedString: name)
            updated.append(Self.attributedText(
                resolved: resolved,
                fallback: fallback,
                font: font,
                color: color
            ))
            self.text = updated
            if let cell = self.cell {
                cell.messageLabel.attributedText = updated
                cell.contentView.invalidateIntrinsicContentSize()
            }
            self.contentTask = nil
        }
    }

    deinit { contentTask?.cancel() }

    private static func fallbackAttributedText(
        segments: [DanmakuDisplaySegment],
        message: String,
        font: UIFont,
        color: UIColor
    ) -> NSAttributedString {
        let fallback = segments.compactMap { segment -> String? in
            switch segment {
            case .text(let text): return text
            case .image(let image): return image.altText
            }
        }.joined()
        return NSAttributedString(
            string: fallback.isEmpty ? message : fallback,
            attributes: [.font: font, .foregroundColor: color]
        )
    }

    private static func attributedText(
        resolved: [DanmakuResolvedSegment],
        fallback: String,
        font: UIFont,
        color: UIColor
    ) -> NSAttributedString {
        guard !resolved.isEmpty else {
            return NSAttributedString(
                string: fallback,
                attributes: [.font: font, .foregroundColor: color]
            )
        }

        let output = NSMutableAttributedString(string: "")
        for segment in resolved {
            switch segment {
            case .text(let text):
                output.append(NSAttributedString(
                    string: text,
                    attributes: [.font: font, .foregroundColor: color]
                ))
            case .image(let image, let pixelSize):
                let attachment = NSTextAttachment()
                attachment.image = UIImage(cgImage: image)
                let sourceSize = pixelSize ?? CGSize(width: image.width, height: image.height)
                let ratio = sourceSize.height > 0 ? min(sourceSize.width / sourceSize.height, 4) : 1
                let height = ceil(font.lineHeight * 1.15)
                attachment.bounds = CGRect(
                    x: 0,
                    y: floor((font.capHeight - height) / 2),
                    width: ceil(height * ratio),
                    height: height
                )
                output.append(NSAttributedString(attachment: attachment))
            }
        }
        return output
    }
}

// MARK: - UIFont Extension

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
