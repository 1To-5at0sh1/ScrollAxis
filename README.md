# ScrollAxis

**Native Apple Silicon (`arm64`) Dual-Engine Scroll Decoupler for macOS 14 – macOS 27.3+**  
**macOS 原生触控板与外接鼠标独立滚轮双引擎 · 默认零键鼠钩子（零 `Accessing Keyboard and Mouse`）**

[English](#-english) | [简体中文](#-简体中文)

---

## 🇨🇳 简体中文

### 为什么需要 ScrollAxis？
在 macOS 14 至 macOS 27.3+ 中，苹果将 `系统设置 › 鼠标 › 自然滚动` 与 `系统设置 › 触控板 › 自然滚动` 绑定到了同一个全局布尔值（`com.apple.swipescrolldirection`）上——关掉鼠标的自然滚动，触控板的双指滑动也会跟着反过来。

此外，在 macOS 27.3+ 中，任何通过 `CGEventTap` 挂载全局输入事件钩子的常驻工具，都会被系统自动标记为 **`Accessing Keyboard and Mouse`** 并显示在顶部菜单栏或蓝色实时活动胶囊中。

### 双引擎架构（Build 102）

1. **零钩子触控感应模式（`Zero-Hook Touch-Sense Mode`，默认开启）**
   - **彻底告别 `Accessing Keyboard and Mouse`**：完全不创建任何 `CGEventTap` 键鼠钩子、不申请「系统与 App 保护覆盖（辅助功能）」或「输入监控」权限，并在安装或切换模式时通过系统标准 `tccutil reset` 自动撤销旧版遗留权限。因为没有任何键鼠监听钩子，macOS 顶部菜单栏或蓝色胶囊中 **永远不会出现 ScrollAxis**。
   - **120Hz 电容触控感应 + 原生方向秒切**：当手指接触内置 MacBook 触控板或妙控触控板（自动排除妙控鼠标）时，毫秒级将系统滚动方向设为 **自然滚动**；手指抬起并完成惯性滑行（默认 `1.10s` 保持，一旦移动外接鼠标光标则 `> 7.5pt` 立即切回）后，自动恢复为外接鼠标的 **传统滚轮方向**。
   - **100% 原厂内核手感**：鼠标光标加速度曲线、回报率、左右键、前进/后退侧键以及第三方鼠标驱动（Logi Options+、Mos、LinearMouse、SteerMouse、BetterMouse）完全直通无冲突。

2. **双轴增强钩子模式（`Pro Dual-Axis Hook Mode`，可选）**
   - 面向需要 **拇指侧滚轮 `0.25x ~ 5.0x` 灵敏度倍率放大**、**`120Hz` 像素级平滑惯性**、**`Shift + 主滚轮` 智能分流** 以及 **按设备 VID/PID 独立配置（支持雷柏 MT750PRO 等蓝牙 + 2.4G 多模关联）** 的进阶场景。
   - 仅订阅 `scrollWheel` 掩码（`< 3μs` 纯内存热路径），通过苹果官方 `系统设置 › 隐私与安全性 › 系统与 App 保护覆盖` 透明授权管理。

### 纯命令行本地编译、签名与安装（无需 Xcode.app）

仅需 macOS Command Line Tools（`xcode-select --install`）：

```bash
cd ScrollAxis
make build && make verify && make install
```

- **进驻「系统设置」侧边栏**：安装纯 Objective-C / AppKit 编写的轻量级 `~/Library/PreferencePanes/ScrollAxis.prefPane`（零 SwiftUI 跨进程卡死、零重复 Bundle ID），无 Dock 图标，默认不占用顶部菜单栏。
- **本地持久化代码签名锚点**：`scripts/ensure_local_cert.sh` 在本地登录钥匙串自动生成并锚定自签名证书（`ScrollAxis Local Signer`），本地重编译与内置 GitHub Releases OTA 热更新均保持签名一致。
- **100% 本地构建直传 GitHub Release（零云端 Actions 虚拟机）**：
  ```bash
  make publish
  ```

---

## 🌐 English

### Why ScrollAxis?
Through macOS 27.3+, Apple still binds `System Settings › Mouse › Natural Scrolling` and `System Settings › Trackpad › Natural Scrolling` to the exact same `com.apple.swipescrolldirection` flag—toggling one flips the other. Meanwhile, on macOS 27.3+, every background utility holding a `CGEventTap` is listed by macOS under **`Accessing Keyboard and Mouse`**.

### Dual-Engine Architecture (Build 102)

1. **Zero-Hook Touch-Sense Mode (`zeroCapsuleNative`, Default)**
   - **Zero `"Accessing Keyboard and Mouse"`**: Registers **zero `CGEventTap` hooks** and holds **zero Accessibility / Input Monitoring permissions** (automatically revoking any legacy `org.scrollaxis.app` TCC grant on install or mode switch via standard `tccutil reset`). Because ScrollAxis genuinely holds zero keyboard/mouse hooks, it never appears in the macOS 27.3+ menu-bar notice or Live Activity capsule.
   - **120Hz Capacitive Trackpad Sensing**: Detects finger contact on built-in MacBook Trackpads and Magic Trackpads (excluding Magic Mouse), switching macOS to **Natural Scrolling** on touch and reverting to **Classic Wheel Scrolling** once trackpad momentum finishes (`1.10s` configurable hold, with instant handoff whenever the external mouse cursor moves).
   - **100% Stock Kernel Pointer & Click Path**: Zero impact on mouse acceleration, polling rate, clicks, side buttons, or coexisting mouse drivers (`Logi Options+`, `Mos`, `LinearMouse`, `SteerMouse`, `BetterMouse`).

2. **Pro Dual-Axis Hook Mode (`proEventTap`, Optional)**
   - Optional `< 3μs` `scrollWheel`-only `CGEventTap` engine unlocking per-HID-device profiles, `0.25x–5.0x` thumb side-wheel speed amplification, `120Hz` sub-pixel smooth glide, Bluetooth + 2.4G multi-mode profile linking, and Smart `Shift + Main Wheel` direction splitting, managed transparently through Apple's official `System Settings › Privacy & Security › System & App Protection Override` pane.

### Bare Command Line Tools Build & Local Release Upload (No Xcode Required)

```bash
cd ScrollAxis
make build && make verify && make install
```

To package a locally signed `.dmg` + `.zip` + `SHA256SUMS.txt` and publish directly to GitHub Releases from your Mac (zero GitHub Actions cloud VMs):

```bash
make publish
```

### License
MIT License.
