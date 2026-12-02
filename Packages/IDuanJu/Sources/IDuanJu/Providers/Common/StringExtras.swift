import Foundation

extension String {
    /// 空串时回退到给定值。
    ///
    /// 原本定义在被删除的某个 provider 文件里（`3803fba` 删内置违规站点时连带删掉了），
    /// TVBox / 插件 / 芒果等 ~80 处调用都依赖它，这里恢复成模块内的公共扩展。
    func nonEmptyOr(_ fallback: String) -> String { isEmpty ? fallback : self }
}
