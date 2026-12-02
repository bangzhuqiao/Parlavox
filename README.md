# 会议同译助手 · Parlavox

> 面向商务会议的 macOS 本地 AI 双语字幕工具

[![Swift](https://img.shields.io/badge/Swift-6.0-orange)](https://swift.org)
[![macOS](https://img.shields.io/badge/macOS-15%2B-blue)](https://www.apple.com/macos)
[![License](https://img.shields.io/badge/License-MIT-green)](LICENSE)

---

## 功能特性

- 🎙 **实时双语字幕** — 中英互译，说完即显示
- 🤖 **WhisperKit 高精度识别** — Apple Neural Engine 加速，支持 large-v3-turbo
- 🌐 **Ollama 本地翻译** — qwen3.5:9b，数据不出设备
- 📝 **智能笔记** — 录音后自动生成双语笔记，支持文件夹管理
- ✨ **AI 总结** — 5种模板（简报/纪要/销售复盘等）
- 🔇 **完全离线** — ASR/翻译/总结全部本地运行
- ⌨️ **全局热键** — `⌘⇧Space` 听写并粘贴，无需切换窗口
- 📡 **会议检测** — 自动检测 Zoom/Teams/腾讯会议并提示开始录制
- 📊 **统计分析** — 30天使用热图、时长、存储概览

## 截图

> _（待补充）_

## 系统要求

- macOS 15.0（Sequoia）或更高
- Apple Silicon（M1/M2/M3/M4，推荐 M4）
- 16GB 内存（运行 WhisperKit large-v3-turbo + Ollama 9B 模型）
- [Ollama](https://ollama.com)（翻译和 AI 总结需要）

## 快速开始

### 1. 克隆和构建

```bash
git clone https://github.com/bangzhuqiao/Parlavox.git
cd Parlavox

# 构建并打包为可运行的 .app（带 TCC 权限声明和 ad-hoc 签名）
make app

# 直接运行
make run

# 或者只验证编译（产出裸二进制，不可直接运行——无 TCC 权限）
# swift build -c release  ← 仅用于 CI 编译检查，不能替代 make app
```

> **注意**：`swift build` 单独跑出来的是裸二进制，没有 Info.plist bundle 结构，  
> macOS TCC 无法授权麦克风和语音识别，录音会静默失败。  
> 请始终用 `make app` / `make run` 启动。

### 2. 安装 Ollama（翻译功能）

```bash
brew install ollama
ollama serve &
ollama pull qwen3.5:9b
```

### 3. 运行

```bash
# 直接运行
.build/release/BilingualCaption

# 或构建 DMG
make dmg
```

### 4. 国内用户加速下载 Whisper 模型

App 设置 → 语音识别 → 下载源 → 选择 **hf-mirror.com**，无需代理。

## 技术架构

```
双引擎 ASR：
  SFSpeechRecognizer (partial 预览) + WhisperKit (final 高精度)
                          ↓
         OllamaTranslationEngine (异步翻译)
                          ↓
              ASREngineManager (结果路由)
                          ↓
          SubtitleScrollView (SwiftUI 字幕显示)
```

**技术栈：**
- Swift 6 / SwiftUI（CLI 工具链，无需 Xcode.app）
- WhisperKit 0.18（CoreML + Apple Neural Engine）
- Ollama REST API
- AVAudioEngine（音频采集）
- Carbon API（全局热键）
- NSWorkspace（会议 App 检测）

详见 [开发说明文档](docs/开发说明.md)。

## 目录结构

```
BilingualCaption/
├── App/            # 入口和 AppDelegate
├── ASR/            # 语音识别引擎（双引擎架构）
├── Audio/          # 音频采集和录音
├── Translation/    # Ollama 翻译
├── Notes/          # 笔记系统（HSplitView 三列）
├── AI/             # AI 总结
├── HotKey/         # 全局热键和听写
├── Meeting/        # 会议 App 检测
├── Settings/       # 词典、镜像、参数管理
├── Diarization/    # pyannote 说话人识别（Python 子进程）
├── Onboarding/     # 首次启动引导向导
├── Diagnostics/    # 启动诊断和进度横幅
├── Statistics/     # 使用统计
├── Storage/        # 导出管理（.md/.srt/.csv）
└── UI/             # SwiftUI 视图层
```

## 已知限制

| 问题 | 说明 |
|------|------|
| 中文识别 | WhisperKit 加载前，SFSpeechRecognizer zh-CN 质量一般（CER ~25%）|
| 首次加载 | WhisperKit CoreML 编译约 30-60 秒（仅首次），后续录音立即启动 |
| pyannote | 说话人识别需安装 `pip install torch pyannote.audio`（约 2GB）|

## 贡献指南

欢迎 PR 和 Issue！

**开发注意事项：**
1. `@State`、`@Observable` 是标准 SwiftUI/Swift 5.9 语法，CLI 工具链**完全支持**，可以正常使用
2. 唯一限制：`#Preview` 宏依赖 Xcode 预览运行时，SPM 工程里删掉即可
3. 每次修改后运行 `swift build` 验证编译，`make run` 验证实际运行
4. 单元测试：`make test`（14个测试用例）

**环境搭建：**
```bash
# 只需 CLI 工具，不需要 Xcode.app
xcode-select --install

# 验证
swift --version  # Swift 6.x
```

## 路线图

- [ ] SenseVoice-Small 中文专项 ASR（CER ~8%）
- [ ] pyannote 说话人识别集成（需 torch）
- [ ] 文件转写完整实现（WhisperKit 分块）
- [ ] 系统音频捕获（Zoom/Teams 对方声音）
- [ ] 统计模块完善
- [ ] TestFlight / 公证发布

## 许可证

MIT License — 详见 [LICENSE](LICENSE)

---

**相关资源：**
- [WhisperKit](https://github.com/argmaxinc/WhisperKit) — Apple Silicon ASR
- [Ollama](https://ollama.com) — 本地 LLM 服务
