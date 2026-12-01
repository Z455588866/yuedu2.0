import SwiftUI
import UniformTypeIdentifiers

/// 插件备份：导出全量备份（插件 + 词表 + 订阅）到文件，或从备份文件恢复。
struct PluginBackupView: View {
    @State private var message: String?
    @State private var showsImporter = false
    @State private var exportURL: URL?

    private var payload: PluginBackupExportPayload? {
        guard let data = PluginBackup.export() else { return nil }
        return PluginBackupExportPayload(data: data)
    }

    var body: some View {
        List {
            Section {
                Text(localized("导出包含全部已安装插件、内容过滤词表与订阅地址的备份文件。"))
                    .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                if let payload {
                    ShareLink(item: payload, preview: SharePreview(localized("插件备份"), image: Image(systemName: "puzzlepiece.extension"))) {
                        Label(localized("导出插件备份"), systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text(localized("导出"))
            }
            Section {
                Text(localized("从备份文件恢复插件与词表；已安装的同 ID 插件会被更新。"))
                    .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                Button { showsImporter = true } label: {
                    Label(localized("从备份文件恢复"), systemImage: "square.and.arrow.down")
                }
            } header: {
                Text(localized("恢复"))
            }
            if let message {
                Section { Text(message).font(DSFont.caption).foregroundStyle(DSColor.accent) }
            }
        }
        .navigationTitle(localized("插件备份"))
        .navigationBarTitleDisplayMode(.inline)
        .copiedFileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.json, .data]
        ) { result in
            guard case let .success(url) = result,
                  let data = try? Data(contentsOf: url) else { return }
            Task {
                do {
                    let n = try await PluginBackup.restore(data)
                    message = String(format: localized("已从备份恢复 %d 个插件"), n)
                } catch {
                    message = String(format: localized("恢复失败：%@"), error.localizedDescription)
                }
            }
        }
    }
}

/// ShareLink payload：把备份数据写成临时 JSON 文件分享出去。
struct PluginBackupExportPayload: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { payload in
            payload.data
        }
    }
}
