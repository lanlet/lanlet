# Lanlet Function Package 1.0 开放规范

本规范只定义可安装程序文件。运行时 HTTP、WebSocket 和共享文件见 [Host Service 1.0](host.md)，附近节点发现见 [Host Discovery 1.0](discovery.md)。三份规范可以分别实现。

## 1. 容器与扩展名

Lanlet Function Package（简称 Pack）是普通 ZIP 文件，不增加前导头、签名块或私有封装。规范发行扩展名是 `.lanlet`，媒体类型是 `application/vnd.lanlet.pack+zip`；实现也必须接受 `.zip` 和 `application/zip`，并可接受没有可靠扩展名但内容是合法 ZIP 的输入。给文件改名不会改变包格式或身份。

ZIP 内容直接位于根目录。实现必须支持 Stored（方法 0）、Deflate（方法 8）和 UTF-8 相对路径，并拒绝 ZIP64、加密项、符号链接、特殊文件、绝对或回退路径、大小写别名以及根路径 `_lanlet`。当前限制为：压缩文件不超过 64 MiB、最多 4096 项、展开后合计不超过 200 MiB；单项超过 1 MiB 时展开比不得超过 100:1。

## 2. 稳定清单与身份

可更新的正式 Pack 必须在 ZIP 根目录包含不超过 64 KiB 的 `manifest.json`：

```json
{"id":"friends.board","name":"朋友记分板","version":"1.0.0","entry":"ui/index.html"}
```

| 字段 | 约定 |
| --- | --- |
| `id` | 1–96 个小写 ASCII 字母或数字，以 `.` 或 `-` 分段，例如 `friends.board`；发行后保持不变 |
| `name` | 非空显示名称，最多 160 个 UTF-16 单元，不含控制字符 |
| `version` | 规范化的语义版本，最多 64 个字符；同一版本只能对应同一内容 |
| `entry` | ZIP 内存在的、区分大小写的相对 `.html` / `.htm` 文件路径 |

Host 以完整 ZIP 的 SHA-256 作为内容指纹。相同 `id` 和相同指纹重复导入是无副作用操作；相同 `id` 的不同指纹只有在 `version` 严格升高时才能更新。更新保留该 ID 的稳定本机 Origin、浏览器 `localStorage` / IndexedDB 以及 Host 管理的共享文件。包作者不得通过更换 ID 发布更新，否则 Host 必须把它视为另一个应用。

兼容回退：没有清单但根目录存在 `index.html` 的普通 ZIP 可以安装。Host 为它派生 `web.<SHA-256 前 24 个十六进制字符>` ID、`1.0.0` 版本和文件名显示名。内容改变会得到新 ID，因此这种回退只适合一次性导入，不构成可更新发行格式。

SHA-256 只证明内容相同，不证明作者身份。作者身份、商标和再分发权由交付双方自行核实。

## 3. 程序、资源与数据

包内应包含入口运行所需的 HTML、JavaScript、CSS、字体、图片、音视频、模型和相应许可文件。自称离线可用的功能必须在断开互联网后不请求 CDN、远程 API 或远程字体。标准相对 URL 和 `fetch('/...')` 由 Host 在本包 Origin 下解析。

包内是程序与离线资源，不包含接收者的运行数据。浏览器数据存入 `localStorage` / IndexedDB；Host 共享文件通过 Host Service 保存。更新不清除两类数据；卸载清除 Host 管理的共享文件，浏览器存档是否保留由浏览器决定。

## 4. 导入、导出与再分发

实现必须先完整校验 ZIP 中每一个文件，再发布新版本；失败不得替换已经安装的版本。Host 必须保存导入的原始字节，导出时逐字节返回同一 ZIP，不重新压缩。程序包、浏览器存档和 Host 共享文件必须分开保存。

推荐交付名为 `<id>-<version>.lanlet`。兼容旧工具时可以使用 `.zip` 名称。交付至少说明 ID、版本、SHA-256、是否可完全离线、所需 Host Service 能力和再分发许可。

独立实现无需 Dart、Flutter 或 Android：只要能按本规范校验/保存 ZIP，并按 [Host Service 1.0](host.md) 提供应用 Origin，即可运行 Function Package。
