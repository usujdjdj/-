# 中越同传 Apple Watch 原型

在手表上点「开始说话」，说完点「结束这句」。配对的 iPhone 收到录音后，分别按普通话和越南语识别，按识别置信度和文本语言线索选择翻译方向，然后把原文和译文发回手表。录满 12 秒会自动提交。可以点「播报」朗读上一句。

## 在仓库打包

把项目根目录的文件提交到 GitHub 仓库。GitHub Actions 的 **Package prototype** 会在源码或配置变更时运行，也支持从 Actions 页手动运行。成功后可下载 **WatchInterpreter-unsigned**，其中包含嵌入 Watch App 的未签名 IPA。安装到配对设备需要给 iPhone 和 Watch App 分别签名。

## 用 Xcode 安装

1. 在装有 Xcode 的 Mac 上执行 `brew install xcodegen`、`xcodegen generate`，打开 `WatchInterpreter.xcodeproj`。
2. 给 Interpreter 和 InterpreterWatch 都选择同一个 Team。若默认包名已被占用，在 `project.yml` 中修改两个包名和 `WKCompanionAppBundleIdentifier`，重新执行 `xcodegen generate`，再选 Team。手表包名保留 iPhone 包名前缀。
3. 在 Xcode 选择 iPhone 真机启动 Interpreter。安装手表端时，在 Xcode 选择 InterpreterWatch scheme 和配对的手表作为目标。若该 scheme 未显示，可在 Xcode 的 Manage Schemes 中创建。
4. 打开 iPhone App，填写 Azure Speech 区域和密钥、Translator 区域和密钥。全局 Translator 资源的区域可留空。密钥只在本次 App 进程中保留。试用时保持 iPhone App 在前台。
5. 用手表分别录制「这个多少钱？」和「Một trăm nghìn đồng」，看看第二句能否自动反向翻译。

这版使用 WatchConnectivity 文件传输，送达时间由系统调度。音频会发给 Azure Speech 做两次识别，识别文本会发给 Azure Translator；因此需要联网及相应资源。自动方向是原型启发式，尤其需要测试短句和口音。当前交付范围为逐句字幕，未验证真机延迟、后台使用和签名安装。
