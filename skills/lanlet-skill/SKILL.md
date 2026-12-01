---
name: lanlet-skill
description: 创建、移植、测试或交付可由 Lanlet 导入、离线运行、更新和再次传播的 Web 功能包。
---

# Lanlet 功能包交付

交付一个接收者可以直接导入、离线运行、更新和转发的文件。功能包采用标准 ZIP。发行时优先使用 `.lanlet` 文件名，旧 Host 或不识别该扩展名的渠道可使用 `.zip`，文件内容不变。

## 1. 准备 Web 构建产物

从已有静态构建目录（下文用 `dist/`）开始，不要求使用某个前端框架。入口和业务逻辑都在浏览器中运行。把断网时需要的 JavaScript、CSS、字体、图片、模型和音效放进 `dist/`，移除运行时 CDN 依赖，并保留这些内容要求的许可证或声明。

在 `dist/` 根目录加入稳定的 `manifest.json`：

```json
{"id":"friends.score","name":"朋友记分板","version":"1.0.0","entry":"index.html"}
```

- 已发行应用的 `id` 永远不变；另一个应用必须使用另一个 ID。
- 内容更新时提高 `version`。同一版本不得对应不同内容。
- 浏览器存档使用 `localStorage` 或 IndexedDB。相同 ID 的更新保持本机 Origin，因而保留这些数据；不要把版本号写进存储键前缀。
- 导出程序及其离线资源。个人存档留在当前浏览器，Host 共享文件单独保存。

完整格式见[功能包规范](references/pack.md)。需要局域网实时消息或共享文件时再阅读 [Host 服务规范](references/host.md)；无需这些能力的普通静态网页不必修改代码。

## 2. 打包和检查

以下命令在 Lanlet 项目根执行；独立发行版可把 `./lanlet` 换成实际可执行文件路径。

```sh
./lanlet pack dist /tmp/friends.score.lanlet
./lanlet check /tmp/friends.score.lanlet
```

`pack` 忽略隐藏文件和隐藏目录，完成后打印 ID、版本和 SHA-256。不要直接打包源码仓库；先生成可部署的 `dist/`。若工具或传输渠道只接受 `.zip`，可把输出命名为 `/tmp/friends.score.zip`，无需转换格式。

## 3. 离线和更新验收

用隔离的数据目录安装并启动 Host：

```sh
./lanlet --data /tmp/lanlet-test install /tmp/friends.score.lanlet
./lanlet --data /tmp/lanlet-test serve
```

打开 Host 打印的应用地址，写入一项可识别的本地存档。保持本地连接但阻断互联网，重新加载并走完核心流程，确认网络面板没有遗漏的远程资源。

多人包使用 `serve --share friends.score`，在两个独立浏览器上下文验证加入、状态同步、离开和重连。局域网明文 HTTP 不一定提供浏览器“安全上下文”，不要依赖只在 HTTPS 可用的 API。

随后保留相同 ID，把版本提高（例如 `1.0.1`），重新打包并安装：

```sh
./lanlet pack dist /tmp/friends.score-1.0.1.lanlet
./lanlet --data /tmp/lanlet-test install /tmp/friends.score-1.0.1.lanlet
```

重新打开应用，确认新界面生效且之前的 `localStorage` / IndexedDB 数据仍在。Host 会拒绝同 ID 的较低或相同版本不同文件。

## 4. 再传播和交付

导出到另一个空数据目录再验收一次：

```sh
./lanlet --data /tmp/lanlet-test export friends.score /tmp/friends.score.lanlet
./lanlet check /tmp/friends.score.lanlet
./lanlet --data /tmp/lanlet-recipient install /tmp/friends.score.lanlet
```

最终交付 `/tmp/friends.score.lanlet`（必要时另附完全相同内容的 `.zip` 文件名）、它的 SHA-256、ID、版本、所需网络条件和再分发许可。Android 文件交付使用 `application/vnd.lanlet.pack+zip`；通用 ZIP 渠道仍可使用 `application/zip`。交付前在接收端验证同一文件的离线运行、更新和再次导入。

发现附近 Host 的实现方阅读[发现规范](references/discovery.md)。只有需要修改 Host 本身时才进入 Core 或原生工程。

## 5. 可选：交付预装功能包的 Android APK

如果用户要求不经手动导入即可试玩的单个 APK，在 Lanlet 仓库根运行：

```sh
./mobile/tool/build-apk.sh --application-id org.example.score --pack /tmp/friends.score.lanlet \
  --first-launch friends.score --output build/apk/Friends-Score.apk
```

重复 `--pack` 可选择多个包；省略 `--first-launch` 则首次进入应用列表。源码版默认提供空资料库。脚本构建隔离快照并验证实际打入 APK 的原始包；相邻 `.apk.json` 是包版本和 SHA-256 交付清单。

独立版本升级须保持自有包名与证书，提高 `--build-number`，保留用户数据。预装不能降级已安装包、恢复用户移除的包或在升级时再次自动打开。第三方发行必须使用自己的 `--application-id` 和独立提供的签名凭据，不能复用官方包名/测试证书或自动生成生产密钥。公开发行前另行确认正式签名；不可为换签而清除真实用户设备数据。完整命令、签名环境变量与验证范围见 [Android 开发说明](../../mobile/README.md)。

## 6. 交付 Windows 单 EXE 或 Linux 便携包

从 Lanlet 仓库根运行。Windows 使用本机 Windows x64 Dart SDK 和系统 .NET Framework 编译器，也支持通过 WSL 调用 Windows 工具。Linux x64 使用 Linux Dart SDK。依赖已缓存时可加 `--offline`。接收者只需运行交付物。

```sh
python3 tools/build-portable.py --platform windows --version 0.4.7 \
  --pack /tmp/friends.score.lanlet --first-launch friends.score \
  --output build/portable/Lanlet-Score-Windows-x64.exe

python3 tools/build-portable.py --platform linux --version 0.4.7 \
  --pack /tmp/friends.score.lanlet --first-launch friends.score \
  --output build/portable/Lanlet-Score-Linux-x64.tar.gz
```

`--version` 是桌面产品版本。每项 `--pack` 选择一个原始文件，完整列表构成这次交付的初始内容。源码版默认使用空资料库。使用 `--pack` 显式列出已获授权的输入。`--first-launch` 指向其中一个包的 ID。Windows 0.4.6 起，每次双击这种 EXE 都会在当前用户的 Lanlet 实例中打开指定应用；标准 EXE 和托盘的「Open Lanlet」进入首页。Linux 在全新资料库首次打开指定应用，收件人解压后运行 `./Launch-Lanlet`。

用同一份成品验证首次进入、返回首页、重复启动，以及从「本机」导出后与输入文件逐字节相同。用同一浏览器资料验证以后单独收到的游戏更新是否保留存档。交付时报告实际签名状态及 SHA-256。自行构建的产品使用构建者自己的签名流程。
