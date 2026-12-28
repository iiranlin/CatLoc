import SwiftUI

@MainActor
final class CatLocFeedback: ObservableObject {
    struct Notice {
        var title = L("提示")
        let message: String
        var confirmLabel = L("确定")
        var onConfirm: (() -> Void)?
    }

    @Published var notice: Notice?

    func show(_ message: String) {
        guard notice?.onConfirm == nil else { return }
        notice = Notice(message: message)
    }

    func confirm(title: String, message: String, button: String, action: @escaping () -> Void) {
        notice = Notice(title: title, message: message, confirmLabel: button, onConfirm: action)
    }
}

extension View {
    @MainActor
    func catLocAlert(_ feedback: CatLocFeedback, enabled: Bool = true) -> some View {
        alert(
            feedback.notice?.title ?? L("提示"),
            isPresented: Binding(
                get: { enabled && feedback.notice != nil },
                set: { if enabled && !$0 { feedback.notice = nil } }
            ),
            presenting: feedback.notice
        ) { notice in
            if let confirm = notice.onConfirm {
                Button("取消", role: .cancel) {}
                Button(notice.confirmLabel, role: .destructive, action: confirm)
            } else {
                Button("确定", role: .cancel) {}
            }
        } message: { notice in
            Text(notice.message)
        }
    }
}
