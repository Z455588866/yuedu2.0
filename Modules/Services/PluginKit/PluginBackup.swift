import Foundation

/// 插件全量备份：所有已装插件（manifest + 脚本）+ 内容过滤词表 + 订阅地址。
/// 格式与 .idjplugin 兼容（每个插件就是一个独立 bundle），可整体恢复到另一台设备。
struct PluginBackup: Codable {
    var kind: String = "idj-backup"
    var version: Int = 1
    var exportedAt: Date = Date()
    var plugins: [PluginBundle] = []
    var subscriptions: [String] = []
    var filter: Filter?

    struct Filter: Codable {
        var cjk: [String]
        var latin: [String]
        var nonConsent: [String]
    }

    @MainActor
    static func `export`() -> Data? {
        var bundles: [PluginBundle] = []
        for rec in PluginStore.allSnapshot() {
            let dir = PluginPaths.dir(rec.id)
            guard let src = try? String(contentsOf: dir.appendingPathComponent(rec.manifest.entry), encoding: .utf8) else { continue }
            bundles.append(PluginBundle(manifest: rec.manifest, files: [rec.manifest.entry: src]))
        }
        let filter = Filter(
            cjk: ContentFilterStore.shared.cjk,
            latin: ContentFilterStore.shared.latin,
            nonConsent: ContentFilterStore.shared.nonConsent
        )
        let backup = PluginBackup(
            plugins: bundles,
            subscriptions: PluginStore.shared.subscriptions.map(\.url),
            filter: filter
        )
        return try? JSONEncoder().encode(backup)
    }

    /// 从备份数据恢复：返回成功安装的插件数。逐插件走 prepare(bundle:) 的完整校验。
    @MainActor
    @discardableResult
    static func restore(_ data: Data) async throws -> Int {
        let backup = try JSONDecoder().decode(PluginBackup.self, from: data)
        guard backup.kind == "idj-backup" else { throw PluginError.install("不是插件备份文件") }
        var installed = 0
        for bundle in backup.plugins {
            guard let bundleData = try? JSONEncoder().encode(bundle),
                  let p = try? PluginInstaller.prepare(bundle: bundleData, origin: "备份恢复") else { continue }
            do { try PluginStore.shared.commit(p); installed += 1 } catch { continue }
        }
        if let f = backup.filter {
            ContentFilterStore.shared.save(cjk: f.cjk, latin: f.latin, nonConsent: f.nonConsent)
        }
        for url in backup.subscriptions {
            try? await PluginStore.shared.addSubscription(url)
        }
        return installed
    }
}
