# 中越同传 0.2.5 · 手表优先的离线试用版

1. 将 iPhone 和手表应用都签名并安装，使用同一个开发团队。最低版本 iOS 17 / watchOS 10。
2. 在 iPhone App 点「准备离线模型」。首次请接 Wi-Fi，下载 WhisperKit 多语模型和 ML Kit 中越语言包。全部就绪以后不需要 Azure 或云 API。
3. 先在 iPhone 前台完成一次离线模型准备。随后可试从手表唤醒锁屏的手机；不要手动划掉 iPhone App。后台时间由 iOS 控制，结束时手表会提示，不承诺长时间持续。锁屏期间的历史记录先在内存中等待，在手机解锁后写入。在手表点一次「开始同传」，中越语轮流说。配对 iPhone 在本机做语音识别和文字翻译，自动判断方向。手表看最新译文，手机看双语字幕；一句中途字幕会改动。
4. 整场结束才点「停止」。测试锁屏、手腕放下、较长会话、噪声、短语和价格前，不将原型视为稳定的同传工具。手表只朗读定稿的译文；播报时暂时忽略麦克风输入，等播报结束再接话，避免重复识别手表自己的声音。iPhone 只在同传会话中阻止自动熄屏，不会阻止手动锁屏。Apple Watch 扬声器路由与中文、越南语语音可用性需在真机确认。ML Kit 离线翻译在两种非英语之间经英语转换，价格、数字及专有名词应核对。

本机从源代码构建：Mac 上安装 Xcode、XcodeGen 和 CocoaPods，运行 `xcodegen generate && pod install`，打开 `WatchInterpreter.xcworkspace`。运行 `Interpreter`到 iPhone，再运行 `InterpreterWatch` 到配对的真机手表。GitHub Actions 的 Package prototype 上传未签名 IPA。

此原型要验证：中文问价、越南语回价，再用中文接话，始终不触碰切换键；观察手表能否持续收音、两端字幕能否及时更新。定稿字幕按会话自动保存在 iPhone 本机，可从「历史记录」查看或删除，不进入备份；录音仅在配对设备间发送，不保存音频文件。

文字翻译：Translated by Google.
