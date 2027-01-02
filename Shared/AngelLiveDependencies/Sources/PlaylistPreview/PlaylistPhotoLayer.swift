import AngelLiveCore
import SwiftUI

enum PlaylistPosterGeometry {
    static func needsBackdrop(_ size: CGSize) -> Bool {
        size.height <= 0 || !(1.52...2.02).contains(size.width / size.height)
    }
}

extension PlaylistCoverSize {
    func railHeight(progress: Double?, badge: Bool) -> CGFloat {
        guard progress.map({ (0...1).contains($0) }) == true || (!switcher && badge) else { return 0 }
        switch self {
        case .standard, .desktop: return badge ? 36 : 24
        case .compact: return 18
        case .television: return 38
        case .switcher: return 16
        case .televisionSwitcher: return 28
        }
    }
}

struct PlaylistPhotoLayer: View {
    let photo: PlaylistPhoto
    let size: PlaylistCoverSize
    let progress: Double?
    let badge: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var previous: PlaylistPhoto?
    @State private var displayed: PlaylistPhoto?
    @State private var visible = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.metrics.radius, style: .continuous)
        let rail = size.railHeight(progress: progress, badge: badge)
        let immediate = photo.candidate.level == .watchedSnapshot || reduced
        GeometryReader { proxy in
            ZStack {
                if let previous, !immediate { picture(previous, bounds: proxy.size) }
                picture(photo, bounds: proxy.size).opacity(immediate || visible ? 1 : 0)
            }
        }
        .onChange(of: photo.id, initial: true) { _, _ in
            let keep = displayed.map {
                $0.candidate.identity == photo.candidate.identity &&
                $0.candidate.programme == photo.candidate.programme &&
                $0.candidate.level.rawValue >= photo.candidate.level.rawValue &&
                !$0.candidate.isExternalPoster
            } ?? false
            previous = keep && !immediate ? displayed : nil
            displayed = photo
            if immediate {
                visible = true
            } else {
                visible = false
            }
        }
        .task(id: photo.id) {
            guard !immediate else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) { visible = true }
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            previous = nil
        }
        .overlay(alignment: .bottom) {
            if rail > 0 {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(0.16), location: 0.45),
                    .init(color: .black.opacity(contrast == .increased ? 0.58 : 0.46), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: rail)
            }
        }
        .overlay(alignment: .bottom) {
            PlaylistCoverProgressBar(progress: progress, size: size, surfaceLuminance: 0, photograph: true)
        }
        .clipShape(shape)
        #if !os(tvOS)
        .overlay {
            shape.strokeBorder(scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.06), lineWidth: 1 / scale)
        }
        #endif
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func picture(_ value: PlaylistPhoto, bounds: CGSize) -> some View {
        let photo = Image(decorative: value.image, scale: 1).resizable().interpolation(.high)
        if value.soft {
            photo.scaledToFill()
                .frame(width: bounds.width, height: bounds.height)
                .scaleEffect(1.35).blur(radius: 24)
                .overlay(.black.opacity(0.42))
                .overlay {
                    photo.scaledToFit().mask {
                        GeometryReader { box in
                            let sides = box.size.width < bounds.width - 0.5
                            let edge = min(0.5, 8 / max(1, sides ? box.size.width : box.size.height))
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0), .init(color: .white, location: edge),
                                .init(color: .white, location: 1 - edge), .init(color: .clear, location: 1)
                            ], startPoint: sides ? .leading : .top, endPoint: sides ? .trailing : .bottom)
                        }
                    }
                }
        } else {
            photo.scaledToFill().frame(width: bounds.width, height: bounds.height)
        }
    }
}
