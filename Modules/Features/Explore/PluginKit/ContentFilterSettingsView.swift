import SwiftUI

/// 内容过滤词表设置 —— 该功能已移除，保留空视图以兼容既有导航入口。
struct ContentFilterSettingsView: View {
    var body: some View {
        ContentUnavailableView {
            Label("内容过滤词表已移除", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("该功能已不再使用。")
        }
    }
}
