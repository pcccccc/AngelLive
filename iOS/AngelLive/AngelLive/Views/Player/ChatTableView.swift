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
    let topSpacing: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var showJumpToLatest: Bool
    @Binding var scrollToBottomRequest: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(initial: messages)
    }

    func makeUIView(context: Context) -> UITableView {
        let tableView = ChatListTableView(frame: .zero, style: .plain)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.keyboardDismissMode = .interactive
        tableView.estimatedRowHeight = 44
        tableView.rowHeight = UITableView.automaticDimension
        // 单元格自身的上边距也计入标题行到首条气泡的间距。
        tableView.contentInset.top = max(0, topSpacing - AppConstants.Spacing.xs)
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 4))
        footer.backgroundColor = .clear
        tableView.tableFooterView = footer
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.register(ChatBubbleCapsuleCell.self, forCellReuseIdentifier: ChatBubbleCapsuleCell.reuseIdentifier)
        tableView.register(ChatBubbleRoundedCell.self, forCellReuseIdentifier: ChatBubbleRoundedCell.reuseIdentifier)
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
        context.coordinator.update(messages: messages, tableView: uiView)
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
        private var messages: [ChatMessage] { displayed.rows }
        private(set) var userHasScrolledUp = false {
            didSet {
                if oldValue != userHasScrolledUp { publishJumpVisibility() }
            }
        }
        private var isScrollingToLatest = false
        private var cachedCellTypes: [UUID: Bool] = [:] // true = capsule, false = rounded
        private var lastTableWidth: CGFloat = 0
        private var resources = ChatBubbleResources(traits: .current)
        var setShowJumpToLatest: ((Bool) -> Void)?

        init(initial: LiveChatHistory) {
            displayed = initial
        }

        func publishJumpVisibility() {
            Task { @MainActor [weak self] in
                guard let self else { return }
                setShowJumpToLatest?(userHasScrolledUp)
            }
        }

        func update(messages next: LiveChatHistory, tableView: UITableView) {
            if next.generation != displayed.generation || next.endIndex < displayed.endIndex {
                pending = nil
                userHasScrolledUp = false
                isScrollingToLatest = false
                cachedCellTypes.removeAll()
                resources = ChatBubbleResources(traits: tableView.traitCollection)
                self.displayed = next
                tableView.contentInset.bottom = 0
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
                cachedCellTypes[message.id] = nil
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

        /// 程序化滚动到底部（不触发 userHasScrolledUp）
        private func programmaticScrollToBottom(in tableView: UITableView, animated: Bool) {
            let row = messages.count - 1
            guard row >= 0, tableView.bounds.height > 0 else { return }
            let top = tableView.adjustedContentInset.top
            let systemBottom = tableView.adjustedContentInset.bottom - tableView.contentInset.bottom
            let lastRow = tableView.rectForRow(at: IndexPath(row: row, section: 0))
            let viewportHeight = tableView.bounds.height
            let proposed = max(-top, lastRow.maxY - viewportHeight + systemBottom)
            let aligned = rowAlignedOffset(proposed, in: tableView)
            // Leave room after the last row when aligning the leading edge to a full bubble.
            let bottomInset = max(0, aligned + viewportHeight - tableView.contentSize.height - systemBottom)
            if tableView.contentInset.bottom != bottomInset {
                tableView.contentInset.bottom = bottomInset
            }
            let target = CGPoint(x: tableView.contentOffset.x, y: aligned)
            isScrollingToLatest = animated && tableView.contentOffset != target
            tableView.setContentOffset(target, animated: isScrollingToLatest)
        }

        func restoreLatestPosition(afterLayout tableView: UITableView) {
            let traits = tableView.traitCollection
            let fontChanged = !resources.matches(traits)
            if fontChanged || tableView.bounds.width != lastTableWidth {
                lastTableWidth = tableView.bounds.width
                if fontChanged { resources = ChatBubbleResources(traits: traits) }
                cachedCellTypes.removeAll()
                if let visible = tableView.indexPathsForVisibleRows, !visible.isEmpty {
                    UIView.performWithoutAnimation {
                        tableView.reloadRows(at: visible, with: .none)
                    }
                }
            }
            if !userHasScrolledUp, !isScrollingToLatest {
                programmaticScrollToBottom(in: tableView, animated: false)
            }
        }

        private func rowAlignedOffset(
            _ proposed: CGFloat, in tableView: UITableView, maximumOffset: CGFloat = .infinity
        ) -> CGFloat {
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
            let followingOffset = row.maxY - top
            return followingOffset <= maximumOffset ? followingOffset : row.minY - top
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
        
        /// 判断消息是否为单行（使用胶囊样式）
        private func isSingleLine(message: ChatMessage, tableWidth: CGFloat) -> Bool {
            if let cached = cachedCellTypes[message.id] {
                return cached
            }
            
            let horizontalPadding: CGFloat = 16 * 2  // cell 左右边距
            let bubblePadding: CGFloat = 12 * 2      // bubble 内边距
            let spacing: CGFloat = 8                  // userName 和 message 之间的间距
            
            let availableWidth = tableWidth - horizontalPadding - bubblePadding
            
            let font = resources.font
            let userNameFont = resources.userNameFont
            
            if message.isSystemMessage {
                let iconWidth: CGFloat = 14 + spacing
                let textWidth = availableWidth - iconWidth
                let messageSize = (message.message as NSString).boundingRect(
                    with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: resources.systemFont],
                    context: nil
                )
                let isSingle = messageSize.height <= font.lineHeight + 2
                cachedCellTypes[message.id] = isSingle
                return isSingle
            } else {
                let userNameSize = (message.userName as NSString).boundingRect(
                    with: CGSize(width: .greatestFiniteMagnitude, height: font.lineHeight),
                    options: [.usesLineFragmentOrigin],
                    attributes: [.font: userNameFont],
                    context: nil
                )
                let textWidth = availableWidth - userNameSize.width - spacing
                let contentWidth = Self.estimatedContentWidth(
                    for: message.segments,
                    fallbackText: message.message,
                    font: font
                )
                let isSingle = textWidth > 0 && contentWidth <= textWidth
                cachedCellTypes[message.id] = isSingle
                return isSingle
            }
        }

        private static func estimatedContentWidth(
            for segments: [DanmakuDisplaySegment],
            fallbackText: String,
            font: UIFont
        ) -> CGFloat {
            let width = segments.reduce(CGFloat.zero) { result, segment in
                switch segment {
                case .text(let text):
                    return result + (text as NSString).size(withAttributes: [.font: font]).width
                case .image(let image):
                    let ratio: CGFloat
                    if let size = image.pixelSize, size.width > 0, size.height > 0 {
                        ratio = min(size.width / size.height, 4)
                    } else {
                        ratio = 1
                    }
                    return result + ceil(font.lineHeight * 1.15 * ratio)
                }
            }
            if width > 0 { return width }
            return (fallbackText as NSString).size(withAttributes: [.font: font]).width
        }

        // MARK: - UITableViewDataSource

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            messages.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            if cachedCellTypes.isEmpty { lastTableWidth = tableView.bounds.width }
            let message = messages[indexPath.row]
            let useCapsule = isSingleLine(message: message, tableWidth: tableView.bounds.width)
            
            if useCapsule {
                guard let cell = tableView.dequeueReusableCell(withIdentifier: ChatBubbleCapsuleCell.reuseIdentifier, for: indexPath) as? ChatBubbleCapsuleCell else {
                    return UITableViewCell()
                }
                cell.configure(with: message, resources: resources)
                return cell
            } else {
                guard let cell = tableView.dequeueReusableCell(withIdentifier: ChatBubbleRoundedCell.reuseIdentifier, for: indexPath) as? ChatBubbleRoundedCell else {
                    return UITableViewCell()
                }
                cell.configure(with: message, resources: resources)
                return cell
            }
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
            let inset = tableView.adjustedContentInset
            let bottom = max(-inset.top, tableView.contentSize.height - tableView.bounds.height + inset.bottom)
            let proposed = targetContentOffset.pointee.y
            let aligned = rowAlignedOffset(proposed, in: tableView, maximumOffset: bottom)
            if aligned <= bottom { targetContentOffset.pointee.y = aligned }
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
            let contentHeight = scrollView.contentSize.height
            let visibleHeight = scrollView.bounds.height
            
            let threshold: CGFloat = 80
            let offsetY = scrollView.contentOffset.y
            let maxOffset = contentHeight - visibleHeight + scrollView.adjustedContentInset.bottom
            
            if contentHeight <= visibleHeight || offsetY >= maxOffset - threshold {
                scrollToBottom(in: tableView, animated: false)
            }
        }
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
        guard bounds.size != viewportSize || contentHeight != contentSize.height ||
                contentSizeCategory != traitCollection.preferredContentSizeCategory ||
                legibilityWeight != traitCollection.legibilityWeight else { return }
        viewportSize = bounds.size
        contentHeight = contentSize.height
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
        let value = ChatBubbleContent(message: message, font: font, color: textColor)
        content.setObject(value, forKey: message.id as NSUUID)
        return value
    }

    func evict(_ id: UUID) {
        content.removeObject(forKey: id as NSUUID)
    }
}

// MARK: - Base Cell Class

private class ChatBubbleBaseCell: UITableViewCell {
    let bubbleView = UIView()
    let stackView = UIStackView()
    let iconView = UIImageView()
    let userNameLabel = UILabel()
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
        stackView.alignment = .firstBaseline
        stackView.spacing = 8
        stackView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.addSubview(stackView)
        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(userNameLabel)
        stackView.addArrangedSubview(messageLabel)

        iconView.image = UIImage(systemName: "info.circle.fill")
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = UIColor.systemYellow.withAlphaComponent(0.8)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // Allow UIStackView's zero-width constraint to take precedence when hidden.
        let iconWidth = iconView.widthAnchor.constraint(equalToConstant: 14)
        iconWidth.priority = UILayoutPriority(999)

        userNameLabel.numberOfLines = 1
        userNameLabel.setContentHuggingPriority(.required, for: .horizontal)
        userNameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        userNameLabel.adjustsFontForContentSizeCategory = true

        messageLabel.numberOfLines = 0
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
        iconView.isHidden = !message.isSystemMessage
        userNameLabel.isHidden = message.isSystemMessage

        if message.isSystemMessage {
            representedContent = nil
            messageLabel.text = message.message
            messageLabel.textColor = UIColor.systemYellow.withAlphaComponent(0.9)
            messageLabel.font = resources.systemFont

            bubbleView.backgroundColor = UIColor.black.withAlphaComponent(AppConstants.PlayerUI.Opacity.overlayMedium)
            bubbleView.layer.borderColor = UIColor.systemYellow.withAlphaComponent(0.3).cgColor
            bubbleView.layer.borderWidth = 0.5
        } else {
            userNameLabel.font = resources.userNameFont
            userNameLabel.text = message.userName
            userNameLabel.textColor = chatUserColor(for: message.userName)
            messageLabel.font = resources.font
            messageLabel.textColor = resources.textColor
            let content = resources.content(for: message)
            representedContent = content
            messageLabel.attributedText = content.text

            bubbleView.backgroundColor = UIColor.black.withAlphaComponent(1 / 3)
            bubbleView.layer.borderColor = UIColor.white.withAlphaComponent(0.086).cgColor
            bubbleView.layer.borderWidth = 0.5
        }
    }

    private func chatUserColor(for userName: String) -> UIColor {
        let colors: [UIColor] = [
            .systemBlue, .systemGreen, .systemOrange, .systemPurple,
            .systemPink, .systemCyan, .systemMint, .systemIndigo
        ]
        let index = abs(userName.hashValue % colors.count)
        return colors[index]
    }
}

/// A message keeps its resolved text (or in-flight request) across cell reuse and resizing.
private final class ChatBubbleContent {
    weak var cell: ChatBubbleBaseCell?
    private(set) var text: NSAttributedString
    private var contentTask: Task<Void, Never>?

    init(message: ChatMessage, font: UIFont, color: UIColor) {
        text = Self.fallbackAttributedText(
            segments: message.segments,
            message: message.message,
            font: font,
            color: color
        )

        guard message.segments.contains(where: { segment in
            if case .image = segment { return true }
            return false
        }) else { return }

        let segments = message.segments
        let fallback = message.message
        contentTask = Task { [weak self] in
            let resolved = await DanmakuContentResolver.resolve(segments)
            guard !Task.isCancelled, let self else { return }
            self.text = Self.attributedText(
                resolved: resolved,
                fallback: fallback,
                font: font,
                color: color
            )
            self.cell?.messageLabel.attributedText = self.text
            self.cell?.setNeedsLayout()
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

// MARK: - Capsule Cell (单行，胶囊圆角)

private final class ChatBubbleCapsuleCell: ChatBubbleBaseCell {
    static let reuseIdentifier = "ChatBubbleCapsuleCell"
    
    override func configure(with message: ChatMessage, resources: ChatBubbleResources) {
        super.configure(with: message, resources: resources)
        // ★ 关键:configure 时 bounds.height 还是 0,不能靠它算圆角。
        // 先按字体度量给一个「稳定的非零」估算圆角,保证即使后续 layoutSubviews
        // 没能以正确高度回调(全屏切换后的首个布局 pass 常见 height≈0,且不保证再回调,
        // 要手动滚动才修),气泡也始终是胶囊而非直角。
        bubbleView.layer.cornerRadius = (ceil(resources.font.lineHeight) + 8 * 2) / 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 有真实高度时精修成精确胶囊;height==0 的测量 pass 跳过,保留 configure 的估算值,
        // 绝不把 cornerRadius 写回 0(那正是切换后变直角的根因)。
        let h = bubbleView.bounds.height
        guard h > 0 else { return }
        bubbleView.layer.cornerRadius = h / 2
    }
}

// MARK: - Rounded Cell (多行，固定圆角)

private final class ChatBubbleRoundedCell: ChatBubbleBaseCell {
    static let reuseIdentifier = "ChatBubbleRoundedCell"

    private static let cornerRadius: CGFloat = 12

    override func configure(with message: ChatMessage, resources: ChatBubbleResources) {
        super.configure(with: message, resources: resources)
        bubbleView.layer.cornerRadius = Self.cornerRadius
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 重申固定圆角,防止全屏切换的布局/复用过程中 layer 圆角被重置成直角。
        bubbleView.layer.cornerRadius = Self.cornerRadius
    }
}

// MARK: - UIFont Extension

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
