# 0.5.0 发版打勾清单（2027-01-01）

> 本版主题：新增**访达右键菜单**（5 项功能 + 设置「访达菜单」页），并带上按键序列录制器
> 支持方向键的修复。上一版清单见 [`RELEASE-CHECKLIST-0.4.0.md`](RELEASE-CHECKLIST-0.4.0.md)。

## 1. 发版前自动化

- [x] `make lint` 通过（主 App 与 `zWGesturesFinder` 扩展一起扫描）
- [x] `make test`：346 项全过
- [x] 版本号：`project.yml` `0.5.0` / build `5`；`site/index.html` `v0.5.0`；
      `xcodegen generate` 后工程已同步（ad-hoc Release 构建包含访达扩展）
- [x] `make dist` 成功：adhoc 签名、arm64、版本 0.5.0、访达扩展已嵌入
      （arm64，无 `get-task-allow`）、两份默认包与译名表完整、无构建者主目录 / 敏感文件
- [x] 产物：`dist/zWGestures-0.5.0-arm64.dmg`、`dist/zWGestures-0.5.0-arm64.zip`、
      固定名 dmg / zip、`SHA256SUMS`
- [x] CHANGELOG 新增 `[0.5.0] - 2027-01-01`；新增 `docs/release-notes/0.5.0.md`
      （未签名 / Gatekeeper / 重新授权辅助功能 / Apple Silicon / 拖进 Applications /
      WGestures 导入 / 语言等必含项齐全）

## 2. 人工验收

- [x] 访达右键 5 项与「访达菜单」设置页：子龙在本机开发构建上实际使用约两天，
      2027-01-01 确认验证成功（详见 [`PLAN-2026-12-26.md`](PLAN-2026-12-26.md) §9.3）；
      随后要求提交并合并到 `main`
- [x] 发版前按 `main` 重新构建验证：子龙确认功能验收后授权“再构建验证一次，如果没问题就可以发版”
- [x] 本机 Release 安装：`/Applications/zWGestures.app` 0.5.0 (5)，访达扩展
      `zWGesturesFinder.appex` 已嵌入，`pluginkit` 显示已启用；
      日志确认「访达扩展已启动 / 已广播访达菜单配置（5 项启用）/ 已更新菜单配置：5 项启用，语言 zh-Hans」
- [x] 0.5.0 按键序列录制方向键的修复包含在本版（`Left` / `Right` / `Down` / `Up` → `0x7B`–`0x7E`）

## 3. 发版步骤

- [x] 提交：`77c99a2 release: 0.5.0 —— 新增访达右键菜单并发布新版本`
- [x] `git push origin main`（`e3dda67..77c99a2`）
- [x] `git tag v0.5.0 && git push origin v0.5.0`
- [x] `gh release create v0.5.0 --title "zWGestures 0.5.0" --notes-file docs/release-notes/0.5.0.md --latest`，
      附五个产物；非草稿、非预发布、Latest
- [x] 核对五个下载地址（`releases/latest/download/...` 与版本化下载地址）均返回 HTTP 200
- [x] 站点部署：备份旧站到 `/root/zwg-site-backup-20270101`，`tar` over SSH 上传，
      远端 `chown root:root` + `chmod 755/644`；线上首页与本地 `site/index.html` sha256 一致，
      4 张素材逐一一致，版本号 `v0.5.0`
- [x] 本机 `/Applications/zWGestures.app` 升级为 0.5.0 (5)（本机证书签名），启动后
      主 App 与访达扩展均正常加载

## 4. 实际结果

| 项目 | 值 |
|---|---|
| 提交 / tag | `77c99a2` / `v0.5.0` |
| Release | <https://github.com/ZilongYang/zWGestures/releases/tag/v0.5.0>（Latest） |
| DMG SHA256 | `b68fbc37317a69670e96ce48f2231f5f52b2913d785a8fd4440463ec9e1ef523` |
| ZIP SHA256 | `eb26775b608e5a6eb733afdd18527c088ce4c72746e41b8a1e7de8014be3e0f9` |
| 站点 | <https://zwg.zlmix.com/> 线上 `v0.5.0`，首页 sha256 `b050942963a2ad834b6acf477dc373e80883ffc0d95cf1f9656735d5e45fc9fb` |
| 本机安装 | `/Applications/zWGestures.app` 0.5.0 (5)，启动后访达扩展已加载并收到 5 项启用配置 |

## 5. 未验证 / 已知限制

- 访达扩展目前只在本机自签名证书构建下实测通过；`make dist` 的 ad-hoc 分发版里扩展能否加载
  尚未验证，发布说明与 README 已如实注明。
- 访达右键菜单需在 设置 ›「访达菜单」中单独启用访达扩展；覆盖 `/Users`、`/Applications`、`/Volumes`。
