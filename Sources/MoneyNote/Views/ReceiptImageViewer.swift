import SwiftUI
import UIKit

struct ReceiptImagePreviewItem: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
}

struct ReceiptImageViewer: View {
    @Environment(\.dismiss) private var dismiss

    let item: ReceiptImagePreviewItem

    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    private let minimumScale: CGFloat = 1
    private let maximumScale: CGFloat = 5

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            GeometryReader { proxy in
                Image(uiImage: item.image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .contentShape(Rectangle())
                    .gesture(magnificationGesture)
                    .simultaneousGesture(dragGesture)
                    .onTapGesture(count: 2) {
                        toggleZoom()
                    }
                    .accessibilityLabel(item.title)
                    .accessibilityHint("双指缩放，双击放大或还原")
                    .accessibilityAction(named: Text("还原")) {
                        resetZoom()
                    }
            }

            controls
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
    }

    private var controls: some View {
        VStack {
            HStack(spacing: 12) {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.black.opacity(0.52), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭图片预览")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()

            if scale > minimumScale + 0.01 {
                Button {
                    resetZoom()
                } label: {
                    Label("还原", systemImage: "arrow.counterclockwise")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .background(Color.black.opacity(0.52), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("还原图片比例")
                .padding(.bottom, 12)
            }
        }
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                scale = clampedScale(settledScale * value.magnification)
            }
            .onEnded { value in
                let finalScale = clampedScale(settledScale * value.magnification)
                if finalScale <= minimumScale + 0.01 {
                    resetZoom()
                } else {
                    settledScale = finalScale
                    scale = finalScale
                    settledOffset = offset
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard scale > minimumScale + 0.01 else { return }
                offset = CGSize(
                    width: settledOffset.width + value.translation.width,
                    height: settledOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                guard scale > minimumScale + 0.01 else {
                    offset = .zero
                    settledOffset = .zero
                    return
                }
                settledOffset = offset
            }
    }

    private func clampedScale(_ value: CGFloat) -> CGFloat {
        min(max(value, minimumScale), maximumScale)
    }

    private func toggleZoom() {
        withAnimation(.snappy(duration: 0.24)) {
            if settledScale > minimumScale + 0.01 {
                resetZoom()
            } else {
                scale = 2
                settledScale = 2
                offset = .zero
                settledOffset = .zero
            }
        }
    }

    private func resetZoom() {
        withAnimation(.snappy(duration: 0.24)) {
            scale = minimumScale
            settledScale = minimumScale
            offset = .zero
            settledOffset = .zero
        }
    }
}
