<div align="center">
  <img src="assets/noto-bird.png" alt="Perch" width="120" height="120" />

  # Perch

  **常驻菜单栏的原生 macOS 浏览器，让常用网页与 AI 对话触手可及。**
</div>

<p align="center">
  <a href="https://github.com/ShawnKung/Perch/actions/workflows/ci.yml"><img src="https://github.com/ShawnKung/Perch/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/ShawnKung/Perch/releases/latest"><img src="https://img.shields.io/github/v/release/ShawnKung/Perch?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Apple%20Silicon-555555?logo=apple&logoColor=white" alt="macOS 13+ · Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
</p>

![Perch 首页：搜索框、Chat 入口与常用网站快捷入口](docs/images/homepage.png)

Perch 是一个用 Swift、SwiftUI、AppKit 与 WKWebView 构建的原生菜单栏浏览器。它没有 Electron，也没有外部运行时依赖：按需从菜单栏唤出窗口，把多标签浏览、书签与分组、历史、下载，以及可接入多种模型和外部 Agent 的 AI 对话放进一个轻量应用里。

## 亮点

- **即唤即用**：常驻 macOS 菜单栏，支持全局快捷键唤出、窗口置顶与跟随鼠标显示。
- **完整浏览体验**：多标签、彩色标签组、书签、历史记录、下载管理、导入导出与按域名保存的页面缩放。
- **原生 AI 对话**：接入兼容 OpenAI / Anthropic 协议的模型，支持联网搜索、附件、网页引用、表格、公式、Mermaid 图表与并行子任务。
- **外部 Agent**：通过 ACP v1 连接 Codex、Claude Code、DSH 等 Agent，并让它们复用浏览器登录态读取网页。
- **本地优先**：书签、历史、对话与设置保存在本机，密码与密钥存入 macOS 钥匙串。

## 安装

**环境要求**：macOS 13 或更新版本，Apple Silicon。

### 终端安装（推荐）

在终端执行以下命令即可安装或升级到最新正式版：

```sh
curl -fsSL https://raw.githubusercontent.com/ShawnKung/Perch/main/scripts/install-online.sh | bash
```

脚本会自动下载最新 Release、校验 SHA-256 与代码签名，并原子替换 `/Applications/Perch.app`，完成后启动应用。安装指定版本可追加参数：

```sh
curl -fsSL https://raw.githubusercontent.com/ShawnKung/Perch/main/scripts/install-online.sh | bash -s -- --version v0.4.0
```

### 手动安装

从 [Releases](https://github.com/ShawnKung/Perch/releases) 下载 `Perch-macOS-arm64.zip`，解压后将 `Perch.app` 拖入「应用程序」文件夹。

> [!NOTE]
> 发布包使用固定的自签名证书，未经 Apple 公证。从浏览器手动下载的包首次打开时，可能需要在「系统设置 → 隐私与安全性」中手动允许；使用终端脚本安装不会触发该提示。

### 自动更新

Perch 在后台每 3 小时检查一次 GitHub 最新正式版。发现新版本后在侧栏显示更新入口并自动下载、校验，完成后点击「立即更新」即可替换并重启应用。若此时仍有 AI 对话在运行，会先弹窗确认，默认「稍后更新」以免打断对话。也可以在「设置 → 关于」中手动检查更新。

## 功能

### 浏览

- 多标签页与彩色标签分组：支持命名、折叠、拖入拖出与整体移动；折叠当前分组时，当前标签临时显示在组标题下方。
- 新标签页提交网址或搜索后可后退回到首页并恢复输入；从分组内打开的标签继承来源分组。
- 关闭当前标签优先返回最近使用的标签；连续新建会复用空白首页布局，有草稿或阅读位置的页面会被保留。
- 使用 `⌘+` / `⌘-` 缩放网页与内置页面，按域名记忆，`⌘0` 重置；偏离 100% 时点击地址栏放大镜可查看、调整或重置。
- 网页右键菜单统一为中文导航，「另存为」二级菜单提供 HTML 与 Markdown：包含当前可见 iframe 内容，Markdown 保留正文、链接和表格，图片保存到同名文件夹并使用相对路径。
- 支持从其他浏览器导入书签，保存网站密码，以及链接和书签的临时预览（Option 临时在 Perch 中打开，`⌘` 点击或中键在后台新建标签）。
- 支持打开本地 HTML：`⌘O` 选择文件、把 `.html` / `.htm` 拖入首页、标签栏或应用图标、在地址栏输入本机路径或 `file://` 地址，以及用 Finder「打开方式」打开；同一目录内的相对资源和链接可在当前标签继续浏览。

### 书签、历史与下载

- `⌘D` 或地址栏星标可编辑书签名称、文件夹与「展示在首页」；首页快捷入口支持拖动排序与右键操作。
- 首页「全部书签」可查看个人目录与浏览器导入书签，搜索并打开未展示在首页的书签。
- 历史页 `perch://history` 按日期时间倒序浏览，支持搜索、多选删除、清空以及记录开关；页面内也可从「… → 历史记录」进入。
- 下载文件保存到系统「下载」文件夹。更多菜单显示下载入口与圆环进度，`perch://downloads` 页面支持按文件名搜索和按状态筛选。
- 「设置 → 导入导出」可将设置与布局、AI 配置、书签与标签组导出为 ZIP，并可选包含模型与搜索密钥（默认关闭，ZIP 为明文）；导入时仅替换备份包含的类别。

### AI 对话

- 配置兼容 OpenAI 或 Anthropic 协议的模型供应商：填写 API 地址与密钥后勾选模型，可一键「检测连接与联网」确认实际支持的协议与搜索能力。支持网页引用、图片附件、联网搜索与对话历史。
- 联网搜索支持多个独立搜索供应商；自动模式下菜单直接显示当前使用的搜索来源。
- 每个 Chat 记住最近选择的模型与思考等级，并按接口原值显示选项；「新对话」优先返回已有的未发送草稿。
- 选中网页文字后右键「问 AI」，即可在侧栏引用当前网页与选中文字；网页侧栏的历史菜单列出当前网址关联的对话。
- Chat 支持后台执行：切换会话或关闭展示标签后继续生成，历史项右侧显示运行状态。
- 支持将调研、比较、审阅、整理或起草任务分批并行委派给 1–3 个子任务，展开「并行子任务」查看进度与结果，再由当前对话汇总。
- Markdown 渲染本地完成，支持表格、LaTeX 公式（`$…$`、`$$…$$`、`\(...\)`、`\[...\]`）与 Mermaid 图表。公式未完成或无效时保留原文。
- 表格支持点击表头排序（降序 → 升序 → 恢复原始顺序）、拖动列边界调整列宽，超宽时横向滚动；右键菜单可复制单元格、复制表格、导出 CSV 或展开查看。列宽随对话保存。
- Mermaid 图表支持图片 / 代码切换、拖拽平移、滚轮或双指缩放、工具栏缩放与全屏查看；右键可在独立窗口打开或保存为图片。
- 选中回答后点击「引用到对话」可围绕片段追问，原文以虚线标记并可相互定位；悬停来源链接可查看来源卡片并在 Perch 内打开。
- 对话历史支持置顶、归档、重命名与导出为 Markdown；导出含子 Agent 的对话时生成目录，并在父文件内提供相对链接。Chat 页地址 `perch://chat`，可在多个标签间共享当前会话、草稿与阅读位置。
- 聊天中的本机文件链接左键用系统默认应用打开，右键提供「打开」与「在 Finder 中显示」，支持绝对路径、`file://` 与会话工作目录下的相对路径。

### 外部 Agent

- 在「设置 → AI → 外部 Agent」添加 Agent，可选择 Traex、Codex、Claude Code 或 DSH 模板，也可通过「自定义」接入其他 ACP v1 Agent。Perch 只在选择模板后检测对应 CLI，缺少适配器时安装到本机应用支持目录，不修改全局 CLI。
- 应用启动或保存启用配置后，后台连接 Agent 并读取实际模型和选项；连接失败可重试。新会话可按 Agent 名称选择执行器，已有会话可切换当前执行器的模型与推理等级，工具授权在聊天中确认。
- Agent 可复用 Perch 的网站登录态，在侧栏顶部的「Agent 打开的页面」分组中后台打开、读取、滚动和关闭本轮自己打开的标签。同一轮可并行打开或关闭多个页面，同时打开的 Agent 页面总数上限为 8 个，关闭本批后才释放名额。点开标签可查看，彩虹边框表示 Agent 仍在使用，「接管此页」可暂停 Agent 对该页的操作。
- 支持 HTTP MCP 的 Agent 可读取已引用网页的 HTML，也可使用后台网页工具；其他 Agent 仅收到引用正文快照。Perch 不提供网页点击、输入、文件或终端工具，但外部程序自身权限不受限制。
- Chat 输入栏的文件夹按钮可为当前对话选择独立工作目录；已有消息时切换目录会创建副本，保留原对话与草稿。

### 外观与体验

- 「设置 → 外观」提供八套浅色配色，并可按比例调整 Chat 字号与任务过程默认展开状态。
- 「设置 → 常规 → 窗口」可开启「主窗口跟随鼠标显示」，每次唤出时在鼠标附近打开。
- 设置页地址为 `perch://settings`（`⌘,`），支持分类独立地址（如 `perch://settings/ai`）以及前进、后退，切换分类无需重载页面。
- 界面保留原生输入行为、辅助功能与「减少动态效果」支持。

## 开发

### 从源码构建

需要 macOS 13+、Xcode 或 Apple Command Line Tools，以及 Python 3。

```sh
git clone https://github.com/ShawnKung/Perch.git
cd Perch
make install
```

源码通过 `swiftc` 构建，无需 Xcode 工程或 Swift Package。源码构建使用本机签名，请保留 `~/Library/Application Support/Perch Signing/`，以便后续更新继续访问钥匙串。

### 目录结构

```text
src/
  App/          应用入口、Store、窗口、主界面、设置与管理页
  Browser/      标签、导航、书签、导入、密码与网页预览
  AI/           模型供应商、协议、会话、输入、历史与内容渲染
  Helpers/      独立编译和签名的钥匙串组件
tests/          隔离 Swift 自检与 Python 合成接口服务
scripts/        安装、签名、图标生成与优化工具
resources/      应用元数据（Info.plist）
assets/         图标原图、本地 Markdown 库与第三方许可
.github/        CI 与发布工作流
build.sh        编译、资源打包与签名的唯一入口
Makefile        常用开发命令
```

### 常用命令

| 命令 | 说明 |
| --- | --- |
| `make build` | 构建当前机器架构的 `build/Perch.app` |
| `make test` | 编译、签名校验与隔离数据自检 |
| `make check` | 发布回归：数据、升级、WebKit、AI 和 ACP 协议 |
| `make check-desktop` | 桌面交互回归，需要已解锁的 macOS 桌面 |
| `make test-ai` | AI 合成接口、页面提取与流式聊天回归 |
| `make test-web` | WebKit 合成页面、标签与滚动回归 |
| `make test-ui` | 原生 UI 回归 |
| `make preview` | 打开隔离 UI 预览，可追加 `ARGS` |
| `make install` | 自检后安装到 `/Applications` 并启动 |
| `make help` | 查看全部命令 |

`build.sh` 是编译、资源打包与签名的唯一入口，新增应用 Swift 文件时需同步更新其中的编译列表。正式包为 `build/Perch.app`；`make build-self-test` 将全部 Swift 自检与隔离预览编入 `build/self-test/Perch.app`，测试命令自动使用自检包。GUI 回归需要可用的 macOS 桌面会话，全部检查使用隔离配置与合成数据。

更多协作约定见 [AGENTS.md](AGENTS.md)，贡献说明见 [CONTRIBUTING.md](CONTRIBUTING.md)，架构与数据边界见 [工程说明](docs/ENGINEERING.md)。

### 发布新版本

将准备发布的代码合入 `main` 后，推送 `v主版本.次版本.修订号` 格式的标签，例如：

```sh
git tag v0.1.2 && git push origin v0.1.2
```

CI 从标签读取版本号，在构建和自检通过后自动创建 GitHub Release 并上传 Apple Silicon 包及其 SHA-256 校验文件。标签必须为三段数字，不能包含前导零或预发布后缀；其他标签不会触发发布。请勿移动或重复使用已发布的标签。也可以在 GitHub Actions 手动运行 CI，在 `verify_release_tag` 中填入拟发布的标签来预演构建与签名，预演不会创建标签或 Release。

本地构建的版本与构建号以 `resources/Info.plist` 为准；发布构建的构建号以其中的整数为基数，加上 GitHub Actions 的递增运行编号。发布时 CI 只修改运行器上的副本，不改仓库文件；发布新功能或修复时仍需按工程规范更新该文件的版本和构建号。

## 隐私

书签、设置、浏览历史与下载记录保存在本机；对话与附件保存在本机应用支持目录。网站密码与 AI 密钥保存在 macOS 钥匙串。

使用 AI 功能时，发送的消息与主动选择的内容会传给所选模型供应商，或交给所选外部 Agent 处理。外部 Agent 以当前用户权限运行，Perch 不自动传递保存的模型密钥，认证请在 Agent 自身完成。导入备份中的 Agent 默认禁用，需要在设置中保存启用。

## 许可证

项目代码采用 [MIT 许可证](LICENSE)。第三方资源的许可与署名见 [assets](assets/) 及 [Markdown 资源说明](assets/markdown/ATTRIBUTION.md)。
