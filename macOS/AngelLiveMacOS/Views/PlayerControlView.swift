//
//  PlayerControlView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/12/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AppKit

struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .foregroundStyle(.white.opacity(0.72))
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Text(value)
                .foregroundStyle(.white)
                .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

extension View {
    @ViewBuilder
    func adaptiveGlassEffectRoundedRect(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                self.glassEffect(.regular.interactive(interactive).tint(.black.opacity(0.6)), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableView {
        DraggableView()
    }

    func updateNSView(_ nsView: DraggableView, context: Context) {}
}

final class DraggableView: NSView {
    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}
