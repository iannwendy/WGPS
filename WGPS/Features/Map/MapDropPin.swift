import MapKit
import SwiftUI
import UIKit

/// Dark-glass map drop pin with Remove popover and long-press drag repositioning.
struct MapDropPin: View {
    var selected: Bool
    var isDragging: Bool
    var onSelect: () -> Void
    var onRemove: () -> Void
    var onDragBegan: () -> Void
    var onDragMoved: (CGPoint) -> Void
    var onDragEnded: () -> Void

    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    var body: some View {
        let _ = appLanguageRaw
        VStack(spacing: 6) {
            if selected && !isDragging {
                Button(action: onRemove) {
                    Label(L10n.tr("map.pin.remove"), systemImage: "trash.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WGPSTheme.rose)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .wgpsGlass(.regular, in: Capsule())
                .contentShape(Capsule())
                .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }

            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(WGPSTheme.amber.opacity(0.24))
                        .frame(width: isDragging ? 46 : 36, height: isDragging ? 46 : 36)

                    Image(systemName: "mappin.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(WGPSTheme.mintInk, WGPSTheme.amber)
                        .font(.system(size: isDragging ? 38 : 32))
                        .shadow(color: .black.opacity(0.45), radius: isDragging ? 10 : 4, y: 2)
                }
                .offset(y: isDragging ? -10 : 0)

                Circle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: isDragging ? 10 : 6, height: isDragging ? 5 : 3)
            }
        }
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelect()
        }
        .gesture(dragGesture)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: selected)
        .animation(.easeOut(duration: 0.15), value: isDragging)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(selected ? L10n.tr("map.pin.selected_a11y") : L10n.tr("map.pin.target_a11y"))
        .accessibilityHint(L10n.tr("map.pin.drag_hint_a11y"))
    }

    private var dragGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.32)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: GlobalCoordinateSpace.global))
            .onChanged { value in
                switch value {
                case .first(true):
                    break
                case .second(true, let drag):
                    if let drag {
                        if !isDragging {
                            onDragBegan()
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                        onDragMoved(drag.location)
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                onDragEnded()
            }
    }
}
