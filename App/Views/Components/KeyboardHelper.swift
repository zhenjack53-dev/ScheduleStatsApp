import SwiftUI
import UIKit

extension View {
    /// 统一为包含输入框的页面提供：
    /// 1. 滑动列表/表单时自动收起键盘
    /// 2. 键盘顶部工具栏右侧增加「完成」按钮一键关闭输入法
    func keyboardDismissible() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil,
                            from: nil,
                            for: nil
                        )
                    }
                    .fontWeight(.semibold)
                }
            }
    }
}
