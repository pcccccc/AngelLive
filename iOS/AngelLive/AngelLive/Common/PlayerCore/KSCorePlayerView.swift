#if canImport(KSPlayer)

//
//  KSCorePlayerView.swift
//  AngelLive
//
//  Forked and modified from KSPlayer by kintan
//  Created by pangchong on 10/26/25.
//

import Foundation
import SwiftUI
import KSPlayer
import KSPlayerUI
import AngelLiveCore

public struct KSCorePlayerView: View {
    @ObservedObject
    private var config: KSVideoPlayer.Coordinator
    public let url: URL
    public let options: KSOptions
    @Binding
    private var title: String
    private let subtitleDataSource: SubtitleDataSource?
    private let usesCoordinatorCallbacks: Bool
    private let onPlaybackStateChanged: ((KSPlayerLayer, KSPlayerState) -> Void)?
    private let onPlaybackFinished: ((KSPlayerLayer, Error?) -> Void)?

    public init(
        config: KSVideoPlayer.Coordinator,
        url: URL,
        options: KSOptions,
        title: Binding<String>,
        subtitleDataSource: SubtitleDataSource?,
        usesCoordinatorCallbacks: Bool = false,
        onPlaybackStateChanged: ((KSPlayerLayer, KSPlayerState) -> Void)? = nil,
        onPlaybackFinished: ((KSPlayerLayer, Error?) -> Void)? = nil
    ) {
        self.config = config
        self.url = url
        self.options = options
        _title = title
        self.subtitleDataSource = subtitleDataSource
        self.usesCoordinatorCallbacks = usesCoordinatorCallbacks
        self.onPlaybackStateChanged = onPlaybackStateChanged
        self.onPlaybackFinished = onPlaybackFinished
    }

    public var body: some View {
        player
            .onBufferChanged { bufferedCount, consumeTime in
                KSLog("bufferedCount:\(bufferedCount),consumeTime:\(consumeTime)")
            }
        // KSPlayer 3.1.0 起 translationView() 不再 public,字幕翻译已下沉到 KSPlayer 内部 KSCorePlayerView,
        // 外部不需要再显式叠这层,删掉避免 'inaccessible due to internal protection level' 编译报错。
        #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        #if !os(iOS)
        .focusable(!config.isMaskShow)
        #endif
        #if !os(visionOS)
        .onKeyPressLeftArrow {
            config.skip(interval: -15)
        }
        .onKeyPressRightArrow {
            config.skip(interval: 15)
        }
        .onKeyPressSapce {
            if config.state.isPlaying {
                config.playerLayer?.pause()
            } else {
                config.playerLayer?.play()
            }
        }
        #endif
        #if os(macOS)
        .navigationTitle(title)
        .onTapGesture(count: 2) {
            guard let view = config.playerLayer?.player.view else {
                return
            }
            view.window?.toggleFullScreen(nil)
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
        .onExitCommand {
            config.playerLayer?.player.view.exitFullScreenMode()
        }
        .onMoveCommand { direction in
            switch direction {
            case .left:
                config.skip(interval: -15)
            case .right:
                config.skip(interval: 15)
            case .up:
                config.playerLayer?.player.playbackVolume += 0.2
            case .down:
                config.playerLayer?.player.playbackVolume -= 0.2
            @unknown default:
                break
            }
        }
        #endif
    }

    private var player: KSVideoPlayer {
        let player = KSVideoPlayer(coordinator: config, url: url, options: options)
        // Live playback installs its state and finish callbacks together with the media clock.
        guard !usesCoordinatorCallbacks else { return player }
        let configured = player.onStateChanged { playerLayer, state in
            if state == .readyToPlay {
                if let subtitleDataSource {
                    config.playerLayer?.subtitleModel.addSubtitle(dataSource: subtitleDataSource)
                }
                if let movieTitle = playerLayer.player.dynamicInfo.metadata["title"] {
                    title = movieTitle
                }
            }
            onPlaybackStateChanged?(playerLayer, state)
        }
        // 未注入结束事件时，保留播放器自己的回调。
        if let onPlaybackFinished {
            return configured.onFinish(onPlaybackFinished)
        }
        return configured
    }
}

extension KSCorePlayerView: Equatable {
    public nonisolated static func == (lhs: KSCorePlayerView, rhs: KSCorePlayerView) -> Bool {
        lhs.url == rhs.url
    }
}

#endif
