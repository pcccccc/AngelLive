import AngelLiveDependencies
import SwiftUI

struct PlaylistGuideRow: View {
    let programme: PlaylistProgramme
    let now: Date
    let drawer: Bool
    let expanded: Bool
    let showsSeparator: Bool
    let toggle: () -> Void

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 15
    @ScaledMetric(relativeTo: .footnote) private var briefSize = 13.5

    private var progress: Double? { programme.progress(at: now) }
    private var past: Bool { (programme.end ?? programme.start) <= now }
    private var detail: Bool { !programme.brief.isEmpty }
    private var muted: Color { .guideRGB(scheme == .dark ? 0x6C6C72 : 0x98989F) }

    @ViewBuilder var body: some View {
        if detail {
            Button(action: toggle) { contents.contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "简介已展开" : "简介已收起")
                .accessibilityHint(expanded ? "收起简介" : "展开简介")
        } else {
            contents.accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var contents: some View {
        if let progress, let end = programme.end {
            NowPlayingEPGRow(time: programme.timeRange, remaining: end.timeIntervalSince(now),
                             progress: progress, drawer: drawer) {
                headline.foregroundStyle(.primary)
            } description: {
                description
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: PlaylistProgramme.time(programme.start))
                    .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(past ? muted : .secondary)
                    .frame(width: 56, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    headline.foregroundStyle(past ? muted : .primary)
                    description
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .overlay(alignment: .bottom) {
                if showsSeparator { Color(uiColor: .separator).frame(height: 1 / scale).padding(.leading, 68) }
            }
        }
    }

    private var headline: some View {
        HStack(spacing: 6) {
            Text(verbatim: programme.title)
                .font(.system(size: progress == nil ? titleSize : titleSize + 1,
                              weight: progress != nil ? .semibold : past ? .regular : .medium))
                .lineLimit(expanded ? nil : progress == nil ? 1 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if detail {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var description: some View {
        if expanded && detail {
            Text(verbatim: programme.brief)
                .font(.system(size: briefSize))
                .foregroundStyle(.secondary)
                .lineSpacing(briefSize * 0.25)
                .frame(maxWidth: 320, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct NowPlayingEPGRow<Title: View, Description: View>: View {
    let time: String
    let remaining: TimeInterval
    let progress: Double
    let drawer: Bool
    @ViewBuilder let title: () -> Title
    @ViewBuilder let description: () -> Description
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption) private var size = 12
    private var dark: Bool { scheme == .dark }
    private var tint: Color { .guideRGB(dark ? 0xFF6B4A : 0xD84622) }
    private var background: Color {
        if drawer { return .guideRGB(0xE04E2A).opacity(0.22) }
        return dark ? .guideRGB(0xD84622).opacity(0.16) : .guideRGB(0xFFF3EE)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    status
                    hours
                    Spacer(minLength: 0)
                    minutes
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack { status; Spacer(minLength: 0); minutes }
                    hours
                }
            }
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(tint)
            .monospacedDigit()
            .padding(.bottom, 5)
            title().padding(.bottom, 8)
            GeometryReader { proxy in
                Capsule(style: .continuous).fill((dark ? Color.white : tint).opacity(0.16))
                    .overlay(alignment: .leading) {
                        Capsule(style: .continuous).fill(Color.guideRGB(dark ? 0xE04E2A : 0xD84622))
                            .frame(width: max(3, proxy.size.width * progress))
                    }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
            description().padding(.top, 6)
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .background(background, in: .rect(cornerRadius: drawer ? 12 : 14, style: .continuous))
    }

    private var status: some View {
        HStack(spacing: 5) {
            Circle().frame(width: 6, height: 6).accessibilityHidden(true)
            Text("正在播放")
        }
    }

    private var hours: some View {
        Text(verbatim: time).fontWeight(.medium).foregroundStyle(Color(uiColor: .secondaryLabel))
    }

    private var minutes: some View {
        Text(remaining < 60 ? "即将结束" : "剩余 \(Int(ceil(remaining / 60))) 分钟")
    }
}

struct PlaylistTimelineSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { index in
                HStack(spacing: 24) {
                    Capsule(style: .continuous).frame(width: 44, height: 12)
                    Capsule(style: .continuous).frame(height: 14).padding(.trailing, index.isMultiple(of: 2) ? 40 : 72)
                }
                .frame(height: 52)
            }
        }
        .foregroundStyle(.secondary.opacity(breathing && !reduceMotion ? 0.22 : 0.10))
        .onAppear { breathing = true }
        .animation(reduceMotion ? nil : .easeInOut(duration: 1.25).repeatForever(), value: breathing)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载节目单")
    }
}
