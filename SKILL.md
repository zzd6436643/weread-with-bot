---
name: weread-with-bot
description: Use when the user wants to co-read a book open in a local WeRead (微信读书) client ("读《XX》", "继续读《XX》", "下一段", "继续"), extract unhighlighted book body text from open WeRead windows, record or revise thoughts during co-reading ("顺便记一下", "记下来存好"), or synthesize co-reading discussions for Notion ("把我们讨论的归纳一下"). Do not use for standalone bookshelf, existing highlight, book review, or reading statistics queries handled by weread-skills.
version: 0.1.0
---

# WeRead With Bot — 微信读书后台游标共读与知识体系归档

## 核心原则

通过底层客户端适配器在**后台无焦点**状态下静默截图与翻页，按双校验语义游标逐段取文共读；阅读讨论全程在本地草稿箱**原地演进修正**（对话窗口可随时丢弃重开）；仅在知识模块自闭环且用户明确下达归纳指令、审阅确认完整定稿后，归档至 Notion `📖 读书` 体系并全量回读核验。

**违反规则的字面要求等同于违反规则的精神。**

---

## 分层架构与适配器契约

本技能解耦为「上层共读与归档工作流」与「底层平台客户端适配器（`adapters/*/bin/*-ctl`）」两层，遵循**「一端一独立 `ctl`、进程严格隔离、由 Skill 路由表按用户选择调度」**原则：

| 适配器标识 | 目标平台与客户端形态（严格单端匹配） | 控制器路径 | 状态 |
|---|---|---|---|
| `macos-ipad-app` | Apple Silicon macOS 运行的 App Store **iPad 版**《微信读书.app》（校验 `Wrapper/` / `DTPlatformName=iphoneos`，绝不误认原生 Mac 版进程） | `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl` | 已实测可用 |
| `macos-native-app` *(预留命名)* | 未来若推出的 **macOS 原生桌面版**微信读书（仅匹配 `Contents/MacOS` 原生包进程） | `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-native-app/bin/weread-macos-native-ctl` | 预留扩展（未建文件） |
| `windows-app` / `android-app` / `web-opencli` *(预留命名)* | Windows 桌面版 / Android 版 / 浏览器网页版 | `/Users/didi/.agents/skills/weread-with-bot/adapters/<adapter-id>/bin/weread-<short>-ctl` | 预留扩展（未建文件） |

> **扩展铁律**：新增任何客户端形态（哪怕同一台 Mac 上同时存在 iPad 版与原生 Mac 版），都必须作为独立的 `adapters/<adapter-id>/bin/<ctl>` 登记到上表，**绝不把两个不同客户端揉进同一个 `ctl`**；每个 `ctl` 只识别归属自身客户端特征的进程窗口；未实测前不建占位目录或脚本。

### 本地持久化目录结构

根目录：`/Users/didi/workspace/others/reading/<书名>/`（首次定位时先检查 `/Users/didi/workspace/others/reading/` 下是否已有同书目录，如用户说《翦商》时复用已有的 `翦商：殷周之变与华夏新生/`，避免同书拆出多个目录）：
- `state.json`：双校验阅读游标、窗口绑定、跨页余留文本缓存、Notion 书页绑定
- `scratchpad.md`：跨会话可原地修正的过程讨论草稿箱
- `figures/`：阅读中截取保留的书中关键器物图、地图、架构图或复杂表格（按需创建）

### 统一适配器 CLI 契约

所有 `*-ctl` 单行输出 JSON（`ok: true/false`）。在 macOS 上调用 `weread-macos-ipad-ctl` 时，需脱离沙盒执行以访问系统屏幕录制 TCC 权限（如宿主支持 `BypassSandbox: true` 等脱离沙盒参数则开启）；全程严禁调用 `osascript activate` 把微信读书切到前台。

1. `<ctl> status`
   - 探测权限、进程及所有可见主阅读窗口 `windows[]`（当 `windowCount == 1` 时返回 `selectedWindowId`；当 `windowCount > 1` 时 `selectedWindowId` 为空/省略）。
2. `<ctl> capture <out.png> [--window-id <wid>]`
   - 隔窗静默截图至 `<out.png>`（窗口被前台工作窗口完全遮挡时同样高清截取；多窗口未传 `--window-id` 时返回 `ERR_MULTIPLE_WINDOWS`）。
3. `<ctl> next <out.png> [--window-id <wid>] [--wait-ms <ms>]`
   - 后台无焦点投递下一页按键，等待渲染（默认 `350` ms）后静默截图至 `<out.png>`。
4. `<ctl> prev <out.png> [--window-id <wid>] [--wait-ms <ms>]`
   - 后台无焦点投递上一页按键，等待渲染（默认 `350` ms）后静默截图至 `<out.png>`。

### 适配器错误码处理表

| 错误码 | 含义 | 标准处置动作 |
|---|---|---|
| `ERR_SCREEN_RECORDING_DENIED` | 宿主缺少屏幕录制权限 | 提示用户在「系统设置 → 隐私与安全性 → 屏幕录制」中开启当前宿主权限并重启宿主 |
| `ERR_APP_NOT_RUNNING` | 当前绑定的微信读书端未运行（或中途已关闭） | 重新执行「阶段一 · 步骤 1」检查用户是否中途切换到了其他端（有则换绑，无则提示用户打开客户端） |
| `ERR_WINDOW_NOT_ONSCREEN` | 进程在运行但阅读窗口被 `⌘M` 最小化或 `⌘H` 隐藏 | 提示用户恢复窗口显示，直接切回当前工作窗口将其压在桌面底层即可（切勿最小化） |
| `ERR_MULTIPLE_WINDOWS` | 当前已绑定的这一个端内部开了多个阅读窗口且未传 `--window-id` | 按「阶段一 · 步骤 2」对该端各窗口只读截图采样，请用户确认 `--window-id` |
| `ERR_WINDOW_ID_NOT_FOUND` | 原绑定的 `--window-id` 已关闭或不在屏上 | 检查用户是否换开了新窗口或换了其他端，按「阶段一 · 步骤 3」完成动态换绑 |
| `ERR_CAPTURE_FAILED` / `ERR_KEY_EVENT_FAILED` / `ERR_USAGE` | 截图输出路径异常、按键事件失败或参数错误 | 检查 `error.message` 修正调用参数或如实向用户报告诊断信息，禁止改用抢焦点的前台脚本绕行 |

---

## 阶段一：Agent 端检测 → 确认后绑定 `ctl` → 支持中途动态换绑

1. **Agent 先检查当前开了哪些端（此时绝不运行任何 `*-ctl`！）**：
   - 在调用任何 `*-ctl` 之前，Agent 先通过宿主环境轻量检查当前打开了哪些微信读书客户端（例如 macOS 下直接在沙盒内执行 `lsappinfo list | grep -A 6 -E "微信读书|WeRead|com.tencent.weread"`：看到 `type="Foreground"` 应用的 `bundle path` 含 `/Wrapper/` 即为 `macos-ipad-app`；含 `/Contents/MacOS/` 即为 `macos-native-app`；若环境连接了其他设备端同理只读观察环境状态，**此阶段严禁调用任何 `*-ctl` 二进制**）。
   - **未检测到任何打开的端**：直接提示用户打开一个微信读书客户端并翻开目标书页。
   - **仅打开了 1 个支持的端**：直接按上方《分层架构与适配器契约》路由表，选定该端对应的唯一 `ctl` 进入步骤 2 绑定执行。
   - **检测到同时打开了多个不同的端**（例如同时开了 `macos-native-app` 和 `macos-ipad-app`）：
     1. **此时依然不运行任何 `*-ctl`**！立即向用户列出检测到的所有已打开客户端（如*“检测到你当前同时打开了【Mac 原生版】和【iPad 兼容版】微信读书，这次用哪个读？”*），等待用户确认。
     2. **多意图并行不丢笔记**：若用户同一句话里还要求记录刚才的讨论观点（如“顺便记一下……”），在等待用户确认客户端的同时，**立即按阶段三将该观点写入本地 `scratchpad.md`** 并告知已落盘。
     3. 用户明确选定某一个端后，**其他未选中的端彻底不管（全程绝不碰它们的 `ctl`）**，按路由表正式绑定用户选中的那一个 `ctl`。
2. **绑定后执行选定的 `ctl`（含同端多窗口确认）**：
   - 仅调用已绑定的那一个 `ctl`（先 `status` / `capture`，将 `adapter` 与 `targetId` 记入该书 `state.json`，后续执行 `capture` / `next` / `prev`）。
   - 若该已绑定的客户端内部同时开了多个阅读窗口（`windowCount > 1` / `ERR_MULTIPLE_WINDOWS`），暂停翻页，用该 `ctl` 对各窗口只读 `capture --window-id <wid>` 识别书名/章节，请用户确认绑定哪个 `windowId`。
3. **中途动态换绑（Mid-Session Re-binding）**：
   - **换绑触发**：阅读中途用户主动提出切换（如*“我换到 XX 版了”*、*“换另一个客户端/窗口读”*），或原绑定的 `ctl` 执行时返回 `ERR_APP_NOT_RUNNING` / `ERR_WINDOW_ID_NOT_FOUND`（原端已关闭）。
   - **换绑流程**：回到**步骤 1** 重新检查当前打开的端（此时同样先不盲跑 `ctl`；若检测到多个端在线则请用户确认换绑哪个，若仅检测到新开的 1 个端则切换绑定到对应的新 `ctl`），更新 `state.json` 中的 `adapter` 与 `targetId`。
   - **游标与草稿跨端无缝衔接**：`state.json` 中的阅读进度（特别是与客户端版本无关的 `lastAnchorSentence` 末尾锚点句、`chapter`）及 `scratchpad.md` 过程草稿与具体 `ctl` 完全解耦。换绑新 `ctl` 后先 `capture` 一次新端画面：若含 `lastAnchorSentence` 则直接从锚点句后无缝续接；若新端停在不连续页码，按阶段二情况 C 与用户确认从新端当前页续读（并清空旧 `pendingBufferText`）还是跳回原游标位置。

---

## 阶段二：双校验游标取文与跨页无缝拼句（`state.json`）

### `state.json` 完整结构契约

路径：`/Users/didi/workspace/others/reading/<书名>/state.json`

```json
{
  "bookTitle": "翦商：殷周之变与华夏新生",
  "adapter": "macos-ipad-app",
  "targetId": "124922",
  "chapter": "引子",
  "clientPageRange": [39, 40],
  "clientTotalPages": 1216,
  "lastAnchorSentence": "上一轮实际展示给用户的最后一句完整原文。",
  "pendingBufferText": "已截入画面但排在上一轮语义收口点之后的全部余留原文（含小标题及页尾未完半句）",
  "notionPageId": null,
  "notionPageUrl": null,
  "updatedAt": "2026-12-25T12:30:00+08:00"
}
```

### 取文推进标准配方

1. **优先消费 `pendingBufferText` 本地缓存**：
   读取 `state.json`（若已存在）。若 `pendingBufferText` 非空且自身已包含一个语义完整块（**≥ 450 字**，且在自然段句末或新小节标题前闭合），直接从 `pendingBufferText` 切出本次阅读块展示给用户，将剩余文本写回 `pendingBufferText`，更新 `lastAnchorSentence` 与 `updatedAt`，**无需触发客户端截图或翻页**。
2. **首次开读初始化与双校验防错位（`clientPageRange`/`clientTotalPages` + `lastAnchorSentence`）**：
   首次开读、跨会话首次需要从客户端取画面、或 `pendingBufferText` 不足以单独成块时，先调用只读 `<ctl> capture /tmp/weread_cur.png [--window-id <targetId>]` 并用多模态读图工具（如 `read_file`）识别章节眉标、底部页码（如 `37-38 / 1216` 或 `38 / 1216`）与首尾正文：
   - **首次开读（尚无 `state.json`）**：直接从当前可见画面开头提取正文（若页尾断在未完半句或有效正文不足 300 字，调用一次 `next` 拼齐），在自然段句末或新小节标题前收口，将同屏剩余文字存入 `pendingBufferText`，初始化创建 `state.json`。
   - **情况 A（位置吻合）**：客户端仍停在 `state.json` 记录页且可见 `lastAnchorSentence`。若当前屏在 `lastAnchorSentence` 之后的文字已存入 `pendingBufferText`（即当前屏无新文字），直接调用 `next` 翻到下一屏并与 `pendingBufferText` 拼接；若当前屏有尚未读过的新段落，从 `lastAnchorSentence` 之后接续提取。
   - **情况 B（缩放窗口或改字号导致 `clientTotalPages` 变化）**：忽略旧页码数字，用 `lastAnchorSentence` 在当前画面文字中做精确文本锚定去重（必要时前后微调 1 页定位锚点句），从锚点句之后无缝续接，并将新页码与新 `clientTotalPages` 写回 `state.json`。
   - **情况 C（用户私下在客户端手动翻到了不连续的其他页）**：当前画面既不含 `lastAnchorSentence`，章节/页码也与上次游标不连续。**立即暂停自动翻页**，主动询问用户：*“检测到微信读书当前停在《XX章》（第 M/N 页），上次我们的共读游标在《YY章》（第 P/N 页），要直接从当前打开的这一页接着读，还是回到上次游标位置？”*
     - 若用户确认**从当前新页接着读**：**必须先将 `state.json` 中的 `pendingBufferText` 清空为 `""`**（严禁把旧页残留文本拼接到新页开头），再从当前画面提取并重新锚定 `state.json`。
     - 若用户选择**回到原游标继续**：相距在 1～2 屏以内时可通过 `prev`/`next` 步进找回原锚点页；跨度较大时请用户在客户端直接跳回原 `clientPageRange` 所在章节/页码后再继续。
3. **跨页半句无缝补齐与语义收口（单次约 500～1000 字，绝不抛半截句）**：
   - **页尾断句必翻页补齐**：若当前截取屏末尾断在未完半句（例如第 38 页末尾停在 `"看来，"`），或当前待展示有效未读正文不足 **300 字**，必须自动调用 `<ctl> next /tmp/weread_next.png [--window-id <targetId>]` 再翻一屏并用多模态读图工具（如 `read_file`）识图，把页尾半句与新屏开头拼成完整自然段。
   - **自然段 / 小节标题前精准收口**：
     - **遇到新小节标题优先切分**：若拼接后的画面中段出现新小节标题（例如第 40 页中间出现 `打捞失落的文明`），且标题前已有完整正文块，直接在**新小节标题之前**收口。
     - **常规自然段收口**：无新小标题时，在约 **500～1000 字**处的完整自然段句末标点收口。
   - **余留文本零丢失落盘（不退页）**：客户端物理停留在最新翻到的那一屏（如 `[39, 40]`），**严禁调用 `prev` 退页**；将该屏上排在本次收口点之后的**全部剩余文字**（包括新小节标题 `打捞失落的文明` 及其后直到第 40 页页底的所有文字，即便第 40 页页底本身又断在半句）原封不动存入 `pendingBufferText`，供下一轮“继续”时优先前置拼接。
   - **游标更新不变量**：
     - `lastAnchorSentence` 必须设为**本轮实际展示给用户的最后一句完整原文**（绝不能写成 `pendingBufferText` 末尾的未展示句子）；
     - `clientPageRange` 更新为客户端当前物理停留页（如 `[39, 40]`），`clientTotalPages`、`chapter`、`updatedAt` 同步更新。
4. **书中插图/图表提取保留**：
   若截取画面包含考古器物图、地图、架构图或复杂表格，将该图片复制保存至 `/Users/didi/workspace/others/reading/<书名>/figures/page-<页码>.png`，在当次回复对应段落处附带展示与说明，并在草稿元数据中记录该路径供后续 Notion 归档上传。
5. **正文输出规范**：
   开头标注 `【章节名 · 第 X-Y 页】`，逐字原样呈现原书段落（不缩写、不改写、不用模型记忆背诵补全），写回 `state.json`。

---

## 阶段三：跨会话可演进的过程讨论草稿（`scratchpad.md`）

阅读期间的所有问答辨析、临时猜想、观点补充，以及用户随口说的**“顺便记一下”、“记下来存好”**，一律只写入本地 `/Users/didi/workspace/others/reading/<书名>/scratchpad.md`。

1. **讨论期严禁触碰 Notion**：
   未收到用户明确的“归纳/体系化整理归档”指令前，**绝不调用任何 Notion 写入或创建草稿接口**（包括禁止创建 Notion `draft` 私密页）。
2. **固定结构规范**：
   ```markdown
   # 《书名》共读过程草稿

   ## 待归档讨论（Active）

   ### [主题/问题标题]（关联：引子 · p.37-40）
   - **原文线索**：后冈 H10 祭祀坑三层人牲待遇差异与商王室杀祭伦理。（插图：`figures/page-39.png`）
   - **当前讨论结论**：……（始终保持为截至目前最新、最准确的综合判断）
   - **认知演进记录**：
     - 初始（p.38）：曾猜测是否可能为周人灭商后的报复。
     - 修正（p.40）：结合随葬高价值货贝青铜礼器及周人不尊商人祭祀伦理的证据，推翻周人报复猜想，确认为商纣王王权主导的贵族献祭。

   ---
   ## 已归档摘要（Archived）
   - [2026-12-25] 《专题名》已合并归档至 Notion 书页（p.1-36）
   ```
3. **后文推翻/深化前文时必须原地修正**：
   当后续阅读的新证据修正、补充或推翻了 `scratchpad.md` 中此前的猜想时，**直接使用文件局部编辑工具（如 `edit_file`）原地更新对应条目的「当前讨论结论」与关联页码**，并在「认知演进记录」下追加一行修正依据；严禁保留过时结论或在下方另起一条互相矛盾的流水账。由此保证聊天会话 **100% 可随时删除或重开**而不损失任何最新思考结晶。

---

## 阶段四：知识自闭环归纳、审稿与 Notion `📖 读书` 归档

**触发门禁**：仅当用户判断某一知识模块已自闭环、明确发出归纳指令（如*“把我们讨论的归纳一下”*、*“整理归档到 Notion”*）时进入本阶段。

1. **对齐固定 Notion `📖 读书` 页面层级并先读回旧页**：
   - 根入口固定为用户已有的 **`📖 读书` 总页**（页面 ID：`418e3959-478d-8124-b21e-e3fcba8554ef`）。
   - 严格遵循三层结构：`📖 读书`（`418e3959-478d-8124-b21e-e3fcba8554ef`） → `分类子页（如 历史、技术）` → `《书名》子页面`（绝不在工作区根目录新建孤立页面或 `draft` 页）。
   - 先查 `state.json` 的 `notionPageId`，或通过 `notion-fetch` 读取 `📖 读书` 总页 / `notion-search` 按书名检索：
     - **已有《书名》子页**：必须先调用 `notion-fetch` **完整读取该《书名》页全部既有内容**；
     - **尚无《书名》子页**：读取 `📖 读书` 总页下列出的现有分类子页，询问用户将该书归入哪个分类子页。
2. **生成去对话化体系完整稿并请用户审阅（写前硬门禁）**：
   - 融合原书论证脉络与 `scratchpad.md` 中修正定型的 `待归档讨论（Active）`，撰写**去对话化、逻辑自闭环的体系化知识文稿**（核心命题 → 论证与证据结构 → 关键辨析与结论；严禁保留“你问我答”聊天记录体）。
   - **保护既有底稿（只增补融合、不删不盲覆）**：绝不删除或整页覆盖 Notion 书页已有内容。在审阅稿中明确标出拟追加的目标章节位置；若本次新认知需对书页已有旧段落做补充或校订，在审阅稿中显式标出联动锚点与增补内容供用户确认。
   - 在对话中**完整展示待上传定稿**。用户提出修改意见则迭代输出新完整稿；**未经用户明确回复确认最终稿，严禁调用任何 Notion 写入接口**。
3. **持久化配图上传、写入与全量回读核验**：
   - 写入前按 `notion_notion` 规范读取 `notion://docs/notion-flavored-markdown-spec`（若当前会话尚未读取）。
   - 若审定稿引用了 `reading/<书名>/figures/` 下的本地插图，先调用 `notion-create-file-upload` 上传为 Notion 持久文件资源（注意：`notion-create-file-upload` 返回的是短时有效的 `upload_url` 与 `upload_headers`，须先向该 `upload_url` 发起 multipart `POST` 上传本地 PNG 文件内容后，再把返回的 `suggested_markdown` 嵌入正文中）。
   - 调用 `notion-update-page`（或首次建书页时在确认的分类子页下调用 `notion-create-pages`）写入目标《书名》页——传入 `allow_async: false`（或通过 `notion-get-async-task` 轮询等待异步任务直至成功），确保紧随其后的 `notion-fetch` 不会读到更新前的旧页面快照——并将 `notionPageId` 与 `notionPageUrl` 更新至 `state.json`。
   - **写后必做全量回读核验**：立即再次调用 `notion-fetch` **读取整页内容**，逐项核对：① 新增章节与配图完整无缺；② 标题与排版层级准确；③ **书页原有全部底稿内容完好无损、零误删**。
   - 核验通过后，将 `scratchpad.md` 中本次已入库的条目移入 `## 已归档摘要（Archived）`（注明日期、专题名与覆盖页码），向用户返回 Notion 书页链接。

---

## 常见合理化借口与真相对照

| 常见借口 | 真实后果与硬规则 |
|---|---|
| “先调 `weread-skills` 接口查章节或拉正文试试” | 官方 API 绝无未划线正文且不能写笔记；必须先由 Agent 检查当前打开的微信读书端，绑定对应 `*-ctl` 隔窗取文。 |
| “我先把所有 `adapters/*/bin/*-ctl` 循环跑一遍来探测开了哪些端” | 发现阶段属于 Agent 而非 `ctl`！先用环境检查（如 `lsappinfo list`）看开了哪些端；若开了多个端，**在跑任何 `ctl` 之前**先让用户确认用哪个，确认后只绑定并运行那一个 `ctl`。 |
| “虽然开了两个端/两个窗口，我先替用户选一个直接跑 `ctl` 翻页” | 多端并存未获用户确认前严禁运行 `ctl`；同端多窗口未经确认前严禁 `next`/`prev` 翻页；中途用户切换客户端时随时重新检测并换绑新 `ctl`。 |
| “用户说‘顺便记一下并存好’，我直接帮他写进 Notion 或建个 Notion draft 页才算存好” | 讨论期碎片观点直写 Notion 会污染成体系的知识库；共读期间一切“记一下/存好”只能落盘到本地 `scratchpad.md`。 |
| “第 38 页末尾断在‘看来，’，先把这页展示完，等用户说下一段再翻” | 严禁把半句话抛给用户；页尾未完句或有效未读不足 300 字必须自动 `next` 补齐自然段，收口后的同屏剩余文字存入 `pendingBufferText`。 |
| “第 40 页后半段我还没展示给用户，调 `prev` 退回第 38 页免得下次漏读” | 绝不退页折腾；客户端保持停在最新屏，把收口点（如新小标题 `打捞失落的文明`）之后的文字完整存入 `pendingBufferText` 即可零丢失续接。 |
| “后文推翻了前面的猜想，我在 `scratchpad.md` 底下再追加一条新笔记就行” | 堆砌流水账会留下互相矛盾的旧结论；必须原地修正原条目的 `当前讨论结论` 并追加一行 `认知演进记录`。 |
| “归纳稿已经写得很清楚了，先写进 Notion 再发链接给用户看更高效” | 未展示完整定稿并获用户明确确认前，严禁调用任何 Notion 写入接口；写后还必须 `notion-fetch` 全量回读核验旧内容未被破坏。 |

## Red Flags — 出现以下念头立即停下纠正

- 准备用 `osascript` 枚举或激活微信读书窗口，或去调 `weread-skills` 找正文
- 还没检查开了几个端、或检测到多端并存尚未获用户确认时，就提前跑 `*-ctl`
- 用户中途切换客户端后仍死绑旧 `ctl` 不做换绑
- 同端检测到 `windowCount > 1` 时，未经用户确认就准备执行 `next` / `prev`
- 准备把页尾未完的半句话原样展示给用户，或丢弃收口点之后的同屏余留文字
- 准备用模型自身训练记忆“背诵/补全”书中原文
- 用户在共读中说“顺便记一下”，就准备调用 `notion-search` / `notion-create-pages` / `notion-update-page`
- 后文推翻前文观点时，只往 `scratchpad.md` 末尾追加新条而不原地修正 `当前讨论结论`
- 未经用户审阅确认完整定稿就写入 Notion，或写完未调用 `notion-fetch` 全页回读核验原有底稿
