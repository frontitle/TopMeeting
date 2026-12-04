# TopMeeting

[English](README.md) · [贡献指南](CONTRIBUTING.md) · [架构](docs/ARCHITECTURE.md)

TopMeeting 是面向 macOS 和 Windows 的本地优先会议助手，支持实时语音转文字和离线说话人分离。一支麦克风即可记录多人对话。

- **开会时直接认人。** 首次发言自动归组，点击匿名说话人即可命名或关联已有人员。同一人被拆开时可以手工合并，声纹留在本机。
- **在实录里看清抢话时各自说了什么。** 会后在本机分轨，能辨清的两路发言会分别出现在原来的时间位置。点击分轨可单独回听、校对文字和姓名。听不清的片段保留供复核。Mac 端需要 macOS 26 或以上及已安装的系统语音模型。
- **按需连接服务。** 本地转写无需付费转写接口。可连接自己的 OpenClaw 或兼容模型生成纪要，也可绑定文档平台，在开会时自动建档并从客户端打开。

从 0.15.0 起可在软件内更新。Mac 选择「TopMeeting → 检查更新」，Windows 安装 setup.exe 后，在「设置与扩展 → 软件更新」操作。[OTA 发布说明](docs/UPDATES.md)

## Windows 预览版下载

[Windows x64 安装包与 ZIP](https://github.com/frontitle/TopMeeting/releases/tag/windows-v0.16.0-preview.1)。首次下载模型后可离线实时转写、自动匹配声纹。悬浮窗支持暂停和继续。飞书、钉钉、腾讯文档、Google Docs 和 Notion 可在开会时建档并提供链接。详见 [Windows 能力说明](apps/windows/README.zh-CN.md)。

## 当前能力

- 中英文主要界面、系统支持的会议识别语言选择，以及独立的中英文总结语言设置。
- macOS 26+ 优先使用 SpeechAnalyzer 连续本机转写；旧系统保留 Speech 框架兼容路径。语言可用性取决于系统与已安装模型。
- 主窗口在前台时，实时字幕和录音控件显示在文稿底部。切到其他应用或最小化后，两行浮窗同时显示当前说话人、时长和字幕。可拖动、暂停、继续或结束，点击展开按钮或双击字幕即可回到会议。
- 会中自动发现声纹，点击说话人搜索已有人员或直接添加姓名；支持身份合并。会中的重叠提示与会后的两路回听都在本机完成，身份不确定时保留待确认。
- 在实录中选词纠错，可将人名和术语用于后续识别。
- Mac 以麦克风原采样率和声道数保存 16 位录音。每段录音结束后，客户端在本机用 Apple Lossless 压缩，逐样本校验通过后替换文件。旧会议可点标题旁的「… → 压缩录音…」，确认后将旧浮点录音转为 16 位。Windows 直接保存为 WebM/Opus。
- 点击侧栏顶部的 TopMeeting 卡片开始录音，或从下方打开最近的会议。要接着录，点会议标题旁的「继续会议」，新发言会接在原有时间线上。要删除整场会议，点标题旁的「… → 删除会议」。会议和录音可从「历史会议 → 最近删除」恢复。历史会议支持搜索和按项目归类。点击实录中的姓名即可标记说话人，「常用参会人」可收藏成员、查找相关会议，或手动合并重复身份。
- 「智能纪要」和「会议实录」共用一个阅读区。纪要按所选 Agent 的原文排版，点击时间引用可跳到对应发言。会中可手动更新，结束录音后总结整场，相同输入复用已保存的纪要。
- 设置中的“扩展”统一配置 OpenClaw、OpenAI-compatible 模型 API 和飞书。模型凭据分别存入钥匙串。兼容 API 通常有独立计费，不等于订阅额度。
- 飞书文档桥接支持正文、原音附件及最终画板流程；真实云端结果仍需在用户授权环境验收。

## 本地开发

需要 macOS、Swift 6 与支持 SpeechAnalyzer 的 SDK（macOS 26+）。部署最低版本为 macOS 15。现代识别路径需要受支持的设备和系统语言模型。

```sh
swift build -c release
./scripts/check.sh
node --test packages/core/test/core.test.js
```

完整打包需要 uv、供语音准备脚本使用的 Python 3.13，以及安装飞书 CLI 所需的 npm。

```sh
./scripts/setup-voice.sh
./scripts/setup-feishu.sh
./scripts/build-app.sh
```

输出 `dist/TopMeeting.app`，使用本机 ad-hoc 签名。应用按构建机架构内置可迁移的 Python、标准库、声纹依赖和经过校验的官方 Node.js，运行时无需安装 Homebrew。打包会检查原生动态库路径。模型与运行时下载见脚本及第三方声明。

`check.sh` 使用本机模拟服务，不使用真实账户或消耗模型额度。界面可用隔离示例数据渲染：

```sh
./scripts/preview-workspace.sh /tmp/topmeeting-preview.png
TOPMEETING_UI_LANGUAGE=en ./scripts/preview-workspace.sh /tmp/topmeeting-english.png
```

## 服务与数据

在设置 → 扩展中填写服务地址和模型/Agent，不提供私人服务器默认地址。OpenClaw 需要启用服务端 Chat Completions HTTP 接口；客户端不包含 OpenClaw，也不读取浏览器订阅凭据。订阅可用范围由服务端账户和提供方决定。

本地数据目录为 `~/Library/Application Support/TopMeeting/`。生成会中或会后纪要时会把相关文字发往所选模型服务；启用飞书同步时会发送文档内容和所选录音。源码和 CI 不包含实际会议、声纹、账户配置或令牌。参见 [安全说明](SECURITY.md)。

## 跨平台与后续范围

现有完整客户端为 macOS；新增 [Windows 0.15.0 预览客户端](apps/windows/README.zh-CN.md)，支持本地流式转写、声纹和文档账号连接。`packages/core` 提供不依赖平台的搜索、转写差异与带来源校验的纪要补丁基础，配有 Windows/macOS/Linux CI 配置；尚未替代原生 Swift 业务层。扩展清单定义位于 `schemas/`。

Windows 功能补齐、Web 客户端、Slack 连接器、SQLite 全文索引和项目分类、自动增量实时总结仍是后续工作。三人以上的独立分轨仍待验证，更新渠道和签名要求见 [OTA 说明](docs/UPDATES.md)。详见 [产品路线](docs/PRODUCT-ROADMAP.zh-CN.md)。

## 参考与许可

交互与架构参考 [Backchannel](https://github.com/talberthoule/backchannel) 和 [meeting-minutes-pro](https://github.com/JerryWoo/meeting-minutes-pro)。参考不表示将其代码或模型改授本项目许可证。

原创代码见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)；依赖、模型及参考来源见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。第三方资产遵循各自许可。
