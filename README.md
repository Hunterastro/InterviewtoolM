# WhisperNative

一个基于 macOS + SwiftUI 的双路实时转录工具：

- `系统音 (他人)`：抓取 macOS 系统输出音频，如网页视频、会议软件、播放器声音
- `麦克风 (自己)`：抓取本机麦克风输入
- 后端使用 Windows 机器上本地部署的 `Qwen3-ASR` 实时服务

## 功能特性

- 双路音频独立采集与独立转录
- 通过稳定 `client_id` 连接 Windows 实时 ASR WebSocket
- 支持自动重连
- 本地做基础 VAD 门控，减少空白音频上传
- 实时显示转录内容，并在停顿后自动分段

## 项目结构

核心文件：

- `WhisperNative/AudioCaptureEngine.swift`
  负责系统音采集
- `WhisperNative/MicCaptureManager.swift`
  负责麦克风采集
- `WhisperNative/RealtimeASRService.swift`
  负责 WebSocket 连接、重连、消息收发
- `WhisperNative/WhisperManager.swift`
  负责转录状态、实时文本、最终文本与分段逻辑
- `WhisperNative/ContentView.swift`
  负责主界面与权限请求
- `WhisperNative/ClientIdentityStore.swift`
  负责稳定 `client_id` 的持久化

## 环境要求

- macOS 14 或更新版本
- Xcode 15 或更新版本，建议最新版
- 一台可访问 Windows ASR 服务的 Mac
- 一台已启动 Qwen3-ASR 实时服务的 Windows 主机

## 后端协议

当前客户端使用的主流程：

1. 生成并持久化稳定 `client_id`
2. 连接：

```text
ws://WINDOWS_IP:8000/v1/realtime/ws?client_id=YOUR_STABLE_CLIENT_ID
```

3. 收到：

```json
{
  "type": "ready",
  "session_id": "...",
  "client_id": "..."
}
```

4. 客户端发送：

```json
{
  "type": "start",
  "sample_rate": 16000,
  "language": "Chinese",
  "channels": 1,
  "sample_width": 2,
  "audio_format": "pcm_s16le",
  "context": ""
}
```

5. 后续持续发送 `16kHz / mono / pcm_s16le` 音频块

## 快速开始

### 1. 打开工程

在 Finder 中双击：

```text
WhisperNative.xcodeproj
```

### 2. 配置签名

在 Xcode 中选择：

1. 工程 `WhisperNative`
2. Target `WhisperNative`
3. `Signing & Capabilities`

需要确认：

- `Team` 已选择你自己的 Apple 开发账号
- `Bundle Identifier` 唯一

如果 Xcode 提示 bundle id 冲突，可以改成：

```text
com.yourname.WhisperNative
```

### 3. 配置 Capability

如果启用了 `App Sandbox`，必须开启：

- `Outgoing Connections (Client)`
- `Audio Input`

否则会出现：

- 连不上 Windows 服务
- 麦克风不能采集

### 4. 第一次运行

在 Xcode 顶部选择：

- Scheme: `WhisperNative`
- Destination: `My Mac`

然后执行：

1. `Product > Clean Build Folder`
2. `Cmd + R`

### 5. 授予权限

第一次运行需要允许：

- 麦克风权限
- 屏幕与系统音频录制权限

注意：

- 屏幕录制权限首次授权后，通常要**完全退出 App 再重新打开**

### 6. 输入 Windows 服务地址

App 启动后，在顶部输入：

```text
http://192.168.1.10:8000
```

不要保留 `WINDOWS_IP` 占位符。

## 使用方法

### 只测试麦克风

1. 打开 `麦克风 (自己)`
2. 关闭 `系统音 (他人)`
3. 点击 `开始转录`
4. 对着麦克风说话

### 只测试系统音

1. 打开 `系统音 (他人)`
2. 关闭 `麦克风 (自己)`
3. 点击 `开始转录`
4. 播放网页视频、播放器声音或会议软件声音

### 双路同时测试

1. 打开两路开关
2. 点击 `开始转录`
3. 一路播放系统音，一路说话

## 正常运行时的表现

正常情况下，你会在 Xcode 控制台看到类似日志：

- `client_id`
- `WebSocket 已连接`
- `收到 ready`
- `start 已发送`
- `收到 started`
- `音频 chunk 已发送`

前端会看到：

- 主文本区实时出现 `[进行中] ...`
- 停顿后自动落成最终分段

## 常见问题

### 1. Build 失败，签名报错

检查：

- `Signing & Capabilities > Team`
- `Bundle Identifier` 是否唯一

### 2. 点击开始后没有权限弹窗

macOS 对同一个 bundle id 只会在首次请求时弹一次。

去系统设置里检查：

- `隐私与安全性 > 麦克风`
- `隐私与安全性 > 屏幕与系统音频录制`

如需重置：

```bash
tccutil reset Microphone com.hunter.WhisperNative
tccutil reset ScreenCapture com.hunter.WhisperNative
```

### 3. 连不上 Windows 服务

先在 Mac 终端验证：

```bash
curl -X POST http://WINDOWS_IP:8000/v1/realtime/sessions -H "Content-Type: application/json" -d "{}"
```

如果不通，检查：

- Windows 防火墙
- 端口 `8000`
- Mac 和 Windows 是否在同一网络

### 4. 系统音没有转录

检查：

- 屏幕录制权限是否已授权
- 授权后是否完全重启 App
- 是否真的有系统输出声音

### 5. 麦克风或系统音出现口头词、标点抖动

项目已经做了本地门控、填充词过滤和实时稳定化。如果还想继续调，可以继续调：

- `VoiceActivityDetector.swift`
- `WhisperManager.swift`

## 推荐首次验证顺序

建议按这个顺序测试，排查最快：

1. 只开麦克风
2. 只开系统音
3. 再双开

## 额外文档

更详细的第一次使用配置，请看：

- `XCODE_SETUP_GUIDE.md`
