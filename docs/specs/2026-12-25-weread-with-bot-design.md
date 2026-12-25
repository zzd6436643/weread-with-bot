# `weread-with-bot` 共读与体系化知识归档系统设计规格

- **日期**：2026-12-25
- **技能名称**：`weread-with-bot`
- **技能安装路径**：`/Users/didi/.agents/skills/weread-with-bot/`
- **阅读状态与过程草稿工作目录**：`/Users/didi/workspace/others/reading/`

---

## 1. 背景与目标

打造一套**「零扫码阻力 + 客户端后台隐身 + 讨论过程与知识资产分离」**的深度共读工作流：

1. **免扫码随时开读**：直接对接用户本地已登录且登录态长期有效的微信读书客户端，无需打开网页版频繁手机扫码。
2. **客户端不占当前屏幕**：微信读书窗口只需打开并垫在桌面底层（被当前工作窗口遮挡，不最小化），全程后台静默截图与无焦点翻页，不弹窗、不闪屏、不抢输入焦点。
3. **跨会话游标与可演进过程草稿**：用户可自由新建或随时删除聊天会话（单章多会话、多章单会话均由用户掌控）。阅读进度游标与讨论中的阶段性结论落盘在本地；随着阅读推进，后续新认知可随时原地修正此前的讨论草稿，不急于上传。
4. **按“知识自闭环”审稿归档 Notion**：笔记边界以资料的知识自闭环完整度为准，目标是梳理出成体系的知识。仅当用户主动发出归纳指令时，才汇总生成去对话化的体系化知识完整稿，经用户审阅确认后归档至 Notion 现有的 `📖 读书` 页面体系。

---

## 2. 分层架构设计（平台适配器与共读逻辑解耦）

微信读书存在多种平台与客户端形态（Apple Silicon Mac 运行的 iPad 版、Windows 版、Android 版、Web 网页版）。为避免底层控窗细节侵入上层共读与笔记逻辑，系统拆分为**两层架构**：

```
┌──────────────────────────────────────────────────────────────┐
│                 上层：weread-with-bot 核心工作流               │
│  1. 双校验阅读游标与自然段收口 (state.json)                    │
│  2. 可原地修正的过程讨论草稿箱 (scratchpad.md)                 │
│  3. 知识自闭环归纳 → 先审完整稿 → Notion 📖读书 归档与回读核验  │
└──────────────────────────────┬───────────────────────────────┘
                               │ 统一适配器 CLI 契约
                               │ (status / capture / next / prev)
┌──────────────────────────────▼───────────────────────────────┐
│                 底层：客户端平台适配器层 (adapters/)           │
│  - [本次实现] macos-ipad-app : weread-macos-ipad-ctl          │
│  - [预留扩展] android-adb    : 待测（暂不建占位代码）           │
│  - [预留扩展] windows-app    : 待测（暂不建占位代码）           │
│  - [预留备选] web-opencli    : 网页版后台模式（暂不启用）       │
└──────────────────────────────────────────────────────────────┘
```

### 2.1 平台支持矩阵与命名标识

底层控窗工具必须显式携带**平台与客户端形态标识**，不混用通用名：

| 适配器标识 | 目标平台与客户端形态（一端一 `ctl`，进程特征严格隔离） | 可执行工具名 | 当前状态 |
|---|---|---|---|
| `macos-ipad-app` | Apple Silicon macOS 运行的 App Store iPad 版《微信读书.app》（校验 `Wrapper/` / `DTPlatformName=iphoneos`） | `weread-macos-ipad-ctl` | ✅ 已实测验证，本次实现 |
| `macos-native-app` | 未来若推出的 macOS 原生桌面版微信读书（校验 `Contents/MacOS` 原生包） | `weread-macos-native-ctl` | ⏳ 预留命名，未测不建占位 |
| `android-app` | Android 真机 / 模拟器版微信读书 | `weread-android-app-ctl` | ⏳ 预留命名，未测不建占位 |
| `windows-app` | Windows 客户端 / PC 版微信读书 | `weread-windows-app-ctl` | ⏳ 预留命名，未测不建占位 |
| `web-opencli` | Chrome 网页版微信读书（`opencli browser --window background`） | `weread-web-ctl` | ⏳ 备选，因网页登录易过期暂不启用 |

---

## 3. 目录结构

```text
/Users/didi/.agents/skills/weread-with-bot/
├── SKILL.md                                  # 共读主工作流、游标规则、草稿修正与 Notion 归档规范
└── adapters/
    └── macos-ipad-app/
        ├── weread-macos-ipad-ctl.swift       # macOS (iPad 套壳版) 控窗源码
        └── bin/
            └── weread-macos-ipad-ctl         # 本地编译好的 arm64 原生二进制

/Users/didi/workspace/others/reading/
└── <书名>/                                   # 每本书独立状态目录（如 翦商：殷周之变与华夏新生/）
    ├── state.json                            # 阅读游标、锚点句、跨页余留文本缓存、Notion 页面绑定
    ├── scratchpad.md                         # 跨会话可演进的过程讨论草稿箱
    └── figures/                              # 阅读中截取保留的书中关键插图/图表（按需生成）
```

---

## 4. 组件详细规格

### 4.1 客户端自动发现、多开消歧与底层适配器契约

#### 客户端发现、确认后绑定 `ctl` 与中途动态换绑规则
1. **Agent 先检查开了哪些端（此时绝不运行任何 `*-ctl`）**：
   - 开读/续读时，先由 Agent 通过宿主轻量环境检查识别当前打开了哪些微信读书端（如 macOS 上通过 `lsappinfo list` 查看前台应用包路径：含 `/Wrapper/` 为 `macos-ipad-app`，含 `/Contents/MacOS/` 为 `macos-native-app`），此阶段不调用任何 `*-ctl`。
2. **单端直绑 vs. 多端先确认再绑 `ctl`**：
   - 若仅打开了 **1 个**支持的端，Agent 直接按 `SKILL.md` 路由表绑定该端对应的 `ctl` 执行。
   - 若检测到同时打开了 **多个端**（例如同时开了原生 Mac 版与 iPad 兼容版），**在尚未跑任何 `ctl` 之前**，Agent 先向用户询问确认本次读哪一个端；用户确认后才绑定并调用对应的那一个 `ctl`，其余端彻底不管。
3. **中途随时支持动态换绑（Mid-Session Re-binding）**：
   - 阅读中途若用户主动切换到其他端（或原绑定 `ctl` 发现原客户端已关闭），Agent 重新检查当前打开的端（多端则确认，单端则直接切换），换绑到新的 `ctl` 并更新 `state.json` 的 `adapter`（与 `targetId`），利用与端无关的 `lastAnchorSentence` 锚点句在新端无缝续接阅读进度与 `scratchpad.md` 草稿。

#### 统一 CLI 调用契约
任何平台适配器统一实现以下 4 个子命令，单行输出 JSON 以便上层稳定解析，并支持通过 `--window-id <id>`（或其他端对应的 `--target <id>`）定向操作指定实例：

1. `<ctl> status`
   - 检查权限、客户端进程与所有可见主阅读窗口列表 `windows[]`。
   - 成功输出示例：
     `{"ok":true,"adapter":"macos-ipad-app","pid":60942,"windowCount":1,"windows":[{"windowId":124922,"title":"微信读书","bounds":{"x":352,"y":83,"width":1024,"height":800}}]}`
2. `<ctl> capture <output_png_path> [--window-id <wid>]`
   - 不激活窗口、不抢焦点，直接截取目标阅读窗口（未传 `--window-id` 且仅 1 个窗口时自动取唯一窗口；若存在多个窗口且未传 `--window-id`，返回 `ERR_MULTIPLE_WINDOWS` 要求上层消歧后显式指定 `--window-id`）至 `<output_png_path>`。
3. `<ctl> next <output_png_path> [--window-id <wid>] [--wait-ms 350]`
   - 后台无焦点向目标实例触发“下一页”，等待渲染稳定（默认 `350ms`）后自动截取新画面至 `<output_png_path>`。
4. `<ctl> prev <output_png_path> [--window-id <wid>] [--wait-ms 350]`
   - 后台无焦点向目标实例触发“上一页”，等待渲染稳定（默认 `350ms`）后自动截取新画面至 `<output_png_path>`。

#### `weread-macos-ipad-ctl`（macOS / iPad 套壳版）技术实现细节
- **主阅读窗口筛选**：调用 `CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)`，筛选 `kCGWindowOwnerName` 为 `"微信读书"`（或 `"WeRead"`）、`kCGWindowLayer == 0`、`kCGWindowIsOnscreen == true` 且窗口宽高满足 `width >= 500 && height >= 400` 的面积最大窗口（自动过滤 `1920x30`、`1728x33`、`500x500` 等离屏辅助图层）。
- **隔窗静默截图**：调用 `/usr/sbin/screencapture -x -o -l <windowId> <output_png_path>`（静音、去阴影、指定窗口图层，被前台全屏窗口完全遮挡时依然可截取高清画面）。
- **后台无焦点翻页**：使用 `CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: keyCode, keyDown: true/false)` 配合 `.postToPid(pid)` 直接投递给微信读书进程（`next` = `124` 右方向键，`prev` = `123` 左方向键，按下与抬起间隔 `40ms`）。无需 macOS 辅助功能权限，仅需屏幕录制权限，全程零闪屏、零抢焦点。
- **结构化错误码**：
  - `ERR_SCREEN_RECORDING_DENIED`：`CGPreflightScreenCaptureAccess() == false`，提示在「系统设置 → 隐私与安全性 → 屏幕录制」中开启当前宿主权限。
  - `ERR_APP_NOT_RUNNING`：未检测到《微信读书》进程，提示用户打开微信读书 App 并点开要读的书。
  - `ERR_WINDOW_NOT_ONSCREEN`：进程存在但无 `onScreen=true` 的主窗口（窗口被 `⌘M` 最小化或 `⌘H` 隐藏），提示用户恢复窗口并切回当前窗口将其挡在底层即可（不要最小化）。
  - `ERR_MULTIPLE_WINDOWS`：检测到多个主阅读窗口同时在屏幕上且未指定 `--window-id`，返回 `windows[]` 供上层向用户确认具体使用哪个窗口。
  - `ERR_WINDOW_ID_NOT_FOUND`：传入的 `--window-id` 已关闭或不在屏幕上，提示重新探测绑定。

---

### 4.2 双校验阅读游标与语义切片机制（`state.json`）

#### `state.json` 结构
```json
{
  "bookTitle": "翦商：殷周之变与华夏新生",
  "adapter": "macos-ipad-app",
  "targetId": "124922",
  "chapter": "引子",
  "clientPageRange": [37, 38],
  "clientTotalPages": 1216,
  "lastAnchorSentence": "戌嗣子本人应该就在这层，比如那位以手掩面的四十岁男子（3号）。",
  "pendingBufferText": "看来，",
  "notionPageId": "418e3959-478d-81f7-b0c5-fe7b305a9bcf",
  "notionPageUrl": "https://app.notion.com/p/418e3959478d81f7b0c5fe7b305a9bcf",
  "updatedAt": "2026-12-25T12:30:00+08:00"
}
```

#### 游标推进与防断句规则
1. **单次阅读粒度**：每次向用户展示 **1 个语义完整的阅读块**（通常约 **500～1000 字**，优先在小节标题前或自然段结尾收口，绝不把半句话抛给用户）。
2. **跨页半句无缝拼接**：
   - 双栏或单栏页尾常出现未完半句（如第 38 页末尾的 `"看来，"`）。
   - 若当前截取页在页尾断句，或有效未读字数不足（< 300 字），Agent 自动调用 `next` 再翻一屏，将页尾半句与新页开头拼成完整自然段；新页中超出本次语义收口点（例如遇到新小标题 `打捞失落的文明` 之后）的完整段落暂存入 `pendingBufferText`，供用户下次说“继续”时优先消费，避免反复前后翻页。
3. **双校验防错位（页码 + 末尾锚点句）**：
   - 每次跨会话恢复（用户说*“继续读《XXXX》”*）时，先执行一次 `capture` 读取当前画面上的章节眉标、底部页码（如 `37 / 1216`）与首尾句子：
     - **情况 A（位置吻合）**：客户端仍停在上次位置，直接按 `pendingBufferText` + `next` 取出下一段展示。
     - **情况 B（字号/窗口尺寸改变导致总页数变化）**：忽略旧页码数字，用 `lastAnchorSentence` 在当前画面文字中做精确文本锚定去重。
     - **情况 C（用户私下在 App 里手动翻到了其他页）**：检测到画面内容与上次游标不连续，主动告知用户*“检测到微信读书当前停在《XX章》（第 M/N 页），上次我们的共读游标在《YY章》（第 P/N 页），要直接从当前打开的这一页接着读吗？”*，由用户决定。
4. **书中插图/图表保留**：当画面中包含考古器物图、地图、架构图或复杂表格时，将该图保存到 `reading/<书名>/figures/` 并在当次回复中附带展示，同时在元数据中记录路径备后续归档 Notion 使用。

---

### 4.3 跨会话、可演进的过程讨论草稿箱（`scratchpad.md`）

- **职责**：承载阅读过程中的所有问答辨析、质疑、延伸推论。**讨论期间绝不自动写入 Notion**。
- **结构规范**：
  ```markdown
  # 《书名》共读过程草稿

  ## 待归档讨论（Active）

  ### [主题/问题标题]（关联：引子 · p.37-40）
  - **原文线索**：后冈 H10 祭祀坑三层人牲待遇差异与商王室杀祭伦理。
  - **当前讨论结论**：……（始终保持为截至目前最新、最准确的综合认知）
  - **认知演进记录**：
    - 初始（p.38）：曾猜测是否可能为周人灭商后的报复。
    - 修正（p.40）：结合高价值货贝青铜随葬及周人不尊商人祭祀伦理的论据，排除周人所为，确认为商纣王王权主导的贵族献祭。

  ---
  ## 已归档摘要（Archived）
  - [2026-12-25] 《专题名》已合并归档至 Notion 书页（p.1-40）
  ```
- **核心原则**：当后续章节推翻、补充或深化了前文某条观点时，**原地更新该条目的「当前讨论结论」并追加一行演进脉络**，不堆砌互相矛盾的聊天流水账。因此用户可以随时删除或重开对话窗口，完全不丢失思考结晶。

---

### 4.4 知识自闭环归纳与 Notion 归档工作流

1. **人工控制边界**：不绑定单章或单次会话。仅当用户判断某一知识模块已达到自闭环完整度，明确发出指令（如*“把我们讨论的归纳一下”*）时进入本阶段。
2. **对齐现有 Notion `📖 读书` 体系**：
   - 根入口固定为用户已有的 **`📖 读书` 总页**（页面 ID：`418e3959-478d-8124-b21e-e3fcba8554ef`）。
   - 严格遵循该总页既定规则：`📖 读书` → `分类页（如 历史、技术）` → `《书名》子页面`；**先按书名查找，有就追加/融合，没有则询问所属分类后新建；绝不擅自删除或覆盖已有底稿内容**。
3. **先审完整稿，确认后再上传**：
   - **Step 1（读回旧页与融合）**：通过 `notion-fetch` 完整读取目标《书名》页现有内容（若已有书页），结合本阶段阅读脉络与 `scratchpad.md` 中修正定型的待归档讨论，撰写**去对话化、逻辑自洽的体系化知识文稿**。若本次新结论需要对《书名》页已有的旧记录做补充或修正，明确在审阅稿中标出联动位置。
   - **Step 2（用户审稿）**：在对话中完整展示待上传稿（及拟归入的目标页面与章节位置）。用户提修改意见则迭代输出新完整稿；**未经用户明确确认最终稿，绝不调用 Notion 写入接口**。
   - **Step 3（写入、配图持久化与全量回读核验）**：
     - 若审定稿包含需归档的本地截取插图，先调用 `notion-create-file-upload` 上传为 Notion 持久文件块。
     - 调用 `notion-update-page`（或首次建书页时调用 `notion-create-pages`）写入目标《书名》页。
     - 写后必须再次 `notion-fetch` **回读整页**，逐项核对新增章节完整性、排版层级以及原有底稿未被误删或破坏。
     - 核验通过后，将本地 `scratchpad.md` 对应条目移入 `已归档摘要`，向用户返回 Notion 页面链接。

---

## 5. 验证计划

1. **适配器单元测试（`weread-macos-ipad-ctl`）**：
   - 验证 `status`、`capture`、`next`、`prev` 在《微信读书.app》处于后台被遮挡状态下的 JSON 返回格式、图片清晰度、页码前后一致性与零焦点抢占表现；验证窗口最小化时的错误码提示。
2. **游标与草稿流端到端实测**：
   - 基于当前打开的《翦商》真实窗口跑通一次「读取当前页 → 跨页拼句收口 → 写入 `state.json` → 模拟一条讨论与观点修正写入 `scratchpad.md` → 生成自闭环归纳审阅稿」全链路。
