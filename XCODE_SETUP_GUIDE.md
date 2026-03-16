# Xcode 配置手册

这是一份给第一次接触 Xcode 的用户准备的“截图版操作手册”。

说明：

- 这份文档按真实点击路径写
- 你可以一边看文档，一边在 Xcode 里操作
- 文档中预留了“截图建议位”，方便后续补充图片

---

## 1. 安装 Xcode 后的首次准备

### 步骤 1：打开 Xcode

第一次打开 Xcode，系统可能会提示安装组件，直接确认即可。

截图建议：

- 截图 1：Xcode 首次启动页面

### 步骤 2：登录 Apple ID

点击菜单栏：

```text
Xcode > Settings > Accounts
```

然后：

1. 点击左下角 `+`
2. 选择 `Apple Account`
3. 登录你的 Apple ID

为什么要做这一步：

- 后续运行 macOS App 时需要自动签名
- 不登录经常会卡在构建或运行阶段

截图建议：

- 截图 2：`Settings > Accounts`

### 步骤 3：设置 Command Line Tools

点击：

```text
Xcode > Settings > Locations
```

确认：

- `Command Line Tools` 选择的是当前 Xcode 版本

截图建议：

- 截图 3：`Settings > Locations`

---

## 2. 打开工程

在 Finder 中找到项目目录，双击：

```text
WhisperNative.xcodeproj
```

打开后，等待 Xcode 完成索引和依赖解析。

如果顶部状态栏显示：

```text
Resolving Package Dependencies
```

请等它结束。

截图建议：

- 截图 4：工程打开后的主界面

---

## 3. 配置签名

### 步骤 1：选中工程和 Target

在左侧导航栏：

1. 选中蓝色工程图标 `WhisperNative`
2. 在中间区域选择 Target：`WhisperNative`

截图建议：

- 截图 5：工程和 Target 的位置

### 步骤 2：打开 Signing & Capabilities

点击上方页签：

```text
Signing & Capabilities
```

### 步骤 3：设置 Team

在 `Team` 下拉框里，选择你的 Apple 开发账号。

如果没有可选项：

- 说明你还没有登录 Apple ID
- 回到上一节重新配置 `Accounts`

### 步骤 4：检查 Bundle Identifier

找到：

```text
Bundle Identifier
```

如果提示冲突，改成你自己的唯一值，例如：

```text
com.yourname.WhisperNative
```

截图建议：

- 截图 6：Signing & Capabilities 页签

---

## 4. 配置 Capability

如果你开启了 `App Sandbox`，必须确认以下权限存在。

### 必须开启的能力

- `Outgoing Connections (Client)`
- `Audio Input`

含义：

- `Outgoing Connections (Client)`  
  允许 App 连接 Windows 的 ASR 服务

- `Audio Input`  
  允许 App 使用麦克风

### 如何添加

在 `Signing & Capabilities` 页面：

1. 点击左上角 `+ Capability`
2. 搜索 `App Sandbox`
3. 添加后勾选：
   - `Outgoing Connections (Client)`
   - `Audio Input`

截图建议：

- 截图 7：添加 Capability 的入口
- 截图 8：App Sandbox 内部勾选项

---

## 5. 运行前检查 Info.plist

这个项目已经有 `Info.plist`，正常不需要你手改。

但你要知道，这里至少要包含：

- 麦克风用途说明
- 本地网络访问允许

如果你未来复制这个工程重新建 Target，这一步容易漏。

截图建议：

- 截图 9：项目中的 `Info.plist`

---

## 6. 第一次 Build

在 Xcode 顶部工具栏：

1. Scheme 选择 `WhisperNative`
2. Destination 选择 `My Mac`

然后执行：

```text
Product > Clean Build Folder
```

快捷键：

```text
Shift + Command + K
```

然后运行：

```text
Command + R
```

截图建议：

- 截图 10：Scheme 和 Destination 的位置
- 截图 11：Clean Build Folder 菜单位置

---

## 7. 第一次权限授权

### 麦克风权限

第一次运行时，点击开始转录后会请求麦克风权限。

请选择：

```text
允许
```

### 屏幕与系统音频录制权限

如果你启用了系统音转录，系统会请求屏幕录制 / 系统音频录制权限。

请选择：

```text
允许
```

重要说明：

- 这个权限首次授权后，通常需要**完全退出 App 再重新打开**
- 否则系统音采集不会真正生效

截图建议：

- 截图 12：麦克风权限弹窗
- 截图 13：屏幕录制权限弹窗

---

## 8. 如果权限没有弹出怎么办

macOS 对同一个 `Bundle Identifier` 不会每次都重新弹权限框。

你需要手动检查：

```text
系统设置 > 隐私与安全性 > 麦克风
系统设置 > 隐私与安全性 > 屏幕与系统音频录制
```

确认 `WhisperNative` 已经被允许。

如果之前点过拒绝，可以在终端执行：

```bash
tccutil reset Microphone com.hunter.WhisperNative
tccutil reset ScreenCapture com.hunter.WhisperNative
```

如果你改过 Bundle ID，请把上面的 id 换成你自己的。

截图建议：

- 截图 14：系统设置中的麦克风权限页
- 截图 15：系统设置中的屏幕录制权限页

---

## 9. 配置 Windows ASR 地址

App 跑起来以后，顶部有一个输入框：

```text
Windows ASR
```

填入你的 Windows 服务地址，例如：

```text
http://192.168.1.10:8000
```

不要保留：

```text
http://WINDOWS_IP:8000
```

截图建议：

- 截图 16：App 顶部地址输入框

---

## 10. 第一次测试建议顺序

### 先测麦克风

1. 打开 `麦克风 (自己)`
2. 关闭 `系统音 (他人)`
3. 点击 `开始转录`
4. 说一句话

目的：

- 先验证网络、WebSocket、实时转录主链路

### 再测系统音

1. 打开 `系统音 (他人)`
2. 关闭 `麦克风 (自己)`
3. 点击 `开始转录`
4. 播放网页视频或软件声音

目的：

- 验证 ScreenCaptureKit 与系统音采集链路

### 最后双开

1. 同时打开两路
2. 一路播放系统音
3. 一路用麦克风说话

目的：

- 验证双路并发转录

---

## 11. 正常日志长什么样

在 Xcode 底部控制台，正常情况下你会看到：

- `client_id`
- `WebSocket 已连接`
- `收到 ready`
- `start 已发送`
- `收到 started`
- `音频 chunk 已发送`

如果系统音正常采集，还会看到：

- `系统采集流已成功开启`

截图建议：

- 截图 17：正常运行日志

---

## 12. 常见错误与处理

### 错误 1：Signing 报错

处理：

- 检查 `Team`
- 检查 `Bundle Identifier`

### 错误 2：Build 成功但运行不了

处理：

- 重新 `Clean Build Folder`
- 再 `Command + R`

### 错误 3：麦克风正常，系统音没有

处理：

1. 检查屏幕录制权限
2. 完全退出 App 再重新打开
3. 确认当前 Mac 确实正在播放系统声音

### 错误 4：连不上 Windows 服务

在 Mac 终端执行：

```bash
curl -X POST http://WINDOWS_IP:8000/v1/realtime/sessions -H "Content-Type: application/json" -d "{}"
```

如果不通，检查：

- Windows 防火墙
- Windows 服务是否监听 `8000`
- Mac 和 Windows 是否在同一网络

### 错误 5：权限始终不弹窗

处理：

- 去系统设置手动打开
- 或使用 `tccutil reset`

---

## 13. 给第一次使用者的最稳流程

推荐严格照这个顺序走：

1. 安装并打开 Xcode
2. 登录 Apple ID
3. 设置 Command Line Tools
4. 打开工程
5. 配置 `Team`
6. 检查 `Bundle Identifier`
7. 检查 `App Sandbox`
8. 开启 `Outgoing Connections (Client)` 和 `Audio Input`
9. `Clean Build Folder`
10. `Run`
11. 同意权限
12. 完全退出 App
13. 再次 `Run`
14. 输入 Windows ASR 地址
15. 先测麦克风
16. 再测系统音

---

## 14. 后续建议

如果你准备把这份文档发给团队新人，建议补两类截图：

- Xcode 设置类截图
- 系统权限类截图

建议命名：

- `docs/screenshots/xcode-accounts.png`
- `docs/screenshots/signing-capabilities.png`
- `docs/screenshots/microphone-permission.png`
- `docs/screenshots/screen-recording-permission.png`

后续也可以把本文件扩展成真正带图片的 onboarding 文档。*** End Patch
