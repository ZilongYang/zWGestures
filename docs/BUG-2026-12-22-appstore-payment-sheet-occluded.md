# BUG：常驻的全屏透明叠加窗会让 macOS 27 App Store 的购买确认框「失明」

- 日期：2026-12-22
- 状态：已修复；子龙已在本机使用约 1–2 天后验收通过（2026-12-26）
- 影响版本：zWGestures 0.3.0 (3)（`/Applications/zWGestures.app`）
- 环境：macOS 27.2.1 (26B131)，MacBookPro18,3（Apple M1 Pro），双显示器
- 触发条件：「显示轨迹」开着（偏好 `ShowPath` 默认 `true`）

## 现象

在 App Store 里下载带 App 内购买项目的免费 App（实测：闪电右键-QuickRight），点「获取」后：

- 购买确认框弹出，能看到 App 名、开发者、「提供 App 内购买项目」、账户信息，右上角「取消」可用；
- 但底部本该是「安装」按钮的地方**永远是空白**（辅助功能树里 `footer` 只有一个空格），主窗口的「获取」按钮一直转圈（「正在加载」）；
- 不报任何错，等多久都不会恢复；只能点取消。
- 期间排查过、均**不是**原因：系统代理开启/关闭、Clash 分流规则、Apple 系统状态页、付款方式（账户里两张银联卡都在、国家地区正常）、重启 App Store / `appstoreagent` / `AMSUIPaymentViewService`、在「媒体与购买项目」里关闭「使用触控 ID 购物」并把免费下载/购买都设为「始终不需要」。

## 定位证据

1. `CGWindowListCopyWindowInfo` 显示 zWGestures 在主屏和副屏各有一个全屏窗口，层级极高、`onscreen=true`：

   ```
   owner=zWGestures  layer=2147483628  x=0      y=0    w=2304 h=1296
   owner=zWGestures  layer=2147483628  x=-1512  y=229  w=1512 h=982
   ```

   这个 layer 数值正是 `CGShieldingWindowLevel()` 取整后的 `NSWindow.Level`。

2. 结束 zWGestures 进程（`kill -9`）后，上面两个窗口立刻从窗口列表消失。再次在 App Store 点「获取」，**同一个确认框底部出现了「安装」按钮**：点击后成功下载安装，App Store 按钮从「获取」变成「打开」，`/Applications/QuickRight.app`（2.3，`net.icheese.QuickRight`）出现。

3. 诊断过程中还观察到另一个完全无关的透明浮层（DSH Computer Use 的辅助窗 `dsh-cua-animator`，普通窗口层，bounds 与 App Store 窗口/确认框重合）也能让同一确认框变回空白；把它也去掉后安装成功。
   → 说明触发点是系统对「确认框被别的窗口盖住」的判定，而不是 zWGestures 画了什么内容。
   → 同类案例（其他 App 的悬浮宠物遮住 App Store 验证 UI，隐藏桌宠即恢复）：<https://github.com/openai/codex/issues/49842>、<https://github.com/openai/codex/issues/66446>、<https://github.com/jizhi0v0/macos27-beta-issues/issues/33>（PassKit 日志 `Payment UI is occluded: true`，建议 `orderOut` 而不是只把 `alphaValue` 设 0）。

## 对应代码

`zWGestures/Overlay/StrokeOverlayController.swift`：

- `OverlayPanel`（约 L209）`init`：`NSPanel`，`styleMask: [.borderless, .nonactivatingPanel]`，`contentRect: screen.frame`，`isOpaque = false`、`backgroundColor = .clear`、`hasShadow = false`、`ignoresMouseEvents = true`，
  `level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))`，
  `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`。
- `start()`（约 L60）→ `rebuildPanels()`（约 L97）为**每个 `NSScreen`** 创建一个 `OverlayPanel`；`updatePanelVisibility()`（约 L106）在 `style.showPath` 为真时对所有 panel 调用 `orderFrontRegardless()`。
- `refresh()`（约 L115）每 8ms 一帧：只计算 `visible = style.showPath && !state.isEmpty && alpha > 0` 并让 view 擦掉轨迹，**空闲时从不对 panel 调 `orderOut`**；`orderOut` 只出现在 `stop()`、`rebuildPanels()` 里。→ 只要「显示轨迹」开着，透明全屏窗就常驻在所有窗口之上（包括全屏 App 与系统付款确认框）。
- 次生问题：`apply(style:)` 只调 `updatePanelVisibility()`，而该函数在 `shouldShow == false` 时什么都不做——把「显示轨迹」从开切到关，已经上屏的 panel 不会被撤下。

`zWGestures/App/EngineController.swift`：

- `pause(reason:)`（约 L199）会调 `overlay.stop()` → `StrokeOverlayController.stop()` 对每个 panel `orderOut(nil)` 并 `panels.removeAll()`；`resume()` → `startIfPermitted()` → `overlay.start()` 重新 `rebuildPanels()`。
- 即**「暂停手势引擎」可以临时解除遮挡**（比彻底退出 App 轻），但「继续手势引擎」后全屏浮层会重新出现，问题会复发。

## 建议修复方向

1. **空闲时不保留窗口**：`refresh()` 里当 `visible == false`（未在绘制且淡出已结束）时对 panel 调 `orderOut(nil)`；仅在 `visible` 由 false 变 true 的那一帧 `orderFrontRegardless()`。让窗口只在手势轨迹存在的那约 1 秒（绘制 + hold 0.5s + fade 0.5s）内出现。需实测：按下到首帧的延迟是否可接受。
2. 若要降低 level 以避开系统付款确认框，注意会失去「盖在全屏 App/菜单栏之上」的能力，需权衡。
3. 顺手修掉 `showPath` 关掉后旧 panel 不撤下的问题。

## 修复（2026-12-22）

按方向 1 实施：**空闲的叠加窗不再留在屏上**，只在确实有轨迹可画的 1 秒左右（绘制 + hold 0.5s +
fade 0.5s）上屏。

- 新增 `ZWGCore/Overlay/OverlayPanelState.swift`：纯状态机，只有
  `showPath && hasTrail && alpha > 0` 才允许面板在屏上，并把上屏/撤下/无需动作作为转移返回。
  对应单元测试 `ZWGCore/Tests/ZWGCoreTests/OverlayPanelStateTests.swift` 覆盖空闲、淡出结束、
  关闭显示轨迹、面板重建后重新上屏。
- `StrokeOverlayController.refresh()` 用该状态机决定是否调 `orderFrontRegardless()`；当
  `visible` 转 false（含淡出到 alpha = 0）时，先把旧轨迹所在区域真正擦进 backing store，再对
  每个 panel 调 `orderOut(nil)`。`start()`/`rebuildPanels()` 后新面板默认隐藏，等下一帧有轨迹
  才上屏。
- 上屏的那一帧在 `orderFrontRegardless()` 后立即 `displayIfNeeded()`，并给 `OverlayPanel` 设
  `animationBehavior = .none`，避免默认的入窗/出窗动画拖慢首帧或在淡出后继续滞留。
- `apply(style:)` 在 `showPath == false` 时立即清空视图并撤下已上屏的面板；以前只在
  `shouldShow == true` 时做事，关掉开关不会撤窗。
- 面板层级、`collectionBehavior`、点击穿透均未改，所以全屏 App / 菜单栏上方的绘制能力不变。

验证（2026-12-22）：

- `make lint` 通过；`make test` 320 项全部通过（含新增 4 项面板状态机测试）。
- Release 本机构建并装到 `/Applications/zWGestures.app`（覆盖前备份在
  `build/artifacts/zWGestures-before-appstore-fix-20261222.app`）。本机 Xcode 27.2 直接
  `make build` 会因 DSH 沙箱挡住 `swift-plugin-server` 宏插件而在 `SettingsPanel.swift` 报错；
  用 `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'` 构建即成功，未改任何 UI 源文件。
- 真实配置启动后空闲检查：`CGWindowListCopyWindowInfo(.optionOnScreenOnly)` 中 zWGestures
  窗口数为 0；`.optionAll` 里只有 2 个 `orderOut` 后的隐藏 panel（主屏 2304×1296、副屏
  1512×982）。
- 用零手势的临时配置 + 真实按键路径（`rightMouseDown` → `rightMouseDragged` → `rightMouseUp`）
  连续画两笔合成手势：拖动期间两个 shielding-level panel 短暂上屏（layer 2147483628），松手后
  保持、淡出、约 1.05s 后 `orderOut` 归零；第二笔能重新上屏。截图中轨迹正常显示，淡出结束
  后窗口区域无残影。
- 另外验证 `ShowPath = false` 的临时配置：同样的右键拖动全程没有任何 zWGestures 窗口上屏。
- 首帧延迟：仍由原有 8ms 轮询节拍决定（本轮诊断日志里主线程帧间隔偶有 80ms，整笔发布→绘制
  最大 145ms），不是这次撤窗造成的回归；`animationBehavior = .none` 已去掉 AppKit 默认
  入出窗动画这一层额外延迟。
- 2026-12-26：子龙报告已在本机日常使用约 1–2 天，**验收成功**（App Store 购买确认框流程与
  轨迹显示均正常）。按约定仅记录下来，尚未打 tag 发布。

## 用户侧临时规避

- 菜单栏图标 →「**暂停手势引擎**」：`pause()` 会 `overlay.stop()` 隐藏全屏窗；在 App Store 购买/安装完成后点「继续手势引擎」恢复。**不需要退出整个 App。**
- 或者购物期间直接退出 zWGestures，装完再打开。

## 验证标准

- [x] 开启「显示轨迹」且空闲时，`CGWindowListCopyWindowInfo` 里不再有 zWGestures 的全屏 `panel`（或至少不再覆盖 App Store 确认框）
- [x] macOS 27 App Store 任意免费/付费 App 点「获取」后确认框底部正常出现「安装」/购买按钮，能完成安装（2026-12-26 子龙使用约 1–2 天后验收通过）
- [x] 手势轨迹显示无回归：不闪烁、无残影、无明显首帧延迟（合成手势与截图自测；帧间隔仍受原有轮询节拍影响）
- [x] 关闭「显示轨迹」开关真的撤下窗口（状态机单测 + `ShowPath=false` 实机无窗；设置界面点击由子龙验收）

## 备注

- 排查时间：2026-12-22 04:00–05:10 CST。期间为验证曾重启 App Store 及其后台进程、临时杀掉并重新启动 zWGestures；最终 QuickRight 安装成功。
- 相关脚本/输出：`CGWindowListCopyWindowInfo`（Swift 一行脚本）确认窗口 owner/layer/bounds；App Store 确认框的辅助功能树中 `footer` 从空白变为 `AXButton description="安装"` 是关键 A/B 对照。
