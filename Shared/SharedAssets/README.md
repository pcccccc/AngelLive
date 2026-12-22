# SharedAssets

共享的资源包，包含在 iOS、macOS 和 tvOS 项目之间共享的颜色、图片等资源。

## 功能特性

- ✅ 跨平台支持（iOS 17+、macOS 15+、tvOS 17+）
- ✅ 自动适配深色模式
- ✅ 类型安全的资源访问
- ✅ SwiftUI 和 UIKit/AppKit 双支持

## 集成方式

本仓库已将 SharedAssets 集成到 `AngelLive.xcworkspace`。从仓库根目录打开 workspace，使用既有本地 Package 引用；不要另开单独工程或重复添加依赖来代替 workspace 构建。

外部项目需要单独复用时，可通过 Xcode 的 Add Local Package 选择本目录，并向使用资源的 target 链接 `SharedAssets` product。包自身最低系统版本以 `Package.swift` 为准，不替代宿主的最低版本。

## 使用方式

### SwiftUI

```swift
import SwiftUI
import SharedAssets

struct ContentView: View {
    var body: some View {
        VStack {
            Text("Hello")
                .foregroundColor(SharedAssets.Colors.appAccent)

            // 或使用便捷方法
            Text("World")
                .foregroundColor(.shared("AppAccentColor"))
        }
    }
}
```

### UIKit (iOS/tvOS)

```swift
import UIKit
import SharedAssets

class ViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SharedAssets.Colors.appAccentUIColor
    }
}
```

### AppKit (macOS)

```swift
import AppKit
import SharedAssets

class ViewController: NSViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.layer?.backgroundColor = SharedAssets.Colors.appAccentNSColor.cgColor
    }
}
```

## 添加新资源

### 添加颜色

1. 在 Xcode 中打开 `Sources/SharedAssets/Resources/Assets.xcassets`
2. 右键 -> New Color Set
3. 配置颜色（支持 Light/Dark mode）
4. 在 `SharedAssets.swift` 中添加访问器：

```swift
public struct Colors {
    public static var yourNewColor: Color {
        Color("YourColorName", bundle: .module)
    }
}
```

### 添加图片

1. 在 `Assets.xcassets` 中添加图片资源
2. 在 `SharedAssets.swift` 中添加访问器：

```swift
public struct Images {
    public static var yourImage: Image {
        Image("YourImageName", bundle: .module)
    }
}
```

## 文件结构

```
SharedAssets/
├── Package.swift
└── Sources/
    └── SharedAssets/
        ├── SharedAssets.swift          # 资源访问器
        ├── AppEmptyStateView.swift    # 空状态、背景类型和设置行图标
        ├── ArcSpinner.swift           # 共享加载样式
        ├── ArcRefreshControlDecoration.swift # iOS 原生刷新装饰
        └── Resources/
            └── Assets.xcassets/         # 资源文件
                ├── AppAccentColor.colorset/
                └── Contents.json
```

## 注意事项

- 资源文件必须放在 `Sources/SharedAssets/Resources/` 下
- 使用 `.module` bundle 来访问 package 中的资源
- 颜色和图片支持自动适配深色模式

## 空状态和设置行图标

`AppEmptyStateView` 在三端共用。通过 `AppEmptySurface` 选择页面、浮层、卡片、紧凑卡片或深色媒体背景。设置行使用 `SettingRowKubaiIcon`。

## Shared loading style

`ArcSpinner(size:lineWidth:)` is the existing player arc: `Circle.trim(0...0.22)`,
round stroke caps, 0.95 seconds per revolution. It inherits `.tint` at 90% opacity.
Player callers preserve their existing dimensions: iOS 42/1.8, macOS 34/1.5,
tvOS 64/2.5, with `.tint(.white)`. Reduce Motion presents a static arc.

Install `.arcLoadingStyle()` outside the scene's presentation modifiers and
on any independent UIKit hosting roots that use this style. To switch styles
without replacing the host content, pass `isEnabled: false` for the native
default renderer. Indeterminate `ProgressView` uses the environment's control
size unless you supply `size` and `lineWidth`. Labels and current-value labels
are retained. Determinate progress uses `LinearProgressViewStyle`.

Visual acceptance must use new builds for each affected host:

- Compare arc length, round caps, white tint and 42/34/64 player dimensions with
  the original player; retain each page's existing container and label spacing.
- Check mini/small/regular/large loading in buttons, lists, sheets and players;
  no new row height, truncation, clipping or hit target changes.
- Check inherited tint in light/dark appearance, labelled and unlabelled loading,
  VoiceOver labels and current values, and stationary arcs with Reduce Motion.
- Verify determinate bars, numeric progress and labels remain native.
- Toggle `isEnabled` and check that navigation and selection survive the
  change. Verify that explicit descendant styles still take precedence.

A `ProgressViewStyle` does not restyle `UIRefreshControl`, SwiftUI's platform
refresh indicator, `UIActivityIndicatorView`, or indicators owned by third-party
views. Those surfaces require a separate, scoped integration; this component
alone does not claim to replace every platform-native loading indicator.

### Native iOS refresh integration

`ArcRefreshControlDecoration` (iOS 16+) decorates an existing `UIRefreshControl`:
`attach(to:isRefreshing:)`, `update(isRefreshing:)`, and `detach()`. One retained
`UIHostingConfiguration` content view renders the same 20/1.5 `ArcSpinner`; a
pull reveals a stationary arc and refreshing rotates it, respecting Reduce
Motion. The decoration retains/restores the original tint and leaves actions,
refresh state, insets and accessibility to the native control.

On iOS, the home and category scroll views embed `ArcRefreshIndicator`.
The probe attaches to the nearest ancestor `UIScrollView` using its public
`refreshControl`. It checks again during view updates, layout and content-offset
changes and makes one deferred attachment attempt. Detaching the probe restores
the original tint. The refresh closures and home release gate own refresh timing.

Plugin management uses SwiftUI `.refreshable`. Refreshable UIKit room lists use
the native `UIRefreshControl`. Favorites hide its spinner and display their own
sync progress.

Verify first and repeated pulls, cancellation before the threshold, successful
and failed refreshes, and leaving and returning during a refresh. Check light and
dark tint, Reduce Motion, tint restoration on detach and a single refresh action
per pull on a new build.

macOS PlatformDetailView also uses SwiftUI `.refreshable`. Its host-generated
indicator is not an explicit ProgressView call site, and the public
ProgressViewStyle API does not guarantee control of that platform indicator.
The current iOS decoration does not cover it; macOS needs separate new-build
observation before claiming every native refresh spinner is replaced. No macOS
refresh implementation is changed by this integration.
