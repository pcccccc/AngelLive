import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI
import UIKit

@MainActor
struct RoomOriginalLinkMenu {
    let displayScale: CGFloat

    func actionImage(_ name: KubaiLineName, variant: KubaiLineVariant = .outline) -> UIImage {
        KubaiMenuTemplateImages.shared.uiImage(name, variant: variant, scale: displayScale)
    }

    func toast(_ name: KubaiLineName, variant: KubaiLineVariant = .outline, message: String) -> ToastValue {
        let icon = KubaiMenuTemplateImages.shared.image(
            name, size: 18, canvasSide: 20, strokeWidth: 2.2, variant: variant, displayScale: displayScale
        )
        return ToastValue(icon: icon, message: message)
    }

    @ViewBuilder
    func button(for room: LiveModel, presentToast: @escaping (ToastValue) -> Void) -> some View {
        if room.liveType != .placeholder {
            Button {
                copy(for: room, presentToast: presentToast)
            } label: {
                Label("复制原链接", kubaiMenuIcon: .copy, displayScale: displayScale)
            }
            .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
        }
    }

    /// UIKit 单元格由 collection view 接管长按。复制始终位于第一个破坏性操作之前。
    func configuration(
        for room: LiveModel?,
        toastPresenter: ((ToastValue) -> Void)?,
        actions: @escaping @MainActor () -> [UIAction]
    ) -> UIContextMenuConfiguration {
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var items = actions()
            if let room, room.liveType != .placeholder {
                let copyAction = UIAction(
                    title: "复制原链接",
                    image: actionImage(.copy),
                    attributes: PlatformHostBehavior.canResolveOriginalRoomURL(for: room) ? [] : .disabled
                ) { _ in
                    copy(for: room, presentToast: toastPresenter)
                }
                let index = items.firstIndex { $0.attributes.contains(.destructive) } ?? items.endIndex
                items.insert(copyAction, at: index)
            }
            return items.isEmpty ? nil : UIMenu(children: items)
        }
        configuration.preferredMenuElementOrder = .fixed
        return configuration
    }

    func copy(for room: LiveModel, presentToast: ((ToastValue) -> Void)?) {
        Task {
            guard let url = await resolve(for: room, presentToast: presentToast) else { return }
            UIPasteboard.general.string = url.absoluteString
            presentToast?(toast(.circleCheck, message: "已复制原链接"))
        }
    }

    func resolve(for room: LiveModel, presentToast: ((ToastValue) -> Void)?) async -> URL? {
        let url = await PlatformHostBehavior.resolveOriginalRoomURL(for: room)
        guard !Task.isCancelled else { return nil }
        if url == nil {
            presentToast?(toast(.triangleAlert, message: "当前资源未提供原链接"))
        }
        return url
    }
}
