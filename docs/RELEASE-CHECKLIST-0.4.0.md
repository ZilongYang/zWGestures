# 0.4.0 发版打勾清单（2026-12-26）

> 本版主题：修复 macOS 27 App Store 购买确认框被常驻透明叠加窗遮挡；同时带上 0.3.0 之后的
> 12 个本地提交（结构阈值 0.18、叠加层 8ms 轮询、断档容忍、合成按键 2ms 间隔与诊断增强）。
> 上一版清单见 [`RELEASE-CHECKLIST-0.3.0.md`](RELEASE-CHECKLIST-0.3.0.md)。

## 1. 发版前自动化

- [x] `make lint` 通过
- [x] `make test`：320 项全过，连跑三轮
- [x] 版本号：`project.yml` `0.4.0` / build `4`；`site/index.html` `v0.4.0`
- [x] `make dist` 成功：adhoc 签名、arm64、版本 0.4.0、两份默认包与译名表完整、无调试 entitlement / 构建者主目录 / 敏感文件
- [x] 产物：`dist/zWGestures-0.4.0-arm64.dmg`、`dist/zWGestures-0.4.0-arm64.zip`、固定名 dmg/zip、`SHA256SUMS`
- [x] CHANGELOG 新增 `[0.4.0] - 2026-12-26`；新增 `docs/release-notes/0.4.0.md`（七条必含项齐全）

## 2. 人工验收

- [x] 子龙在本机日常使用约 1–2 天：App Store 购买确认框底部「安装」按钮正常出现、安装流程完成，轨迹显示正常（2026-12-26 验收通过）
- [x] 修复构建本地安装检查：空闲时 `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` 无 zWGestures 窗口；合成右键手势期间短暂上屏、松手约 1.05s 后撤下；连续两笔无残影；`ShowPath=false` 全程不上屏

## 3. 发版步骤

- [x] 提交：`d43caed release: 0.4.0 —— 修复 App Store 购买确认框遮挡并发布新版本`
- [x] `git push origin main`（`b442812..d43caed`）
- [x] `git tag v0.4.0 && git push origin v0.4.0`
- [x] `gh release create v0.4.0 --title "zWGestures 0.4.0" --notes-file docs/release-notes/0.4.0.md`，附五个产物；非草稿、非预发布、Latest
- [x] 核对五个下载地址（`releases/latest/download/...`）均返回 HTTP 200
- [x] 站点部署：备份旧站到 `/root/zwg-site-backup-20261226`，`tar` over SSH 上传，远端 `chown root:root` + `chmod 755/644`；线上首页与本地 `site/index.html` sha256 一致，4 张素材逐一一致，版本号 `v0.4.0`
- [x] 本机 `/Applications/zWGestures.app` 升级为 0.4.0 (4)（本机证书签名），启动后空闲窗口数 0

## 4. 实际结果

| 项目 | 值 |
|---|---|
| 提交 / tag | `d43caed` / `v0.4.0` |
| Release | <https://github.com/ZilongYang/zWGestures/releases/tag/v0.4.0>（Latest） |
| DMG SHA256 | `7f7bfb32c27a71a77b4514059285aadfd3b403dff9d05e59bdb67ec7bd4ff254` |
| ZIP SHA256 | `b6872df639514ddd615a0457172f15496e1b7142199686f310343df87b43968c` |
| 站点 | <https://zwg.zlmix.com/> 线上 `v0.4.0`，首页 sha256 `a583b4f2e5430c77bcbe22cc54e50dc2055de9f3752bf8ce0ee38b4be281cdf6` |
| 本机安装 | `/Applications/zWGestures.app` 0.4.0 (4)，Launch 后 `onscreen zWGestures windows: 0` |
