//
//  QRCodeGenerator.swift
//  AngelLive
//
//  Created by Claude on 11/1/25.
//

import AngelLiveCore
import SwiftUI
import UIKit

/// Only the presenting view retains the current code and its input.
struct FullUIQRCodeImage: View {
    let payload: String
    var suppliedPNG: Data?
    let side: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var result: (request: Request, image: UIImage)?

    private struct Request: Equatable {
        let payload: String
        let suppliedPNG: Data?
        let pixelSize: Int
    }

    var body: some View {
        let request = Request(payload: payload, suppliedPNG: suppliedPNG, pixelSize: Int((side * displayScale).rounded()))
        Group {
            if let result, result.request == request {
                Image(uiImage: result.image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(width: side, height: side)
        .task(id: request) {
            guard result?.request != request else { return }
            result = nil
            let image: UIImage?
            if let data = request.suppliedPNG, let decoded = await Self.decode(data) {
                image = decoded
            } else {
                image = await SharedQRCodeRenderer.uiImage(request.payload, pixelSize: request.pixelSize)
            }
            guard !Task.isCancelled else { return }
            result = (request, image ?? UIImage(systemName: "xmark.circle") ?? UIImage())
        }
    }

    @concurrent
    nonisolated private static func decode(_ data: Data) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return UIImage(data: data)?.preparingForDisplay()
    }
}
