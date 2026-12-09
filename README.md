# Angel Live

[![CI](https://github.com/pcccccc/AngelLive/actions/workflows/ci.yml/badge.svg)](https://github.com/pcccccc/AngelLive/actions/workflows/ci.yml)

<p align="center">
  <img src="./ScreenShot/logo.png" alt="Angel Live Logo" width="120" />
</p>

## 背景

本项目基于 [dart_simple_live](https://github.com/xiaoyaocz/dart_simple_live/) 进行适配。

## 特别感谢

### PackyCode

感谢 PackyCode 对本项目的赞助。

<p>
  <a href="https://www.packyapi.com/register?aff=7cYv">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./ScreenShot/sponsors/packy-dark.png" />
      <img src="./ScreenShot/sponsors/packy-normal.png" alt="PackyCode" width="420" />
    </picture>
  </a>
</p>

PackyCode 是一家稳定、高效的 API 中转服务商，提供 Claude Code、Codex、Gemini 等多种中转服务。具备自动故障转移、智能路由和无限并发等多种功能，让 AI 编程成为真正的生产力工具。

[点此链接注册，立即开始使用！](https://www.packyapi.com/register?aff=7cYv)

### Bugsnag

<a href="https://www.bugsnag.com">
  <img src="https://images.typeform.com/images/QKuaAssrFCq7/image/default-firstframe.png" alt="Bugsnag Logo" width="150" />
</a>

感谢 Bugsnag 提供的开源许可，也感谢 [Telegram 社区](https://t.me/angelliveapp) 各位成员的问题反馈与建议。

## 支持平台

**iOS 17+ · macOS 15+ · tvOS 17+**

适配 26 系列系统与 Liquid Glass。

## 问题反馈

[Telegram](https://t.me/angelliveapp) · [提交 Issue](https://github.com/pcccccc/AngelLive/issues/new/choose)

## 开发环境配置

播放器随源码仓库选择。官方 `pcccccc/AngelLive` 使用 [LGPL 版 KSPlayer](https://github.com/TracyPlayer/KSPlayer)，其他 fork 和无 Git 信息的源码包使用作者的[公开 GPL 版 KSPlayer](https://github.com/kingslay/KSPlayer)。本地构建按 Git 的 `origin` 判断，支持 worktree、SSH 主机别名及从本地仓库克隆。GitHub Actions 按 `GITHUB_REPOSITORY` 判断。

fork 首次构建前在仓库根目录运行 `python3 scripts/prepare_fork_package_locks.py`，将 workspace 和 Dependencies 的播放器锁定到公开版本。fork 的 CI 会自动执行这一步。向官方仓库提 PR 时请保留官方的两份锁文件，CI 会校验它们的来源和版本。公开版 5.6.2 的 XCFramework 提供 macOS、iOS 模拟器和 Apple TV 真机切片，iPhone/iPad 真机和 tvOS 模拟器需上游提供对应切片。[上游平台说明](https://github.com/kingslay/KSPlayer/tree/5.6.2#features)

1. **克隆项目**

   ```bash
   git clone https://github.com/pcccccc/AngelLive.git
   cd AngelLive
   ```

2. **打开项目**

   使用 Xcode 打开 `AngelLive.xcworkspace`。

3. **配置 Bugsnag（可选）**

   本地配置文件为 `Shared/AngelLiveDependencies/Sources/Resources/BugsnagSecrets.local.plist`，已被 Git 忽略。不配置密钥也可使用仓库中的占位配置构建。

4. **运行项目**

   选择对应平台的 scheme，再选择模拟器或真机运行。

## 项目文档

架构、协议、设计与验收入口见[文档索引](docs/README.md)，未完成事项见[TODO](TODO.md)。旧回归记录集中在[历史目录](docs/archive/README.md)。

## 开源项目致谢

感谢以下开源项目及其作者的贡献：

- **播放与弹幕**：[KSPlayer](https://github.com/kingslay/KSPlayer)（FLV 播放）、[FFmpeg](https://github.com/FFmpeg/FFmpeg)、[DanmakuKit](https://github.com/qyz777/DanmakuKit)
- **界面与图像**：[ColorfulX](https://github.com/Lakr233/ColorfulX)、[Kingfisher](https://github.com/onevcat/Kingfisher)、[SimpleToast](https://github.com/sanzaru/SimpleToast)、[swiftui-toasts](https://github.com/sunghyun-k/swiftui-toasts)、[AcknowList](https://github.com/vtourraine/AcknowList)、[Pow](https://github.com/EmergeTools/Pow)
- **网络与数据**：[Alamofire](https://github.com/Alamofire/Alamofire)、[Starscream](https://github.com/daltoniam/Starscream)、[GZipSwift](https://github.com/1024jp/GzipSwift)、[SWCompression](https://github.com/tsolomko/SWCompression)、[SwiftyJSON](https://github.com/SwiftyJSON/SwiftyJSON)、[swift-nio](https://github.com/apple/swift-nio.git)、[swift-protobuf](https://github.com/apple/swift-protobuf.git)、[UDPBroadcastConnection](https://github.com/gunterhager/UDPBroadcastConnection)
- **开发工具**：[InjectionNext](https://github.com/johnno1962/InjectionNext)

## 支持项目

[爱发电](https://afdian.com/a/laopc)

## Star History

<a href="https://www.star-history.com/#pcccccc/SimpleLiveTVOS&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=pcccccc/SimpleLiveTVOS&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=pcccccc/SimpleLiveTVOS&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=pcccccc/SimpleLiveTVOS&type=Date" />
  </picture>
</a>
