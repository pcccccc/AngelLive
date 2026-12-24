//
//  SubCategoryCell.swift
//  AngelLive
//
//  Created by pangchong on 10/22/25.
//

import UIKit
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import Kingfisher

/// 子分类网格单元格
class SubCategoryCell: UICollectionViewCell {
    static let identifier = "SubCategoryCell"

    // MARK: - UI Components

    private var iconURL: URL?
    private var liveType: LiveType?
    private var loadedIconSize: CGSize = .zero
    private var loadedScale: CGFloat = 0

    // 让预处理的小图透出系统底色，标题仍使用原有的语义文字色。
    private let backImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.alpha = 0.24
        imageView.layer.cornerRadius = 8
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let imageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        imageView.layer.cornerRadius = 8
        imageView.layer.masksToBounds = true
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = UIColor(AppConstants.Colors.primaryText)
        label.numberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    // MARK: - Initialization

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setupUI() {
        contentView.backgroundColor = UIColor(AppConstants.Colors.secondaryBackground)
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true

        contentView.addSubview(backImageView)

        // 添加前景图片和标题
        contentView.addSubview(imageView)
        contentView.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            // 背景图片铺满整个cell
            backImageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            backImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            backImageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            backImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            // 前景图片
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            imageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            imageView.widthAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: 0.6),
            imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor),

            // 标题
            titleLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8)
        ])
    }

    // MARK: - Public Methods

    override func prepareForReuse() {
        super.prepareForReuse()
        resetImages()
        titleLabel.text = nil
    }

    private func resetImages() {
        iconURL = nil
        liveType = nil
        loadedIconSize = .zero
        for view in [imageView, backImageView] {
            view.kf.cancelDownloadTask()
            // 清除请求标识，防止已在读取磁盘缓存的旧图覆盖复用后的本地图标。
            view.kf.setImage(with: nil as URL?)
        }
    }

    func configure(with category: LiveCategoryModel, platformIcon: String, liveType: LiveType? = nil) {
        titleLabel.text = category.title
        if iconURL != nil { resetImages() }
        self.liveType = liveType
        if !category.icon.isEmpty, let url = URL(string: category.icon) {
            iconURL = url
            setNeedsLayout()
        } else {
            // 没有分类图标时使用平台图标
            let platformImage = UIImage(named: platformIcon)
            imageView.image = platformImage
            backImageView.image = platformImage
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = imageView.bounds.size
        let scale = traitCollection.displayScale
        guard let iconURL, size.width > 0, size.height > 0, scale > 0,
              size != loadedIconSize || scale != loadedScale else { return }
        loadedIconSize = size
        loadedScale = scale

        // UIKit 的 Kingfisher 默认异步读取磁盘。以实际布局尺寸处理前景，背景只需小图。
        let source = PluginImageLoading.source(for: iconURL, liveType: liveType)
        let options: KingfisherOptionsInfo = [.backgroundDecode, .scaleFactor(scale)]
            + PluginImageLoading.options(for: liveType)
        imageView.kf.setImage(
            with: source,
            options: options + [.processor(DownsamplingImageProcessor(size: size))]
        )
        let backdrop = DownsamplingImageProcessor(size: CGSize(width: 24, height: 24))
            |> BlurImageProcessor(blurRadius: 4)
        backImageView.kf.setImage(with: source, options: options + [.processor(backdrop)])
    }
}
