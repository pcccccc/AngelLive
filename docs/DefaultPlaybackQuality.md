# 默认画质

FullUI 的播放设置提供「最高画质」「均衡」「省流」，由共享 `PlayerSettingModel.defaultPlaybackQuality` 持久化到 `AngelLive.Setting.DefaultPlaybackQuality`。首次使用及存储值无效时为「最高画质」。设置在下次进入房间时生效。

`RoomPlaybackResolver.initialSelection` 负责首次起播。三种偏好都先在首选 CDN（含已学习的线路）寻找未锁定、具有有效绝对地址或声明 `refreshOnSelect` 的候选。该线路无候选时依插件线路顺序寻找其他线路。所有线路均无候选时退回 `automaticSelection` 的第 0 档回退规则。

## 最高画质

依插件顺序从首个可用候选开始比较，遇到第一个分辨率未知的候选就停止。在此前连续可比较的候选里选像素总数最大的首项，同像素数沿用原格式和帧率顺序。竖屏与横屏按同一尺度计数。若首项分辨率未知，保留首项，因为它可能高于后续已标注的档位。

- 「原画 FLV」和「原画 HLS」均为 1280×720，后续「蓝光 FLV」为 1920×1080 时，选「蓝光 FLV」。末尾的无尺寸音频项不影响选择。
- 如果未知尺寸的「原画」在两个已标注档位之间，只比较它之前的档位。若它在第一位，即使后面有 1080p 也保留「原画」。

每档按以下顺序读取分辨率。

1. 画质项顶层、该项的 `playbackHints`、该项的 `requestContext`。每处优先取完整的 `width` 和 `height`，其次取 `resolution` 字符串（如 `1920x1080`、`1080×1920`）。宽、高可为整数或数字字符串，必须来自同一处且各在 16 至 16384 像素之间。缺失、占位或格式异常的尺寸按未知处理，仍可使用下一处信息。原有上下文字符串继续透传。
2. 标题中独立的宽高标记，其次是标准档位词。360p、480p、540p、720p、1080p、1440p、2160p 分别按 640×360、854×480、960×540、1280×720、1920×1080、2560×1440、3840×2160 比较。2K 对应 1440p，4K 对应 2160p。仅有「原画」「蓝光」等文字时，分辨率未知。播放地址和透传标识 `qn` 均不提供分辨率依据。

HLS master 的具体档位同时保留展示名称和 `RESOLUTION` 尺寸。多档 master 的「自动」项没有固定分辨率，因此首次保留自适应播放。单档 master 可使用唯一档位的尺寸。

## 均衡与省流

同名画质的 HLS、FLV、DASH 格式备选按一个档位计数，选用插件顺序中首个可用格式。归并时仅剥离独立格式标记，帧率、HDR 等其余信息保留，空标题各自保留。`qn` 仅用于透传。

整条候选线路的标题都含标准分辨率档位词时按档位从高到低排列。否则，若所有标题都能识别通用等级「原画、蓝光、超清、高清、标清、流畅」，则按等级排列。其余情况保持插件顺序。相同分辨率保留插件顺序。均衡取去重后的 `count / 2` 档，中间偏低，省流取末档。实际码率取决于可用档位。

## 后续选择与验证

三端 FullUI 手动菜单沿用插件顺序和原有标题。iOS 和 macOS 换房时先按画质偏好与学习到的 CDN 准备目标档位，提交时复用该选择。后续重取参和恢复优先保留当前 CDN 和画质索引。点播电影通过 `VodLongVideoSource` 使用同一首次选档规则，按档位组织剧集的模式仍使用剧集选择。iOS ShellUI 使用直连地址播放器，macOS 和 tvOS 的共享播放入口仅在 FullUI 首次起播时应用画质偏好。

`DefaultPlaybackQualityTests` 覆盖首次选档的分辨率乱序、横竖屏、未知尺寸、同像素数、锁定档、重取流和 CDN 偏好，也验证建议性尺寸的容错和编解码往返。`PlaylistPlatformServiceTests` 覆盖具名 HLS 档位的尺寸透传及「自动」项的首次选择。

验证入口：

```sh
swift test --package-path Shared/AngelLiveCore --filter DefaultPlaybackQualityTests
swift test --package-path Shared/AngelLiveCore --filter 'RoomPlaybackResolverTests|PluginErrorProtocolTests'
```

2026-10-13 使用 Xcode 27.0 RC（27A266a）执行上述测试，分别通过 13 和 25 个测试。首轮三个 workspace scheme 均构建通过，但 macOS 新增设置行的外层布局使行高偏离既有页面，该轮视觉验收不通过。

随后由 `gpt-6-astra / high` 按原页面重写三端新增布局：macOS 复用完整 `PanelNavigationRow` 的标题/副标题结构；iOS 使用已有的导航式 Picker；tvOS 使用已有的 45pt 行高，删除额外占用间距的独立说明项。修订后的三个 workspace scheme 均重新构建通过，error navigator 均为 0。

macOS 原生 UI 工具报截图生成/资产目录错误后，通过 Xcode 调试器使用应用已有的设置导航通知进入页面，缓存实际运行的 NSView 渲染图核对尺寸。首次仅将默认画质 Picker 设为右对齐后，实测仍与应用图标 Picker 相差 18px，未作为通过。Astra 随后将 FullUI 的两个同类 Picker 都固定到相同右侧锚点，ShellUI 保留原有对齐方式。最后编辑后再次执行 workspace BuildProject、检查 error navigator 为 0，并 RunProject 启动新产物后重新捕获。

最终原尺寸图为 2120×1808px：「应用图标」与「默认画质」首行均为 110px（含 2px 分隔线），两组卡片均为 218px；两个 Picker 圆形箭头最大横向范围均为 x=1897…1936，四条对应水平像素切片一致，右边缘偏差为 0。证据文件名为 `AngelLive-default-quality-aligned.png`，原始响应保存在本次临时 MCP 记录中。该证据确认上述实际行高与控件位置；NSView 缓存没有捕获窗口合成材质，不能作为侧栏材质、全窗口颜色或完整交互验收通过证据。

iOS 的 `DeviceInteractionInstallAndRun` 在 600 秒内没有返回匹配的最终响应，未确认新包安装/启动，没有设备截图或交互通过证据。tvOS 仅构建，未安装或交互验收。JEV 缺运行凭据，未执行语义测试。真实直播的默认选流与后续手动切档仍待设备验收。
