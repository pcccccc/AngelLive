import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

/// 二维码仅编码局域网输入页。收到的地址先填草稿，用户确认后才加入节目源列表。
struct TVGuideURLDrawer: View {
    @Bindable var draft: PlaylistGuideDraft
    let service: RemoteInputService?
    let consumedInput: (UUID) -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @FocusState private var field: Field?
    private enum Field { case input, confirm, close }

    var body: some View {
        ZStack(alignment: .trailing) {
            TVSurface.drawerScrim
            VStack(spacing: 18) {
                Text(draft.editor == "" ? "添加自定义节目源" : "编辑节目源")
                    .font(TVTypography.sectionTitle).accessibilityAddTraits(.isHeader)
                Text("手机扫码输入").font(TVTypography.panelSection)
                code
                    .frame(width: 304, height: 304)
                    .padding(28)
                    .background(TVSurface.cardFill, in: .rect(cornerRadius: 28, style: .continuous))
                Text(service == nil ? "离线演练，可用遥控器输入" : "请将手机连接至同一局域网，填写地址后提交")
                    .font(TVTypography.cardMeta).foregroundStyle(.secondary)
                TextField("节目源 URL", text: $draft.address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(TVTypography.cardTitle).focused($field, equals: .input)
                    .onSubmit { field = .confirm }
                if let error = draft.error {
                    Text(error).font(TVTypography.cardMeta).foregroundStyle(Color.guideRGB(0xFF958B))
                }
                TVGuideAction(draft.editor == "" ? "添加" : "完成", symbol: "checkmark", primary: true) {
                    draft.applyAddress()
                    if draft.editor == nil { close() } else { field = .input }
                }
                .disabled(draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .focused($field, equals: .confirm)
                TVGuideAction("取消", symbol: "xmark", action: close)
                    .focused($field, equals: .close)
            }
            .padding(24)
            .frame(width: 640, height: 1000)
            .background(Color.guideRGB(0x1A1D25), in: .rect(cornerRadius: 28, style: .continuous))
            .padding(.trailing, TVLayout.drawerSideInset)
        }
        .ignoresSafeArea().preferredColorScheme(.dark)
        .defaultFocus($field, .input)
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { service?.refreshNetworkAddressIfNeeded() }
        }
        .onChange(of: service?.lastEvent?.id) {
            guard draft.editor != nil, let event = service?.lastEvent else { return }
            consumedInput(event.id)
            switch event.field {
            case .url: draft.address = event.value
            case .config:
                guard let address = event.url else { return }
                draft.address = address
            case .title, .search, .cookie: return
            }
            field = .confirm
        }
        .tvBackCommand(perform: close)
    }

    @ViewBuilder private var code: some View {
        if let service {
            if service.isRunning, !service.localIPAddress.isEmpty {
                TVRenderedQRCode(payload: "http://\(service.localIPAddress):\(service.port)/config", side: 304)
                    .accessibilityLabel("用手机输入节目源地址")
            } else if service.isStarting {
                ProgressView("正在启动远程输入…").font(TVTypography.cardMeta)
            } else {
                VStack(spacing: 16) {
                    Text("无法扫码，请检查局域网连接。").font(TVTypography.cardMeta)
                    TVGuideAction("重试", symbol: "arrow.clockwise", action: service.refreshNetworkAddressIfNeeded)
                }
            }
        } else {
            #if DEBUG
            TVRenderedQRCode(payload: "https://guide.example.invalid/input", side: 304)
                .accessibilityLabel("离线演练二维码")
            #endif
        }
    }
}
