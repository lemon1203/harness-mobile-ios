import Foundation
import SwiftUI

/// 预设中文显示名与说明：内部 id 保留官方值，UI 不出现英文原始 id。
enum HMPresetDisplay {
    static func name(for id: String, officialName: String? = nil) -> String {
        switch id {
        case "standard": return "标准模式"
        case "chat": return "聊天模式"
        case "ptc": return "PTC 模式"
        case "minimal": return "极简模式"
        case "cordis", "creative": return "创造模式"
        default:
            if let officialName, !officialName.isEmpty,
               officialName != id, !officialName.contains("_"), !officialName.contains("/") {
                return officialName
            }
            return "\(id) 模式"
        }
    }

    /// 模式说明：优先完整展示官方 `agentPresets/list` 返回的 description（trim 后非空即用，不被内置短句覆盖）；
    /// 仅当官方说明缺失或为空白时，才回退到内置短句。
    static func detail(for id: String, officialDescription: String? = nil) -> String {
        let official = officialDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !official.isEmpty { return official }
        switch id {
        case "standard": return "多步任务 · 工具调用 · 文件读写"
        case "chat": return "轻量对话 · 快速问答 · 即问即答"
        case "ptc": return "PTC 预设 · 专项任务协作"
        case "minimal": return "极简预设 · 精简输出"
        case "cordis", "creative": return "创造预设 · 创意写作与配置创作"
        default: return "自定义工作模式"
        }
    }
}
