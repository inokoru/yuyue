namespace Yuyue.UI.Settings;

public sealed record SettingsSearchEntry(string PageId, string CategoryLabel, string Title, string Subtitle, string Keywords);

/// <summary>
/// Global Settings search index spanning all 11 domains (Chinese &amp; English keywords),
/// powering instant in-window search &amp; jump inside <see cref="SettingsView"/>.
/// </summary>
public static class SettingsSearchIndex
{
    public static readonly IReadOnlyList<SettingsSearchEntry> Entries =
    [
        // 通用
        new("general", "通用", "开书默认新标签页", "单主窗口多标签或独立窗口打开书籍", "tab window 标签 窗口 多标签"),
        new("general", "通用", "启动时继续上次阅读", "重新打开上次未关闭的书籍与分屏", "restore session 启动 恢复 标签"),
        new("general", "通用", "关闭主窗口行为", "听书时最小化到托盘、始终最小化到托盘或直接退出", "close tray minimize 托盘 关闭 后台 退出"),
        new("general", "通用", "书架打开习惯", "单击选中+双击打开（支持多选）或单击直开", "click double select 单击 双击 多选 书架 书库"),
        new("general", "通用", "阅读器空格键行为", "智能空格（静读翻页/听书暂停）或始终控制朗读", "space key smart 空格 翻页 朗读"),
        new("shortcuts", "快捷键", "自定义快捷键", "自定义翻页、章节跳转、搜索、书签、朗读与面板快捷键，支持冲突检测与恢复默认", "shortcut shortcuts hotkey keybind keyboard 快捷键 热键 按键 翻页键 自定义快捷键 恢复默认 全屏 缩放"),
        new("general", "通用", "文件格式关联", "将 EPUB / PDF / TXT / MD / MOBI / AZW3 关联到语阅打开", "file association epub pdf txt md mobi 文件 关联 默认"),
        new("general", "通用", "开机自动启动", "登录 Windows 时静默常驻系统托盘", "startup login autolaunch 开机 自启"),
        new("general", "通用", "朗读时防止系统休眠", "朗读或播放有声书期间保持系统唤醒", "awake sleep power 休眠 常亮"),
        new("general", "通用", "语言", "跟随系统 / 简体中文 / 繁體中文 / English", "language zh en 语言 英文 中文 简体 繁體 繁体"),
        new("reading", "阅读", "书籍的简繁", "已有的书和新加入的书都会按此显示", "script 简繁 书籍的简繁 简体 繁體 繁体 转换"),
        new("general", "通用", "自动导入文件夹", "放进这个文件夹的书，下次打开语阅时自动导入", "watch folder import auto 自动导入 监听 监视 文件夹 导入"),
        new("general", "通用", "Wi‑Fi 传书", "手机或平板浏览器扫码/输入地址传书", "wifi transfer lan 传书 局域网"),

        // 外观
        new("appearance", "外观", "界面", "浅色、深色或跟随 Windows 系统外观", "theme light dark system 主题 浅色 深色 外观"),
        new("appearance", "外观", "窗口云母质感", "开启或关闭 Windows 11 暖调云母半透明窗口效果", "mica acrylic backdrop 窗口云母质感 云母 材质 透明 半透明"),
        new("appearance", "外观", "主题色", "暖纸、草木、烟雨、海棠与自选颜色", "tint accent color custom hex camel sage mist blush 暖纸 草木 烟雨 海棠 自定义 自选 自定义主题色 主题色 强调色"),
        new("appearance", "外观", "界面字体", "调整书架、设置与控制栏所使用的字体，支持字样册与本机字体", "ui font interface font fontbook hanrounded rounded 界面字体 应用字体 字體 字体 字样册 资源圆体 圆体 宋体 楷体 文楷"),
        new("appearance", "外观", "文字大小", "调整书架、设置、弹窗与控制栏的文字大小（偏小 · 标准 · 偏大 · 大号 · 特大）", "text size font size ui scale zoom 文字大小 界面字号 界面文字 字号 放大 缩小 大字 标准"),
        new("appearance", "外观", "应用图标", "切换任务栏图标", "icon appicon fish 蓝鱼 宣纸 图标"),
        new("appearance", "外观", "全局墨水屏护眼模式", "低对比度静态无动画显示", "eink gray 墨水屏 护眼"),

        // 阅读
        new("reading", "阅读", "纸色与自定义纸", "素白、纸本、芦苇、铅纸、暗黑、纸本 · 夜及自定义纸，支持跟随外观", "paper kami sage dark plain follow 纸张 纸色 纸本 芦苇 素白 夜间"),
        new("reading", "阅读", "字体、字号与行距", "调整正文默认字体、字号、行距、边距、段距与导入本地字体", "font size lineheight typography measure 字体 字号 行距 边距 宋体 楷体"),
        new("reading", "阅读", "翻页方式与宽窗口双栏", "左右翻页、上下滚动与宽窗口下双栏显示", "paginated scroll column 分页 滚动 双页 单页 双栏 单栏"),
        new("reading", "阅读", "底部控制栏与悬浮胶囊", "悬浮胶囊自动隐藏、锁定底部胶囊或切回经典固定底栏", "floating capsule pill bottom bar docked statusbar pin 悬浮 胶囊 底栏 底部 控制栏 自动隐藏 常驻 固定 锁定"),
        new("reading", "阅读", "翻页动画", "滑动、覆盖、仿真或无动画", "page turn animation slide cover curl simulation immersive 翻页 动画 滑动 覆盖 仿真 仿真翻页 无动画 沉浸"),
        new("reading", "阅读", "点击翻页", "左右、上下点击翻页区域与左右点击互换", "tap turn zone left hand swap reverse horizontal vertical 点击翻页 翻页区域 左右 上下 上下左右 左右点击互换 左右互换 左手 左手模式 左侧下一页"),
        new("reading", "阅读", "翻页音效与自定义音色", "6 种仿真翻纸与案头音效，支持音量调节、麦克风实录与导入音频", "page turn sound sfx audio volume custom paper 翻页 音效 音色 音量 自定义 轻纸 脆页 宣纸 精装 轻叩 滴墨"),
        new("reading", "阅读", "着色规则", "按符号包裹（如“”、《》）、指定词句或正则给正文上色", "color rules highlight quote dialogue regex 着色 规则 引号 对话 书名 颜色 高亮 变色"),
        new("reading", "阅读", "替换规则", "按词句或正则净化正文，或只改朗读读音（支持导入 JSON）", "replace rules purify regex speech pronunciation legado 替换 规则 净化 正则 朗读 读音 导入"),

        // 外文
        new("foreign", "外文", "点词查词、发音音色与口音", "内置简明英汉词典，支持查词自动发音、跟随朗读音色或自选查词音色与英音/美音口音切换", "lookup dictionary english ecdict speak voice tts accent uk us 查词 外文 词典 发音 音色 声音 朗读 口音 英音 美音"),
        new("foreign", "外文", "难词行间释义、大小与颜色", "按四级/六级/考研/雅思/GRE 显示释义，支持自定义注释大小（偏小至特大）与注释颜色", "gloss vocab cet4 cet6 gre size color 生词 释义 行间 注释 大小 字号 颜色 配色"),
        new("foreign", "外文", "MDict 词典", "导入、启用或排序离线 .mdx 词典", "mdict mdx 离线词典"),

        // 工具
        new("tools/search", "工具", "搜索引擎", "自定义选词品牌圆点搜索引擎，支持 {q}、%s 与 @ 查询占位符", "tools web search engine bing google wiki zhihu cambridge eudic 工具 搜索引擎 查词 选词 必应 谷歌 维基 知乎 剑桥 欧路"),
        new("tools/translate", "工具", "多引擎翻译", "源/目标语言偏好与免费多引擎（微软 / Google / bilibili 翻译 / MyMemory / 智谱 / 硅基流动 / 小米 MiMo / 腾讯云 / 火山 / 百度 / DeepL / 自定义 HTTP / 书伴 AI）", "tools translate bing edge google bilibili index-translate mymemory lingva zhipu glm siliconflow mimo xiaomi tencent volcengine baidu deepl deeplx libretranslate custom http 工具 翻译 多引擎 免费翻译 限时免费 首选语言 目标语言 双语对照 b站 哔哩哔哩 智谱 硅基流动 小米 腾讯云 火山 百度"),
        new("tools/caption", "工具", "桌面书词", "17 款悬浮书词样式、自定义背景图片与颜色、锁定鼠标穿透与一键金句划线", "tools caption lyrics desktop lyrics floating subtitle background image color 工具 桌面书词 书词 桌面歌词 悬浮歌词 悬浮字幕 双语镜 竖笺 锁定穿透 鼠标避让 金句划线 自定义背景 背景图片 背景颜色"),

        // 朗读
        new("listening", "朗读", "中文书与英文书声音、语速", "选择离线语音、克隆声音、云端声音或系统自带声音", "voice tts kokoro edge speech rate 朗读 音色 语速 倍速 听书"),
        new("listening", "朗读", "朗读高亮样式与颜色", "默认文字变色，支持底色高亮、流光扫读、聚光专注与墨线五种方式与自选颜色", "read highlight style color ink line text fill sweep focus 朗读 高亮 变色 文字变色 底色高亮 流光扫读 聚光专注 墨线 颜色 划线"),
        new("listening", "朗读", "米粒 / Pokka / NeuTTS / Kokoro 离线语音", "下载离线朗读模型（米粒 8.5 MB · Pokka 162 MB / 497 MB · 含粤语与本地克隆 / NeuTTS 67 MB / Kokoro 125 MB），断网可直接听书", "mili 米粒 mili-tts pokka mini standard yue cantonese 粤语 广东话 克隆 本地克隆 neutts kokoro offline model download 离线模型 下载 离线语音"),
        new("listening", "朗读", "离线语音识别（Cohere Transcribe 2.0）", "切换模型档位、纯净转写、Silero 降噪与 Sortformer 说话人分离", "asr cohere transcribe silero vad sortformer diarize shadowing subtitle podcast 离线语音识别 语音识别 播客字幕 纯净转写 模型档位 说话人分离 静音降噪 开口跟读"),
        new("listening", "朗读", "克隆一个声音", "录制数秒人声生成你的专属朗读声线", "clone voice 克隆 音色"),

        // 书伴
        new("companion", "书伴", "模型服务", "支持 DeepSeek、OpenAI、Claude、Gemini、OpenRouter、Ollama 等 20 家", "ai llm companion deepseek openai claude gemini ollama aimlapi quicksilverpro 书伴 模型 密钥"),
        new("companion", "书伴", "全局提示词", "自动附在每次书伴对话的系统指令后，统一回答风格与约束", "global prompt system prompt instruction persona 全局 提示词 系统提示词 风格 约束"),
        new("companion", "书伴", "划词点「问书伴」", "选择先放入输入框或绑定一条常用提问一键发送", "selection ask companion default prompt 划词 选区 问书伴 默认提问 一键"),
        new("companion", "书伴", "查阅我的划线与想法", "允许书伴在已授权阅读范围内自动检索你写下的想法与划线", "notes thoughts highlights annotations 想法 批注 划线 笔记 检索"),
        new("companion", "书伴", "常用提问", "自定义最多 8 条快捷提问、短名称与 / 指令名（正文不限字数）", "prompt quick slash command 常用提问 快捷指令 提问 短名称"),
        new("companion", "书伴", "省费与用量", "轻量任务自动走快速模型并统计 30 天用量", "tier budget token usage 路由 用量 限额 省费"),

        // 同步
        new("sync", "同步", "WebDAV / S3 / 本地目录 / Google Drive / OneDrive 同步", "坚果云等 WebDAV、S3 对象存储、Google Drive 与 OneDrive 应用目录同步配置", "sync webdav s3 r2 minio oss cos aws user-agent ua jianguoyun onedrive microsoft gdrive 同步 坚果云 对象存储 存储桶 微软网盘 网盘"),
        new("sync", "同步", "同步内容与冲突处理", "选择同步进度和书签、笔记和生词、设置和替换规则或书文件", "conflict selective 冲突 进度 笔记同步"),

        // 笔记导出
        new("export", "笔记导出", "Obsidian / Notion / flomo / 新枝导出", "将划线与想法发送到常用笔记软件", "export obsidian notion flomo xinzhi markdown 导出 笔记"),

        // 存储
        new("storage", "存储", "书库数据位置、便携模式与已用空间", "自定义书库目录、相对路径便携运行、迁移数据、清理缓存与重建笔记索引", "storage disk path folder portable move migrate relative mark index rebuild 存储 空间 目录 缓存 便携 绿色 相对路径 迁移 更改位置 笔记索引 重建索引"),

        // 数据
        new("data", "数据", "生成与导入 .yuyue 快照", "打包备份全部书、笔记与进度，随时迁移新电脑", "snapshot backup restore export csv 快照 备份 恢复 迁移"),
        new("data", "数据", "修改记录", "查看最近的设置修改，支持一键撤销或还原", "history undo redo 历史 撤销 修改记录 最近改过"),

        // 关于
        new("about", "关于", "版本、更新和作者", "查看当前版本、更新日志、问题与建议、隐私说明", "about version update changelog feedback privacy 关于 更新 反馈 隐私"),
    ];

    public static IReadOnlyList<SettingsSearchEntry> Search(string? query)
    {
        if (string.IsNullOrWhiteSpace(query)) return [];
        string[] terms = query.Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return Entries.Where(e =>
            terms.All(t =>
                e.Title.Contains(t, StringComparison.OrdinalIgnoreCase) ||
                e.Subtitle.Contains(t, StringComparison.OrdinalIgnoreCase) ||
                e.CategoryLabel.Contains(t, StringComparison.OrdinalIgnoreCase) ||
                e.Keywords.Contains(t, StringComparison.OrdinalIgnoreCase)))
            .Take(12)
            .ToList();
    }
}
