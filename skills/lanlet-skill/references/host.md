# Lanlet Host Service 1.0 开放规范

本规范定义已安装 Function Package 的浏览器运行环境。它不定义包容器（见 [Function Package 1.0](pack.md)）、发现机制（见 [Host Discovery 1.0](discovery.md)）或远程管理 API。

## 1. Origin 与静态资源

Host 为每个 Pack ID 分配独立且稳定的 HTTP Origin。参考实现使用稳定 TCP 端口；其他实现可以使用等价的独立 Origin。相同 ID 更新后 Origin 不变，以保留浏览器 `localStorage` 和 IndexedDB；不同 ID 不得共享 Origin。网络切换不应改变本机打开地址。

`GET /` 和 `HEAD /` 提供清单的 `entry`。其他安全相对路径提供相应静态文件，目录以 `index.html` 回退。Host 必须阻止路径穿越和包目录外读取，设置正确或保守的媒体类型，并至少禁止插件对象和第三方嵌入。Pack 根路径 `_lanlet` 由 Host 保留。

局域网发布是用户明确开启的状态。未发布的包只监听本机；公开（Public）包、下载文件和共享文件可通过 IPv4 HTTP/WS 明文访问。密码包使用下述 TLS 访问扩展，不通过明文提交密码；关闭分享不影响原有本机 Origin。

## 2. 目录和下载

Host 可以在目录 Origin 列出当前可访问的应用，并提供：

- `GET|HEAD /packs/<id>.zip`：原始导入包，`application/zip`；
- `GET|HEAD /lanlet.apk`：仅在用户明确提供完整 APK 时存在。

目录不提供安装、卸载、更新或其他管理 HTTP API。管理属于设备本地界面或进程内 API。实现可以另外以 `.lanlet` 名称导出同一原始 ZIP，但不得改变内容。

## 3. 通用 WebSocket

页面连接本包 Origin 的 `/_lanlet/ws?channel=table-1`。`channel` 为 1–64 个 ASCII 字母、数字、下划线或短横线；缺省为 `default`。

```js
const url = new URL('/_lanlet/ws?channel=table-1', location.href)
url.protocol = location.protocol === 'https:' ? 'wss:' : 'ws:'
const socket = new WebSocket(url)
socket.onmessage = ({data}) => {
  const event = JSON.parse(data)
  if (event.type === 'welcome') console.log(event.id, event.peers)
  if (event.type === 'message') console.log(event.from, event.data)
}
socket.send(JSON.stringify({type: 'send', data: {ready: true}}))
```

| 方向 | JSON | 含义 |
| --- | --- | --- |
| Host → 新连接 | `{"type":"welcome","id":"...","peers":["..."]}` | 分配临时连接 ID；`peers` 是本频道已有连接 |
| Host → 其他连接 | `{"type":"join","id":"..."}` / `{"type":"leave","id":"..."}` | 成员变化 |
| 页面 → Host | `{"type":"send","data":...}` | 广播给同一包、同一频道的其他连接 |
| 页面 → Host | `{"type":"send","to":"连接ID","data":...}` | 单播给当前在线目标 |
| Host → 接收方 | `{"type":"message","from":"发送方ID","data":...}` | 业务数据原样传递 |

只接受 JSON 文本帧；单条最多 64 Ki 个 UTF-16 单元，每连接每秒最多 100 条，每包最多 64 个连接。发送者自行更新本地 UI。连接 ID 在重连后改变，Host 不保存业务消息；应用自行实现初始状态和重连同步。

浏览器请求携带的 `Origin` / `Sec-Fetch-Site` 必须表示本包同源或无导航来源；明确的跨 Origin 请求返回 403。非浏览器客户端仍需把这些接口视为仅供当前包使用，Host 不提供跨包授权机制。

## 4. 通用共享文件

同一 Pack 安装实例的参与者共享以下接口。文件名仅用于展示，读取使用 Host 分配的 ID。

| 请求 | 返回 |
| --- | --- |
| `GET /_lanlet/files` | JSON 数组，元素为 `{"id":"...","name":"photo.jpg","size":123,"type":"image/jpeg"}` |
| `POST /_lanlet/files?name=<文件名>` | 请求体必须是 `application/octet-stream`；成功为 201 和文件记录 |
| `GET|HEAD /_lanlet/files/<id>` | 文件字节；支持单段 HTTP Range |
| `GET /_lanlet/files/<id>?download=1` | 附件下载 |

上传使用流式存盘。当前限额为单文件 1 GiB、每包 4 GiB、1000 个文件和两路并行上传；并行上传按最大文件大小预留空间。HTML、SVG 等主动内容必须作为附件或保守的 `application/octet-stream` 返回，所有文件响应使用沙箱 CSP。

同 ID 的版本更新保留共享文件。卸载会清除它们；之后重装即使恢复相同 ID，也属于新的安装实例，不得重新暴露旧共享文件。

## 5. 生命周期边界

Host 更新包时保持稳定监听和 Origin；新的请求看到新版本，已移除包的实时连接关闭。Host 停止或设备进程被系统终止时，活动会中断。基础静态 Host 不要求后台 JavaScript、消息持久化、Host 迁移或账号。实现密码访问扩展时必须遵守下述 TLS 与逐包鉴权边界。

一个仅实现静态资源和稳定 Origin 的 Host 已可运行普通离线 Pack；WebSocket 和共享文件是按应用需要实现的独立公共能力，不构成专用游戏框架。


## 6. 可验证节点与逐包访问扩展

参考实现保留原有本机 HTTP Origin，并为目录及每个包增加 HTTPS 监听。包 HTTPS 端口是其稳定 HTTP 端口加 10000；目录 TLS 端口从节点描述中获取，不假定等于目录 HTTP 端口。两种 Origin 不共享浏览器存储。本机界面始终使用原 HTTP Origin，故开启密码或关闭对外分享不会迁移本机存档。

`GET /_lanlet/node` 在 HTTP 和 HTTPS 目录均提供 JSON：

```json
{"protocol":1,"nodeId":"64位小写十六进制证书SHA256","name":"厨房","port":19430,"securePort":43117,"packs":[{"id":"file-album","name":"传送站","version":"1.0.0","port":23000,"securePort":33000,"access":"password"}]}
```

`access` 为 `public`、`password` 或 `closed`。显示名、IP、HTTP JSON 和发现 TXT 均不是身份认证。`nodeId` 是持久化自签名 TLS 证书 DER 的 SHA-256 指纹。证书及 EC 私钥由成熟 X.509/密码库生成；重启、改名和换 IP 不换身份。删除节点私钥会生成新的身份，客户端不得沿用旧凭据。

主机把密码保存为独立随机盐和 PBKDF2-HMAC-SHA256（600000 次）验证值，不保存明文密码。策略绑定包安装实例；修改策略/密码使会话及单次票据失效并关闭 WebSocket。旧安装的令牌不能用于重装。

- Public：网络访问无需密码。
- Password：页面、静态资源、共享文件列表/上传/下载、原始 ZIP 和 WebSocket 均必须验证本包密码或有效会话。HTTP GET/HEAD 引导到 HTTPS，HTTP 修改请求不接受凭据。
- Closed：网络请求拒绝。
- 本机运行：仅 HTTP 的 loopback 对端与字面 loopback Host，且浏览器 Origin / Fetch Metadata 同源时，允许直接使用原有本机 Origin。此例外不用于 HTTPS 原生访问，也不允许网络地址、DNS 名称或跨源浏览器请求取得本机权限。

普通浏览器在 HTTPS 页面输入一个访问密码，无账号或用户名。表单限于同源提交，成功后返回原页面/ZIP；Host 发放不透明随机会话，最长 8 小时，Cookie 使用 `__Host-` 前缀、Secure、HttpOnly、SameSite=Strict，并按包命名。令牌同时绑定包、安装实例与策略版本。Cookie 不按端口隔离，因此 Host 必须按包校验令牌并拒绝跨源操作，不能把 Cookie 的存在当作跨包授权。自签名证书的首次浏览器信任需由访问者确认；原生客户端使用指纹固定避免该人工证书步骤。

原生客户端可在**已固定身份的 TLS 连接**发送 `Authorization: Basic base64(UTF8("lanlet:" + password))`。`lanlet` 是协议固定占位符，不是用户账号。参考 API `PinnedNodeClient(nodeId)` 使用空信任根并仅接受匹配的证书指纹，拒绝 HTTP 和自动重定向；`.request(uri, password: ...)`、`.describe(catalogUri)` 可供桌面/移动客户端使用。已记住的密码只能由系统凭据库读取，并且仅在该固定 TLS 身份验证成功后发送；禁止根据 HTTP 自报的 nodeId 自动提交。

原生客户端需要移交浏览器时，可在包的 HTTPS Origin 以有效密码 `POST /_lanlet/session`，获得 `{"ticket":"随机不透明值","expiresIn":30}`。同一包 `GET /_lanlet/open?ticket=...` 单次兑换为上述浏览器会话并跳转 `/`。票据仅有效 30 秒，禁止跨包使用及重放；响应禁止缓存和 Referrer 传播。应用应优先使用始终固定 TLS 的原生访问通道；外部浏览器独立执行自己的证书信任检查。
