# 中越同传 0.2.0 · 手表优先的离线试用版

1. 将 iPhone 和手表应用都签名并安装，使用同一个开发团队。最低版本 iOS 17 / watchOS 10。
2. 在 iPhone App 点「准备离线模型」。首次请接 Wi-Fi，下载 WhisperKit 多语模型和 ML Kit 中越语言包。全部就绪以后不需要 Azure 或云 API。
3. iPhone App 保持前台。在手表点一次「开始同传」，中越语轮流说。配对 iPhone 在本机做语音识别和文字翻译，自动判断方向。手表看最新译文，手机看双语字幕；一句中途字幕会改动。
4. 整场结束才点「停止」。测试锁屏、手腕放下、较长会话、噪声、短语和价格前，不将原型视为稳定的同传工具。原型不做自动语音播报。ML Kit 离线翻译在两种非英语之间经英语转换，价格、数字及专有名词应核对。

本机从源代码构建：Mac 上安装 Xcode、XcodeGen 和 CocoaPods，运行 `xcodegen generate && pod install`，打开 `WatchInterpreter.xcworkspace`。运行 `Interpreter`到 iPhone，再运行 `InterpreterWatch` 到配对的真机手表。GitHub Actions 的 Package prototype 上传未签名 IPA。

此原型要验证：中文问价、越南语回价，再用中文接话，始终不触碰切换键；观察手表能否持续收音、两端字幕能否及时更新。字幕在本次 App 进程内保存，录音仅在配对设备间发送，不保存音频文件。

文字翻译：Translated by Google.
