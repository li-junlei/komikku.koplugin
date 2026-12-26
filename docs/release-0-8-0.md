# v0.8.0 · Voyage 画质优化、后台预渲染与菜单重构

## 安装

- **Kindle Voyage** 请下载 `komikku-koplugin-0.8.0-voyage-local.zip`。退出 KOReader，备份原插件，将 ZIP 中的 `komikku.koplugin` 文件夹放到 `koreader/plugins/`，再启动 KOReader。此包包含 ARMv7 NEON 原生库，仅供 Voyage 手动安装。
- **通用版** 使用 `komikku-koplugin-0.8.0.zip`，支持插件内检查更新。离线更新时将通用 ZIP 与 `update.json` 放在同一目录。通用版使用 MuPDF 缩放，不含 Voyage 原生库。
- 两个包任选一个。保留 `koreader/komikku/` 和 `koreader/settings/komikku.lua`，沿用现有书架、进度、下载和连接配置。

## 阅读体验

- Voyage 专用包支持 Lanczos 缩小、双三次放大、智能裁白边、线条锐化和 16 级灰阶抖动。可按页调整黑白点，Gamma 默认为 1.00。旧版固定去灰已移除。
- 在「阅读设置 → 阅读性能」选择关闭、一页或两页预渲染。默认串行准备后两页，内存不足时自动减少任务。原图解码也移到此处。
- 阅读时可通过「当前漫画」切换章节、下载和管理收藏。菜单文字与行距按 Voyage 主菜单调整，长标题支持两行。
- 设置分为书库连接、阅读设置、同步设置、数据维护、关于与更新。旧阅读统计清理仅在检测到可确认归属的记录时显示。
