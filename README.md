# UniVoice 1.0.0

UniVoice 目前仅支持中文 ↔ 越南语。Apple Watch 收音，在配对的 iPhone 上识别和翻译。手表显示实时字幕并可播报译文。最低版本为 iOS 17 和 watchOS 10。界面随系统使用简体中文或越南语，其他系统语言回退英语。

## 开始同传

1. 在 iPhone 打开 UniVoice。有缺少的模型时，连接 Wi‑Fi，点「开始准备」。
2. 在手表点「开始同传」，说中文或越南语，不用手动切换方向。结束时点「停止」。
3. 在 iPhone 的「历史记录」查看、搜索或删除会话。定稿字幕保存在手机，不保存音频。

在手机点扬声器图标可关掉手表播报，不影响字幕。手表的「播报声音」可以换音色、语速和音高。翻译中的后台时长、低亮显示和音频输出由系统及设备决定。

## 字幕排版

在 iPhone 打开「设置 → 字幕排版」。字号、行高（1.5–1.7）、段间距、对齐、页边距和字间距即时生效，应用到手机实时字幕和历史详情。输入名称可保存模板。模板保存在这台设备，不依赖网络。

## 离线引擎

高级设置分别控制语音识别和文字翻译。苹果本机语音不可用时使用 WhisperKit。苹果高保真文字翻译需要 iOS 26.4 或更新及已安装的语言模型。模型不可用时使用 Google 离线翻译。每条译文标注实际使用的翻译框架。用到价格、数字或专名时，请与原文核对。

## 构建

在 Mac 安装 Xcode、XcodeGen、CocoaPods 后运行 `xcodegen generate && pod install`，打开 `WatchInterpreter.xcworkspace`。分别将 `Interpreter` 和 `InterpreterWatch` 运行在配对真机；签名需包含手表表盘组件。私有仓库构建生成未签名 IPA。

准备好 Apple Distribution 身份以及手机、手表和小组件三份描述文件后，在 Mac 运行 `bash scripts/export-signed-ipa.sh /path/to/ExportOptions.plist`。导出选项使用 `signingStyle=manual`，填入所属团队和三个 Bundle ID 各自的 `provisioningProfiles`。TestFlight 选 `app-store-connect`，注册真机直装选 `release-testing`。脚本核验三个 bundle 的签名、描述文件和 build 30。

UniVoice 没有桌面应用。手机采用单列布局，较宽的窗口将内容居中限制在 720 点内。
