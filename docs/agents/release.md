# 发布渠道、版本与上传规则

**触发条件：查询发布版本、维护发布规则或技能、上传或发布。** 按根 [AGENTS.md](../../AGENTS.md) 的顺序在相关操作前读取；本流程与根指南同等效力，不能绕过根文件红线。未特别说明的路径均相对仓库根目录。

本文件是 AngelLive 渠道矩阵、版本/Build、产物和签名约束的唯一来源；个人 `angellive-release` Skill 负责查询与执行流程，不能替代或另存一份矩阵。根指南始终约束授权、代码模式和验收。

名称以仓库中实际存在的 scheme 为准。TestFlight（TF）、App Store 和 macOS 独立分发各自确定版本和准备产物。2026-11-30 起，iOS/tvOS 的「TF」指 App Store Connect TestFlight，macOS 的「TF」指通过 GitHub Release 和 Sparkle 分发的预发布 DMG。

| 渠道 | 平台 | Scheme | Archive 配置 | 营销版本 | Build |
| --- | --- | --- | --- | --- | --- |
| TestFlight | iOS | `AngelLive` | `Release` | 当前 TF 版本 | 当前版本线最大 Build + 1 |
| TestFlight | tvOS | `AngelLiveTVOS-SimpleLive` | `Release-SimpleLive` | 当前 TF 版本 | 当前版本线最大 Build + 1 |
| App Store | iOS | `AngelLive` | `Release` | `2.x.x`，每次发布确定具体值 | `1` |
| App Store | macOS | `AngelLiveMacOS-AppStore` | `Release` | `2.x.x`，每次发布确定具体值 | 动态递增 |
| App Store | tvOS | `AngelLiveTVOS` | `Release` | `2.x.x`，每次发布确定具体值 | `1` |
| DMG / Sparkle | macOS | `AngelLiveMacOS` | `Release` | `2.x.x`，每次发布确定具体值 | 动态递增 |

- **必读与范围**：版本查询、规则维护及发布前必须读取 `$angellive-release`（未发现则读个人技能目录的 `angellive-release/SKILL.md`）；本文件保留项目约束，操作步骤按技能执行。维护规则不启动发布、不催要版本或凭据；仅查询不改版本、不构建上传。
- **iOS/tvOS TestFlight 版本与 Build**：查 App Store Connect 和本地配置，保持各自当前 TF 营销版本，无需选择主/次/补丁版本。按同一 ASC 应用、平台、营销版本线分页查询构建，取数字最大 Build 加 `1`。
- **App Store 和 macOS DMG/Sparkle 版本与 Build**：实际发布先查各渠道线上状态及本地配置，未指定时让用户选择具体主/次/补丁版本，确认前不改版本或构建上传。`2.x.x` 须落实为具体版本，默认维持该系列，用户选择主版本升级时更新约定。固定 Build `1` 冲突先核对是否本轮同一产物，不重传或静默改号；macOS 按各渠道已上传/发布、待发布、本地及 Sparkle `sparkle:version` 取更大 Build，不重置或强行统一。
- **产物隔离**：按矩阵分别归档到独立目录，核对实际产物的 Bundle ID、版本、Build 与目标渠道，ASC 应用按 ID 核对。iOS/tvOS TF 使用当次归档参数设置 Build，保留共享工程及其他渠道的版本和 Build 配置。tvOS 宿主与 Top Shelf 版本/Build 一致。
- 使用隔离源码目录归档时，按[环境配置](xcode-mcp.md)带入本机为该目标准备的可选 Bugsnag 配置。上传前比对导出包与发布环境的该平台配置，只记录是否存在且匹配，不打印配置值。
- **渠道工具与签名**：ASC 查询/上传/发布统一用 `asc`，构建导出走根 workspace。macOS 商店包不得含 Sparkle；DMG 用 `AngelLiveMacOS`，按 `macOS/Distribution/DMG/README.md` 完成 Developer ID 签名、公证、staple 及版本/Build/架构/签名校验。认证与私钥仅存钥匙串或仓库外受限位置。
- **DMG / Sparkle**：用 `gh` 核对当前远端、tag、附件后上传 GitHub Release，不覆盖同名已发布附件。macOS「TF」沿用 GitHub prerelease 和 appcast 的 `beta` 渠道。以匹配公钥的私钥签署最终 DMG，更新根 `appcast.xml` 的下载 URL、字节长度、签名、营销版本与 Build。分别核验附件可下载、目标 feed 条目已发布、客户端可发现对应渠道的更新，再报告自动更新状态。当前客户端只发现默认渠道的更新。见 [Sparkle 渠道规则](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html)。
- **状态与证据**：上传、处理、TF 分发、提审、上架、feed 生效分别记录，按授权范围执行；仅上传不自动分发/提审/上架，结果不确定先查询再决定重试。日志、校验、本次回执及 Build ID 保存在忽略的 `build/` 或 `runs/`，逐渠道报告成功/失败/阻塞。本文件取代旧发布约定，FullUI/ShellUI、构建和验收门禁仍有效。
