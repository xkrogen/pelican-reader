import SwiftUI

extension View {
    func actionHint(_ title: String) -> some View {
        modifier(ActionHint(title: title))
    }
}

private struct ActionHint: ViewModifier {
    let title: String
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .help(title)
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                visible = true
            })
            .popover(isPresented: $visible) {
                Text(title).font(.subheadline.weight(.medium)).padding(14)
                    .presentationCompactAdaptation(.popover)
                    .task {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { visible = false }
                    }
            }
    }
}

struct ActionIcon: View {
    let title: String
    let symbol: String
    var symbolSize: CGFloat = 20
    var targetSize: CGFloat = 50
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .frame(width: targetSize, height: targetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .actionHint(title)
    }
}
