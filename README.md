# weread-with-bot

微信读书后台无焦点游标共读、跨会话过程草稿演进与 Notion `📖 读书` 体系化归档技能仓库。

## 当前版本

- 当前版本：`v0.1.0`
- 版本权威来源：根目录 `VERSION`（`0.1.0`），与 `SKILL.md` frontmatter 中的 `version: 0.1.0` 及客户端适配器 `version` / `--version` 输出保持一致。

## 目录结构

- `VERSION`：仓库单一版本号定义文件（`0.1.0`）
- `SKILL.md`：Agent 技能主规范（客户端探测绑定、双校验游标取文、`scratchpad.md` 原地演进草稿与 Notion 审稿归档流程）
- `README.md`：仓库说明、目录布局与同步部署指南
- `adapters/macos-ipad-app/`：Apple Silicon macOS 运行 App Store iPad 版《微信读书.app》的后台适配器
  - `weread-macos-ipad-ctl.swift`：适配器 Swift 源码（进程隔离识别、隔窗静默截图、后台按键翻页、`version` 查询）
  - `bin/weread-macos-ipad-ctl`：编译后的原生可执行文件
  - `test-ctl.sh`：基于 JSON fixture 的离线契约测试脚本
- `docs/specs/`：架构与设计规格文档（`2026-12-25-weread-with-bot-design.md`）
- `docs/plans/`：实施计划文档（`2026-12-25-weread-with-bot.md`）

## 编译与同步到 `~/.agents/skills/weread-with-bot/`

- 重新编译 `macos-ipad-app` 适配器：

```bash
swiftc -O -module-cache-path /tmp/swift-module-cache \
  /Users/didi/workspace/others/weread-with-bot/adapters/macos-ipad-app/weread-macos-ipad-ctl.swift \
  -o /Users/didi/workspace/others/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl
```

- 将技能与适配器同步安装到 `~/.agents/skills/weread-with-bot/`（排除 `.git`、`.superpowers` 与 `docs` 设计过程文档）：

```bash
mkdir -p ~/.agents/skills/weread-with-bot
rsync -av --delete \
  --exclude '.git/' \
  --exclude '.superpowers/' \
  --exclude '.DS_Store' \
  --exclude 'docs/' \
  /Users/didi/workspace/others/weread-with-bot/ \
  ~/.agents/skills/weread-with-bot/
```
