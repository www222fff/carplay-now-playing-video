# 在普通 CarPlay 车上显示视频画面：原理总结

不需要 CarPlay 权限，不需要越狱，也不需要车厂支持“车载视频”。
做法是把视频**逐帧当成“正在播放”的封面图**推给 CarPlay。

> [!WARNING]
> **只在停车时观看画面。** 请遵守当地法规。自己实现时，务必加上行驶检测，车一动就停掉画面、只留声音。

> [!NOTE]
> **这个办法不是我发明的。** 核心技巧来自 [Burak4Arslan/video-on-carplay](https://github.com/Burak4Arslan/video-on-carplay)（MIT）。
> 本仓库是我参考它写的 App，以及整理的原理笔记。

## 这个 App 能做什么

- 看《新闻联播》《朝闻天下》《新闻直播间》最近一天的回看，画面显示在 CarPlay“正在播放”页的封面位置。
- 听央视 13 直播。**只有声音，没有画面**，断流后自动重连。
- 点开节目直接出画面。手机可以切到别的 App，画面照样更新。

> [!CAUTION]
> **当前版本关闭了行驶检测和停车确认，车开着时画面不会自动停。只能在停车时使用。**
> 要打开保护，把 `XWLB/PlayerModel.swift` 里的 `motionCheck` 改成 `true`（检测到行驶就只剩声音，停稳后画面自动恢复）；想每次先手动确认已停车，再把 `askParked` 改成 `true`。

### 编译安装

需要 Xcode 和 iOS 18.0 以上的 iPhone。

1. 新建 `Config/Local.xcconfig`，写一行 `DEVELOPMENT_TEAM = 你的团队ID`。这个文件不会被提交。
2. 用 Xcode 打开 `XWLB.xcodeproj`，把 Bundle Identifier 改成你自己的。
3. 选中 iPhone，点运行。

> [!NOTE]
> 节目来自央视网页使用的接口，不是公开提供给开发者的，随时可能失效。节目版权归中央广播电视总台所有。本项目仅供个人学习，与央视无关。

## 为什么不能直接放视频

| 途径 | 卡在哪里 |
|---|---|
| 官方 CarPlay 视频 App（iOS 27+） | 要苹果批准 `com.apple.developer.carplay-video` 权限，车也要支持车载视频，且只能在停车时看 |
| 隔空播放到车机屏（iOS 26.4+） | 不用权限，但车同样要支持车载视频 |
| 往导航 App 的 `CPWindow` 里画视频 | 要苹果批准导航权限，且规定只能画地图 |
| **封面图逐帧刷新（本文）** | **不用权限，普通 CarPlay 就行，但画面只有封面那么大** |

## 原理

任何播放声音的 App，都会被 iOS 当作“正在播放”的 App。CarPlay 会显示它的标题、进度和**封面图**，这一步不检查 CarPlay 权限。
封面图可以随时更换，换得够快，看起来就是视频。

```mermaid
flowchart LR
    A[视频流] --> B[AVPlayer]
    B -->|声音| C[车上音响]
    B -->|AVPlayerItemVideoOutput 取帧| D[缩放成 600×600 图片]
    D --> E[MPMediaItemArtwork]
    E --> F[MPNowPlayingInfoCenter]
    F --> G[CarPlay 正在播放页的封面]
```

## 关键：绕过每秒 2 帧的限制

直接高频更新封面，画面会像幻灯片。原项目测得，`MPNowPlayingInfoCenter` 会合并更新，大约每半秒才往外发一次，也就是**每秒只有 2 帧**。

它把上次发送的时间记在私有变量 `_pushDate` 里。每次更新前把这个时间改成很久以前，更新就会立刻发出：

```swift
import MediaPlayer
import ObjectiveC

enum NowPlayingPush {
    // 私有变量，先确认存在；以后系统改了名字，就退回约 2 fps，不会崩溃
    static let isAvailable: Bool = {
        let cls: AnyClass = MPNowPlayingInfoCenter.self
        return class_getInstanceVariable(cls, "_pushDate") != nil
            && class_getInstanceVariable(cls, "_accessQueue") != nil
    }()

    static func skipWait(_ center: MPNowPlayingInfoCenter = .default()) {
        guard isAvailable,
              let queue = center.value(forKey: "accessQueue") as? DispatchQueue else { return }
        queue.sync { center.setValue(Date.distantPast, forKey: "pushDate") }
    }
}

// 每一帧：
NowPlayingPush.skipWait(center)
center.nowPlayingInfo = info
```

## 其他要点

1. **音频会话用不混音的 `.playback`。** 否则 App 不会成为“正在播放”的 App。
2. **内容标识保持不变。** 固定 `MPNowPlayingInfoPropertyExternalContentIdentifier`，系统才会认为是同一首“歌”换了封面，而不是每帧换一首歌。
3. **标题保持不变。** CarPlay 对标题变化另有限速。
4. **每次都明确发送 `IsLiveStream = false`。** 否则车机可能一直显示“直播”。
5. **不要用 `CADisplayLink` 出帧。** 画面是给车机的，用 `DispatchSourceTimer` 更合适。
6. **渲染放到后台线程，同一时间只渲染一帧。** 来不及就丢帧，不要排队。
7. **宽屏视频放进方形封面，上下会留黑边。** 16:9 的画面只占封面高度的约 56%，可以让用户自己选择裁切多少。

## 行车安全

这部分代码都在，但**当前默认关闭**，打开方法见上文。打开后：

- `askParked`：每次播放先只有声音，手动确认已停车后才推送画面。
- 用 GPS 检测速度，达到约 11 km/h 立刻换回静态封面，声音继续。5–11 km/h 之间，定位精度够好才会停，所以慢速蠕行时可能漏停。
- 一帧渲染完、推送之前，再检查一次是否允许显示。
- 没有定位或车速数据时，明确提示用户无法自动检测。

## 测试情况

| 环境 | 结果 | 来源 |
|---|---|---|
| iOS 27.2 模拟器，原始 25 fps | 推送和系统取走都约 25 fps | 我的 App |
| iOS 27.2 模拟器，模拟行驶 | 画面立刻停止，声音继续 | 我的 App |
| iPhone 15，iOS 27.2.1，App 在前台或后台 | 推送和系统取走都约 25 fps | 我的 App |
| iPhone 15 接 Xcode 27.3 的 CarPlay Simulator | 推送和系统取走都约 25 fps，CarPlay 上以封面小窗口显示 | 我的 App |
| iPhone 13 Pro Max，iOS 27.0.1 | 30 fps 全部被系统取走 | 原项目 |
| 真车，无线 CarPlay | 24 fps 流畅；30 fps 以上偶尔闪出空白封面 | 原项目 |

真车上试过一次早期版本，只有封面、没有画面，很可能是没点当时的停车确认按钮。**现在的版本还没有在真车上测过。**

没有车也能测：用数据线把 iPhone 接到 Mac，在 Xcode 的 Device Hub 里选中它，再点 Device → CarPlay Simulator。模拟手机不行，必须是真机。

App 会把每秒的出帧情况记在手机里的 `Documents/car-log.txt`，方便排查，不会上传。

## 局限

- 画面大小和位置由 CarPlay 决定，做不到全屏。
- 锁屏后画面能不能继续，还没有专门确认。如果只剩声音，就让手机保持亮屏，或用 App 里的黑屏模式。
- 不能显示其他 App 的画面。
- 用了私有变量，不能上架 App Store，将来的 iOS 也可能让它失效。
- 免费 Apple ID 签名的 App，7 天后要重新安装。

## 致谢与许可

核心方法和 `NowPlayingPush` 代码改编自 [Burak4Arslan/video-on-carplay](https://github.com/Burak4Arslan/video-on-carplay)，MIT 许可，原文见 [THIRD_PARTY_LICENSE](THIRD_PARTY_LICENSE)。

本项目与 Apple 无关。CarPlay 是 Apple Inc. 的商标。
