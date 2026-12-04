# CLAUDE.md — Parlavox 项目护栏

> 本文件对每次会话生效。**先读完再动手。** 违反本文件规则的实现将被驳回重做。

## 项目一句话

macOS 15+ 本地双语会议同传字幕 App（Swift/SwiftUI/SwiftPM，Makefile 组装 .app）。完全本地：SF partial + WhisperKit final + Ollama 翻译/总结 + SpeakerKit 会后声纹。目标机 16GB RAM。

## 构建与测试

```bash
make build   # 编译并组装 .app
make test    # Swift Testing（BilingualCaptionTests + ASRPipelineTests）
```

没有 Xcode 工程文件，SwiftPM executable target（path: "BilingualCaption"，仅排除 Resources——新增目录/文件自动纳入编译，不用改 Package.swift）。

## 工作流（强制）

1. **先出实现方案**（改哪些文件、数据模型怎么变、风险点），等待批准后才写代码
2. 单一功能、可独立提交的 commit；禁止顺手重构无关代码
3. 完成后必须 `make build && make test` 全绿
4. 提交前跑关键词自查（见下「红线自查命令」）
5. commit message：`type(scope): 中文摘要` + 正文列改动点和红线自查结果

## 不可破坏行为清单（红线）

1. 录音停止 → 建会议 → toast → 自动选中新会议（lastCreatedMeetingId + onChange）
2. 音频先归档（移动）进 bundle，diarization 必须用 bundle 内新路径（attachAudioToCurrentMeeting）
3. 声纹回填走 updateTranscript + markSpeakerCalibrated（**立即落盘，不走防抖**）；groupedBySpeaker / mergedBySpeaker 永远是纯显示层派生，不写盘
4. 总结只写 summary.json、入口唯一；SummaryGenerator 不许加转写缓存（transcript(for:) 每次实时读盘）
5. tiny 仅在 modelName == bundledModelId 时加载；状态栏必须显示 actuallyLoadedModelId
6. partial 翻译：2s 节流 + 单飞 + 代次失效；final 权威；翻译可用性必须真实探测
7. 看门狗 / 退避重试 / sfIgnoreBeforeMs 不许"简化"
8. 统计/列表只读 MeetingLibrary 内存数据，禁止扫文件系统；migrateLegacyIfNeeded 迁移代码永久保留
9. 破坏性操作必须确认；空状态必须给引导（图标+说明+主行动按钮）

红线自查命令（提交前执行，输出计数不许为 0）：

```bash
grep -c "attachAudioToCurrentMeeting" BilingualCaption/ASR/ASREngineManager.swift
grep -c "actuallyLoadedModelId" BilingualCaption/ASR/WhisperKitEngine.swift
grep -c "expectedDiarizationPath == audioPath" BilingualCaption/ASR/ASREngineManager.swift
grep -rn "transcriptCache" BilingualCaption/ | wc -l   # 此项必须为 0
grep -c "migrateLegacyIfNeeded" BilingualCaption/Meetings/MeetingLibrary.swift
```

## 数据与 IO 铁律

- **meeting.json 新增字段**：一律 `decodeIfPresent ?? 默认值`，自定义 `init(from:)` 里处理（Meeting.swift 已有范例）；老数据永不许解码失败
- **写盘**：JSON 一律 `.atomic` 选项；用户可见的写失败必须 NSLog，不许静默 `try?` 吞掉
- **防抖语义**：编辑器输入 = 内存态立即更新 + 落盘延迟 1s + 切换会议先 flush 旧 pending + willTerminate 统一 flush；批处理/回填类写操作走立即落盘版
- **新增存储**：优先进会议 bundle（meetings/<dirName>/），跨会议实体才放数据根目录

## 色板（禁 HSB，只用 RGB）

色值一律用 `Color(red:green:blue:)` RGB 构造器，**禁止** `Color(hue:saturation:brightness:)`。引入新颜色前先 grep 现有定义，复用优先：

| 色名 | 构造器 | 用途 |
|---|---|---|
| 钴蓝 | `Color(red: 0.22, green: 0.33, blue: 0.75)` | UI/Extensions.swift |
| 翡翠 Viridian | `Color(red: 0.15, green: 0.50, blue: 0.38)` | 客户行/徽章 |
| 琥珀 | `Color(red: 0.78, green: 0.52, blue: 0.12)` | marks 徽章 |
| 茜红 | `Color(red: 0.68, green: 0.14, blue: 0.26)` | 告警/破坏性 |

现有定义见 `UI/Extensions.swift`。

## 已知 Swift 坑（都真实踩过，别再踩）

- `String.hashValue` 每次启动随机——持久化/配色等需要稳定哈希时用 `unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }`
- HSplitView **不支持** `navigationSplitViewColumnWidth` / `navigationSplitViewStyle`——三栏宽度用 `.frame(minWidth:ideal:maxWidth:)`
- `FileManager.replaceItem(at:withItemAt:)` 目标不存在时抛错——统一用 `data.write(to:options: .atomic)`
- SwiftUI macro plugin 对单文件大量 @State 敏感——视图状态收敛进 `final class XxxState: ObservableObject`（本项目既有模式，新视图照抄）

## 架构速查

| 关注点 | 文件 |
|---|---|
| 会议聚合根 | Meetings/Meeting.swift、Meetings/MeetingLibrary.swift（@MainActor 单例） |
| 会议库 UI（三栏+五 Tab） | Meetings/MeetingLibraryView.swift |
| 实时链路 | ASR/ASREngineManager.swift（@MainActor 单例）、Audio/AudioCaptureManager.swift |
| ASR 引擎 | ASR/WhisperKitEngine.swift（final 主力）、SF partial 在 ASREngineManager 内 |
| 翻译 | Translation/TranslationCoordinator.swift、OllamaTranslationEngine.swift |
| 声纹 | Diarization/SpeakerKitService.swift（结果路由：全局回调按路径校验 / retryMeetingId 通道 / oneShotCompletions 一次性回调） |
| 总结 | AI/SummaryGenerator.swift（5 种 SummaryType） |
| 离线校正 | Meetings/OfflineCorrectionService.swift（独立引擎实例，不动实时链路） |
| 设置 | Settings/SettingsKey.swift（UserDefaults 键枚举，禁魔法字符串） |

bundle 结构：meeting.json / transcript.json / corrected.json / audio.wav / summary.json / note.md。实体分工：转写=原料、手记=人的增量、总结=AI 视图、音频=证据、校正版=独立产物。

## 需求文档

`docs/REQUIREMENTS.md`（如存在）是需求单一事实来源，功能编号 F-XXX；实现新功能先读对应条目，落地后同步文档变更记录。
