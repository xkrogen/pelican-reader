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
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 50, height: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .actionHint(title)
    }
}
