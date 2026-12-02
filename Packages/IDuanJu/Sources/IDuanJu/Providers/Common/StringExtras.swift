import Foundation

extension String {
    /// 空串时回退到给定值。
    ///
    /// 这个扩展原本定义在一个 provider 文件里，该文件被删除后全模块 ~80 处调用断链，
    /// 这里独立成公共文件，不再依附任何具体 provider。
    func nonEmptyOr(_ fallback: String) -> String { isEmpty ? fallback : self }
}
