# Android 扫码隐私 / Android scanner privacy

在 Lanlet 的「设置 → 扫码隐私」可以离线阅读说明。发现页的扫码入口也提供这份说明。选择「打开相机」后，Lanlet 才启动扫码；首次使用时 Android 会请求相机权限。

**相机画面与识别结果。** Android 版使用内置模型的 Google ML Kit Barcode Scanning。识别在设备上完成，ML Kit 不会将相机画面或识别出的二维码内容发送给 Google。扫描后，用户可以自行复制结果，或选择用浏览器打开其中的网址。[Google ML Kit 条款与隐私](https://developers.google.com/ml-kit/terms?hl=zh-cn)

**发送给 Google 的指标。** 联网时，SDK 会向 Google 发送使用与性能指标。包括设备型号和系统版本、应用包名和版本、每次安装的标识符，以及识别耗时、图像格式和分辨率、功能版本、事件类型和错误代码等。Google 用这些指标分析使用情况、诊断故障、维护和改进服务以及检测滥用。[Google 对 Android SDK 的数据说明](https://developers.google.com/ml-kit/android-data-disclosure?hl=zh-cn)

## English

Read the notice offline in **Settings → Scanner privacy**, or from the scanner entry in Discover. Choosing **Open camera** starts scanning. Android requests camera permission on first use.

**Camera images and scan results.** Lanlet uses the bundled Google ML Kit Barcode Scanning model for Android. Recognition takes place on the device. ML Kit does not send the images or decoded QR content to Google. After scanning, you decide whether to copy the result or open a URL in the browser. [Google ML Kit Terms & Privacy](https://developers.google.com/ml-kit/terms)

**Metrics sent to Google.** When online, the SDK sends usage and performance metrics to Google. These include device model and OS version, app package name and version, a per-installation identifier, scan latency, image format and resolution, feature version, event types and error codes. Google uses these metrics to understand usage, diagnose problems, maintain and improve the service, and detect abuse. [Google’s Android SDK data disclosure](https://developers.google.com/ml-kit/android-data-disclosure)
