import SwiftUI
import ClipSlotsKit

// v2.9.17: data-driven plugin/skill market catalog.
//
// The plugin popover was redesigned into an Obsidian-style marketplace. To keep
// it extensible as more official Skills ship (e.g. prompt generators), all items
// are declared as pure data here, and the UI renders whatever the catalog holds.
// Adding a new official Skill = append one `PluginMarketItem` to `PluginCatalog`.

/// Market category tabs shown at the top of the marketplace.
enum PluginMarketCategory: String, CaseIterable, Identifiable {
    case officialSkill
    case officialPlugin
    case community
    // v2.9.22: 新增「社区 Skill」分类（即将开放），与「社区插件」并列。
    case communitySkill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .officialSkill:   return "官方 Skill"
        case .officialPlugin:  return "官方插件"
        case .community:       return "社区插件"
        case .communitySkill:  return "社区 Skill"
        }
    }

    /// Categories that are intentionally empty placeholders for now.
    var comingSoon: Bool {
        switch self {
        // v2.9.53: 「社区插件」已解锁并上架首批第三方项目；
        // 「社区 Skill」已解锁——支持用户自定义上传 Skill 并软链安装到各 Agent。
        default: return false
        }
    }

    var emptyPlaceholder: (icon: String, text: String) {
        switch self {
        case .officialSkill:   return ("sparkles", "暂无官方 Skill")
        case .officialPlugin:  return ("shippingbox", "暂无官方插件")
        case .community:       return ("person.2", "社区插件即将开放")
        case .communitySkill:  return ("person.2.wave.2", "社区 Skill 即将开放")
        }
    }
}

/// A single marketplace entry (Skill or plugin).
struct PluginMarketItem: Identifiable, Equatable {
    let id: String
    let category: PluginMarketCategory
    /// Leading emoji glyph (preferred). Falls back to `iconSystemName` when nil.
    let emoji: String?
    let iconSystemName: String
    let name: String
    /// 作者 / 来源，例如 "官方 · clipslots-manager"。
    let source: String
    /// One-line description shown on the card.
    let summary: String
    /// Full description shown on the detail page.
    let detail: String
    /// Version string (empty when N/A).
    ///
    /// v2.11.8: 声明了 `githubRepo` 的条目这里留空 —— 版本号运行时从 GitHub latest release 取
    /// （见 GitHubReleaseWatcher）。写死版本号会让「别的 App 发版」变成 ClipSlots 的发版事项。
    let version: String
    /// True when this item installs a Skill into agent environments (drives the
    /// "安装到 Agent" section on the detail page).
    let installsToAgent: Bool
    /// v2.9.53: 第三方/社区项目的主页或仓库地址（详情页展示「访问项目」链接）。nil 表示官方内置项。
    var projectURL: String? = nil
    /// v2.10.10: 第三方 App 在 /Applications 下的 bundle 名（如 "Espanso.app"）。
    /// 用于真实检测该社区插件是否已安装（FileManager.fileExists），空数组表示无需真实检测。
    ///
    /// v2.11.8 由单个 appName 改成候选列表：ScrollApp 的 bundle 实际叫 `Scrollapp.app`（小写 a），
    /// 而仓库/展示名是 ScrollApp。默认 APFS 卷不区分大小写会掩盖这种拼写差异，一旦用户装在
    /// 区分大小写的卷上就检测不到，于是「已安装」永远不亮。列表里把已知写法都放进去。
    var appNames: [String] = []
    /// A verified asset URL can download immediately, including prerelease-only projects.
    var downloadURL: String? = nil
    /// v2.11.8: GitHub 仓库 slug（"owner/repo"）。声明后「获取」按钮会先问 latest release
    /// 拿 .dmg 直链再打开浏览器（下载而不是落到 Release 页面），版本号也随之动态刷新。
    var githubRepo: String? = nil

    static func == (lhs: PluginMarketItem, rhs: PluginMarketItem) -> Bool { lhs.id == rhs.id }

    func interfaceDetail(language: AppInterfaceLanguage) -> String {
        language == .english ? PluginCatalog.englishDetails[id] ?? detail : detail
    }
}

/// The static catalog. Extend this array to add new market items.
enum PluginCatalog {
    static let englishDetails: [String: String] = [
        "clipslots-manager": """
        Control ClipFlow through the clipflow command line: read, write and search slots, load content into the clipboard, organize assets into pages, groups and slots, and create or delete pages and groups. Designed for agents with structured JSON output.

        Install using symbolic links to Claude Code, Cursor or Gemini CLI. Agents receive updated SKILL.md files automatically when the app is upgraded.

        This status indicator does not change CLI behavior. The CLI shares local data with the app and remains available to agents after installation.
        """,
        "tipflow": """
        Tipflow is a native macOS productivity tool that combines image-to-prompt analysis, mouse shortcuts, auto-scroll and cursor themes.

        Image analysis supports OpenAI, Gemini and Anthropic protocols, plus local Ollama. Import, drop or paste a reference image to generate Chinese, English, JSON and negative prompts.

        Install downloads the official Tipflow-v0.1-universal.dmg for Apple Silicon and Intel. Drag Tipflow.app into Applications, then open it here. Installation status is checked against the actual app.

        Configure Accessibility, Input Monitoring and Screen Recording permissions in Tipflow as required.
        """,
        "rea": """
        REA (Reverse Engineer) is an open-source analysis tool. ClipFlow includes its community interface and original icon. Runtime components are downloaded when first enabled.

        Choose a local file, app or folder below to start static analysis. Reports are saved locally. Deeper native decompilation requires an additional analyzer.
        """,
        "espanso": """
        Espanso is an open-source, cross-platform text expander. Type a custom abbreviation to expand it into full text, such as email templates, code snippets and frequently used phrases.

        ClipFlow organizes temporary assets while Espanso handles reusable phrases. Together they support collecting material and quickly entering recurring text.
        """,
        "masscode": """
        massCode is an open-source snippet manager for developers. It supports syntax highlighting, nested folders and Raycast / Alfred extensions.

        It is suited to maintaining a long-term personal code library alongside ClipFlow's temporary asset collection.
        """,
        "monitorcontrol": """
        MonitorControl is an open-source macOS menu bar tool. Use keyboard shortcuts to control the brightness and volume of external displays.

        Adjust your external displays directly from the keyboard, without reaching for their physical buttons.
        """
    ]
    static var allItems: [PluginMarketItem] {
        [clipSlotsSkill, tipflow, rea, espanso, massCode, monitorControl]
    }

    static func items(in category: PluginMarketCategory) -> [PluginMarketItem] {
        allItems.filter { $0.category == category }
    }

    // MARK: - Official Skills

    static let clipSlotsSkill = PluginMarketItem(
        id: "clipslots-manager",
        category: .officialSkill,
        emoji: "✨",
        iconSystemName: "sparkles",
        name: "ClipFlow",
        source: "官方 · clipflow",
        summary: "专为 Agent 设计的 clipflow CLI 操作能力",
        detail: """
        通过命令行工具 clipflow 以编程方式操作 ClipFlow：读取/写入/检索槽位内容、把内容加载到系统剪贴板、批量整理素材到「页面→槽位组→槽位」三层结构、创建/删除页面与槽位组。专为智能体（Agent）调用设计，输出结构化 JSON。

        安装后以软链接方式接入 Agent（Claude Code / Cursor / Gemini CLI），App 升级 SKILL.md 时 Agent 侧自动同步，无需重复安装。

        提示：此标记暂不影响 CLI（clipflow）的实际行为，仅作展示。CLI 与 App 共享本地数据，安装后始终可被智能体调用。
        """,
        version: AppVersion.current,
        installsToAgent: true
    )

    // MARK: - Official Plugins（官方独立 App，v2.11.8 首批上架）

    /// Tipflow currently publishes v0.1 as a prerelease. Use its verified DMG
    /// asset directly because GitHub's stable /releases/latest endpoint is empty.
    static let tipflow = PluginMarketItem(
        id: "tipflow",
        category: .officialPlugin,
        emoji: nil,
        iconSystemName: "cursorarrow.motionlines",
        name: "Tipflow",
        source: "官方 · Seven-hub-fanfan",
        summary: "图片反推提示词、鼠标快捷键、自动滚动与光标换肤",
        detail: """
        Tipflow 是原生 macOS 效率工具，将图片反推提示词、鼠标快捷键、自动滚动与光标换肤整合在一个工作台中。

        图片分析支持 OpenAI、Gemini、Anthropic 协议与本地 Ollama；可导入、拖拽或粘贴参考图，输出中文、英文、JSON 与负向提示词。鼠标工具支持组合键循环、自动滚动与光标主题。

        点「安装」直接下载官方 Tipflow-v0.1-universal.dmg，支持 Apple Silicon 与 Intel。下载后将 Tipflow.app 拖入「应用程序」；安装状态根据真实应用检测，并可从这里打开。

        根据使用的功能，在 Tipflow 的权限设置中配置辅助功能、输入监控和屏幕录制权限。
        """,
        version: "0.1",
        installsToAgent: false,
        projectURL: "https://github.com/Seven-hub-fanfan/Tipflow",
        // Keep Tipflow's identity separate from previously installed ScrollApp.
        appNames: ["Tipflow.app"],
        downloadURL: "https://github.com/Seven-hub-fanfan/Tipflow/releases/download/v0.1/Tipflow-v0.1-universal.dmg"
    )

    // MARK: - Community Plugins（第三方项目，v2.9.53 首批上架）

    static let rea = PluginMarketItem(
        id: "rea",
        category: .community,
        emoji: nil,
        iconSystemName: "doc.text.magnifyingglass",
        name: "REA · Reverse Engineer",
        source: "社区 · morluto · MIT",
        summary: "内置本地分析入口，识别应用结构、分析 JavaScript / Electron，导出分析报告。",
        detail: """
        REA（Reverse Engineer）是开源的逆向分析工具。ClipSlots 内置其社区插件界面与项目原始图标，首次启用时自动下载运行组件。

        在下方选择本地文件、应用或目录即可开始静态分析。分析结果保存到本机报告目录，可直接打开查看。更深入的原生反编译需要另外配置对应分析器。
        """,
        version: "6.3.0",
        installsToAgent: false,
        projectURL: "https://github.com/morluto/rea"
    )

    static let espanso = PluginMarketItem(
        id: "espanso",
        category: .community,
        emoji: "⚡",
        iconSystemName: "bolt.fill",
        name: "Espanso",
        source: "社区 · Federico Terzi",
        summary: "跨平台文本扩展器，输入自定义缩写自动展开为完整文本，与 ClipFlow 互补。",
        detail: """
        Espanso 是一款开源的跨平台文本扩展器（Text Expander）：输入自定义缩写后自动展开为完整文本，适合处理邮件模板、代码片段、常用短语等重复输入。

        它与 ClipSlots 定位互补——ClipSlots 负责临时素材的收纳与整理，Espanso 负责固定短语的打字触发。两者搭配可覆盖「临时收纳」与「固定短语」两类高频场景。
        """,
        version: "",
        installsToAgent: false,
        projectURL: "https://github.com/espanso/espanso",
        appNames: ["Espanso.app"]
    )

    static let massCode = PluginMarketItem(
        id: "masscode",
        category: .community,
        emoji: "📦",
        iconSystemName: "doc.text.fill",
        name: "massCode",
        source: "社区 · massCodeIO",
        summary: "开发者代码片段管理工具，支持语法高亮、分层文件夹与 Raycast/Alfred 扩展。",
        detail: """
        massCode 是一款面向开发者的开源代码片段（Snippet）管理工具：支持多语言语法高亮、分层文件夹组织，并提供 Raycast / Alfred 扩展，方便随时检索调用。

        相较于 ClipSlots 的临时收纳定位，massCode 更适合长期知识积累与代码片段沉淀，是长期维护个人代码库的好帮手。
        """,
        version: "",
        installsToAgent: false,
        projectURL: "https://github.com/massCodeIO/massCode",
        appNames: ["massCode.app"]
    )

    static let monitorControl = PluginMarketItem(
        id: "monitorcontrol",
        category: .community,
        emoji: "🖥",
        iconSystemName: "display",
        name: "MonitorControl",
        source: "社区 · MonitorControl",
        summary: "macOS 菜单栏工具，用键盘快捷键调节外接显示器亮度和音量。",
        detail: """
        MonitorControl 是一款开源的 macOS 菜单栏工具：让你像调节内置屏幕一样，用键盘快捷键直接控制外接显示器的亮度与音量，无需伸手去按显示器的物理按键。

        对于使用外接显示器的 Mac 用户，它能显著提升日常调节效率，是桌面办公场景的实用补充。
        """,
        version: "",
        installsToAgent: false,
        projectURL: "https://github.com/MonitorControl/MonitorControl",
        appNames: ["MonitorControl.app"]
    )
}

/// Sort options for the marketplace list.
enum PluginMarketSort: String, CaseIterable, Identifiable {
    case recommended
    case nameAscending
    case installedFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recommended:    return "推荐"
        case .nameAscending:  return "名称"
        case .installedFirst: return "已安装优先"
        }
    }

    var iconName: String {
        switch self {
        case .recommended:    return "star"
        case .nameAscending:  return "textformat"
        case .installedFirst: return "checkmark.seal"
        }
    }
}
