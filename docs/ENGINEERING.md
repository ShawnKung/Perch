# Perch 工程说明

本文记录跨模块架构、数据边界与维护时需要保留的兼容行为。具体样式数值和局部实现以源码及回归用例为准；新增约束应说明原因，避免将单次修复过程累积为永久规则。

## 更新检查

- 自动与手动检查共用 Store 的请求状态和持久化的 `updateLastCheckAt` 时间戳：自动检查仅在距上次尝试满 3 小时时发起，启动、单个 common modes Timer（带 tolerance）及 `NSWorkspace.didWakeNotification` 都只比较本地时间，不轮询；手动检查绕过间隔并在完成后重新计时，成功或失败都记录尝试时间，应用退出时清理 Timer 与唤醒监听。优先从 GitHub Releases API 读取版本和格式化的发布说明。仅在 API 返回 403 且 `X-RateLimit-Remaining: 0` 时，对公开 `releases/latest` 发起 HEAD，从最终跳转的本仓库 HTTPS 地址确认正式版本；确有新版才从公开 Atom 源按完整版本 URL 匹配说明。说明缺失或 Atom 请求失败时仍显示更新入口。设置页只重建说明中允许的排版元素，不加载其中的链接或资源；检测到新版后自动在应用内下载并校验，不自动安装；`UpdateInstaller.download` 通过 `URLSessionDownloadDelegate` 按 1% 节流上报下载进度，Store 的 `updateDownloadProgress` 同时驱动侧栏圆环/百分比与设置页进度条，下载结束或失败立即清空；同一 tag 下载失败后不自动重试，出现新 tag 时重置后再自动下载。侧栏「立即更新」和设置页「立即更新并重启」在安装前检查 `AIController.hasRunningConversation`（活跃主会话、运行中或待授权的 ACP 子会话与并行子任务，不含归档会话、暂停队列和仅连接配置的 Agent）；有执行中的对话时在窗口内显示居中确认弹窗，默认「稍后更新」且 Return/Esc 均保持 ready，确认后才启动替换助手并退出。其他版本检查失败不会误报「当前已是最新版本」。`--update-self-test` 覆盖 API、限流兜底、时间戳频控、定时/唤醒、自动与手动下载进度、同 tag 不自动重试及 AI 执行判断；`--update-ui-self-test` 覆盖说明显示、原生点击、侧栏与设置页下载进度、侧栏样式和确认弹窗的取消/确认分支。

## 网页、标签与窗口

- Service Worker 返回已重定向响应而导致导航失败时，错误页提供「清理站点缓存并重新打开」，由用户点击执行。先提交无 Worker 控制的临时页面，再通过公开 `WKWebsiteDataStore` API 删除相关网站记录的 Service Worker 注册与 Fetch Cache，保留 Cookie、LocalStorage 与 IndexedDB，最后打开发起导航的源站首页重新发起登录，避免重放一次性 OAuth 回调。错误内的 URL 可能是重定向后的响应地址，因此优先用主框架请求确定 Worker 所属网站。WebKit 数据记录可能按可注册域聚合，因此清理边界为其网站记录；不清理其他域的记录。期间的新导航会取消恢复后的跳转；清理仅是恢复尝试，不能保证修复网站自身持续返回的错误响应。

- 侧栏宽度的增量更新同时刷新可见标签和分组按钮的展开进度；不能只刷新组内图标而让按钮等待下一次元数据变化。分组按钮按当前 bounds 重绘，避免图层保留过渡尺寸。`--ui-preview --verify-sidebar-animation --verify-preview` 通过实际侧栏按钮点击、快速反向切换和箭头像素检查，验证无需点击分组即可保持正确位置。

- 标签分组由 Store 的 `tabGroups` 和 `Tab.groupID` 共同管理，组成员在有序标签集合中连续排列；固定标签不归组。`TabListRow` 将集合投影为组标题和可见标签，折叠不销毁页面或改变当前选择。若当前标签属于折叠组，在组标题下方临时显示一行普通标签，切走后消失；这一行不改变顺序、归属或持久化数据，重复点击当前行不展开分组。旧数据缺少 `groupID` 时保持未分组。
- 隐藏与折叠独立：隐藏分组将有序成员保存到 `TabGroup.hiddenTabs`，批量清理网页控制器并移除侧栏行，不写入最近关闭列表；已打开分组仍以 `Store.tabs` 为唯一成员来源，管理页直接投影两种状态。旧数据缺少 `hiddenTabs` 时为已打开分组；空的已打开分组自动移除，隐藏分组跨重启保留。重新打开清空快照并恢复标签，保留名称、颜色和顺序；仅恢复标签地址及应用状态，不恢复 WebKit 页面内存或前进后退栈。解散隐藏组会先恢复标签再移除归属，删除组同时删除快照。
- 加入分组菜单将「新建组」置顶，有已打开组时在其后添加分隔线，只列 `openTabGroups`；折叠组仍属于已打开组。新建颜色在 `Store.createTabGroup` 按 `TabGroupColor.allCases` 轮询，`nextTabGroupColor` 以原始颜色名保存在应用 UserDefaults 中；状态缺失、类型错误或未知颜色从默认蓝色恢复，创建失败不推进轮询，手动改色与隐藏/恢复不改变轮询状态。已保存组的颜色保持原值。
- 分组编辑弹窗的 SwiftUI `onHover` 未可靠更新菜单反馈，单纯移动状态归属也未解决。操作行与颜色按钮共用不参与命中的原生跟踪视图，以 `activeAlways` 跟踪区和弹窗内鼠标坐标更新悬停；本地事件监听只观察事件，视图离窗时清理。跟踪区显式初始化并随布局更新，范围取按钮 `bounds` 与 `visibleRect` 的交集：未裁切的 SwiftUI 托管祖先可能使 `visibleRect` 超出按钮，不能直接使用 `inVisibleRect`。跟踪区生命周期参考 [AppKit 官方说明](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/TrackingAreaObjects/TrackingAreaObjects.html)。`--ui-preview --preview-saved-groups --verify-preview` 验证 NSApp 鼠标事件、实际背景像素、高亮转移、重绘与移出清除及整行点击，不移动系统鼠标。
- 原生拖放只在 Coordinator 中预览顺序和成员关系，接受落点后交给 Store 提交；取消、离开列表和外部结构变化会丢弃预览。标题与组内行接纳标签，左侧留白、组末尾边缘与列表外侧落点移出分组；整组移动保持成员顺序并临时收起。布局使用 200ms ease-in-out，并遵循「减少动态效果」。参考 Chromium 的 `tab_collection_animating_layout_manager.cc`、`tab_drag_handler.cc` 与 `tab_group_view_vertical_layout.cc`（`chrome/browser/ui/views/tabs/common/`）。
- 标签与分组标题共用 `DragPreview.swift` 绘制圆角浮层，背景与内容合成后统一应用 88% 不透明度，原位置留空并实时补位。`--ui-preview --verify-tab-drag --verify-preview` 覆盖真实窗口内的鼠标按下路径、宽窄侧栏、预览行位置、元数据刷新、固定边界、取消与接受落点；系统拖动捕获与落点使用合成夹具，不替代真实鼠标拖动验收。首页 HTML 拖拽使用同样的浮层透明度和留空语义，单独通过 `--verify-home-shortcut-drag` 验证窗口内的实际指针事件。
- 原生鼠标按下时记录行的 UUID，标签选择与组标题动作使用同一点击身份，避免擦除期间动态行高更新使 `clickedRow` 或选中行号指向其他对象；沿用 NSTableView 的原生跟踪与拖放流程，鼠标跟踪结束后清理点击身份。
- 标签与分组擦除共用 `TabWipeAnimation`，通过 [NSAnimation](https://developer.apple.com/documentation/appkit/nsanimation) 的非阻塞主线程进度驱动行高和色线，使用 common run-loop modes，按当前屏幕刷新率采样。反向操作停止旧驱动，从当前实际进度开始；不通过自定义 NSView 属性的隐式 animator 推断显示进度。
- 每个分组的色线由独立原生视图绘制一条连续路径，只在整组首尾圆角，避免逐行圆角的抗锯齿露出底色；展开栏与窄栏均通过实际窗口截图的接缝像素检查。`--ui-preview --preview-groups --verify-preview` 可单独运行分组原生事件与布局回归。
- 分组展开/折叠采用 280ms 擦除，图标与色线共用原生可动画属性的进度。组内行按从上到下的擦除边界更新可见高度，图标和文字保持原尺寸并裁切，不叠加淡入、滑动或压缩；收起期间保留成员，擦除到零后移除。选中项在两个方向均保持完整行高，原顺序不变，前面的行擦除后自然上移，结束时成为标题下的临时标签，不另加重排动画。擦除进度统一控制行高，分组行插入、删除不再叠加 AppKit 行位置动画；检查所有显示行的缓存高度，仅通知实际变化的行，防止普通点击触发布局或非擦除行继承旧高度。滚动仅改变视口偏移，遵循「减少动态效果」。原生 `TabListContainer` 在自己的图层边界裁切标签、色线与滚动视图，防止列表布局过渡的中间帧越界覆盖下方新建按钮。`--ui-preview --verify-group-transition --verify-preview` 覆盖组外及组内首项、中间项、末项选择，验证 16ms 反向切换、选中项完整行高与顺序、中间帧像素及实际图标点击的纵向坐标。
- 窄栏色线以 2pt 宽度绘制在标签列表左侧独立的 3pt 留白中，与选中背景保留 2pt 间隙，独立于组标题按钮，色线从按钮顶部圆角起笔并连续延伸。容器与 SwiftUI 布局在展开和收起状态下均保留相同的左侧空间，避免原生留白立即切换而 SwiftUI 补偿边距渐变造成图标位移；避免把色线画到原生滚动视图外而被裁切。色线位置、起笔高度、组内图标与高亮缩进由 SwiftUI 同一个连续展开进度驱动，随侧栏宽度一起过渡，反向操作沿用当前进度，并遵守减少动态效果。色线随滚动更新、按生命周期清理监听。窄栏组内标签不偏移选中背景，图标、背景和组按钮共用水平中心；窄栏组按钮保持原高度，左右边界与高亮块一致。
- 分组收起时不立即清除显示标签的组归属：图标及选中背景的横向缩进使用「侧栏展开进度 × 分组擦除进度」，由同一进度逐帧更新原生约束，不额外启动横移动画。色线下沿取表格当前可见成员高度，扣除保留选中项中尚未展开的部分，末端保持固定 4pt 留白；更新行高后同步完成原生布局，避免色线先走、图标后走。中间帧回归同时检查真实行高、色线边界和图标/高亮缩进。

- `src/App/main.swift` 管理 Store、窗口与应用生命周期；`src/Browser/TabContents.swift` 管理网页、首页及完整 Chat 的平级原生内容控制器。
- 所有页面使用同一个 NSTabViewController，标签首次选中才创建内容控制器。网页、Chat、有输入或阅读位置的首页保留稳定控制器；连续切换到空白首页时，可复用当前无草稿、输入法组合文本、HTML 搜索焦点、滚动位置及弹窗的首页 hosting tree 与 WebView，避免在擦除期间重建整页。具有 Browser 历史的首页不参与复用。平台负责选择当前页面，后台页面离开窗口和事件响应链，不以透明度、零宽度或隐藏叠层模拟切换。
- `TabContentState` 只向当前页转发 Store 更新，并在即将选中时通知对应后台页读取最新数据；独立 Browser、AI 请求与数据状态继续正常运行。首页和工具栏按显式输入值刷新，地址输入身份绑定所属标签，不绑定全局选择，避免连续新建时重建后台输入框。窗口控件留白变化仍更新所有保留控制器。`--ui-preview --verify-tab-burst --verify-preview` 连续创建 60 个首页，覆盖擦除重叠、输入框身份与草稿、首页滚动保留及最终列表一致性。
- 焦点快照记录实际输入响应者：AppKit 将 `NSTextField` 转交窗口 field editor 的中间状态不覆盖已保存的选区，首页响应者按所属标签校验；恢复到当前 field editor 时不重复切换焦点。首页输入将焦点提示绘制在外层圆角搜索框，避免内部矩形描边。
- 网页标签通过 `NSTabViewItem.initialFirstResponder` 指定内容根视图，避免 AppKit 默认选中第一个地址输入框；根视图在选择时已经属于标签，异步挂载的 WebView 此时可能尚未加入视图树，不能作为初始响应者。首次空白标签仍由 Store 请求地址栏焦点，切回已有标签再恢复用户保留的焦点和选区。下载页新建及复用、显式 ⌘L 全选和选区恢复由下载 UI 专项验证。
- 原生内容根必须接受首响应者，但不作为用户焦点快照保存，避免中转状态覆盖首页输入及选区。Store 的导航入口统一取消地址焦点请求并通知绑定窗口结束编辑，覆盖地址提交与首页打开 Chat；标签切换仍恢复原有输入状态。首页、Chat、历史和下载标签共用首页的符号字号、字重、颜色及缩放配置。
- 切换标签不重建 WKWebView、不回写 DOM 滚动位置。后台网页保留视口，真实窗口尺寸变化只布局当前网页；NSHostingController 不用内容尺寸反推容器大小。
- 完整 Chat 使用 `perch://chat`，允许多个标签；当前会话由 Store.fullChatOwner 持久化，与标签解耦。历史选择、Fork 与新对话更新共享 owner，旧版 chatOwner 标签迁移为内部地址，恢复及重新打开不去重。每个标签保留独立地址栏与导航栈；TabContentsController 只保留一份完整 Chat hosting tree，随选中标签挂载，因此草稿、选区、阅读位置与历史列表状态一致，订阅和 HTML 渲染不会随标签数量增加；离窗跳过 HTML 状态编码，重新挂载时同步最新状态。
- 迁移旧 Chat 标签（含隐藏分组）时，为只有未发送草稿的旧会话建立历史入口；打开未绑定的历史会话时分配新 owner，避免继承当前空白会话的草稿。含新版内部地址的保存分组应使用 0.3.1 或更新版本恢复。
- 标签根容器为原生 NSViewController，地址栏/网页 hosting view 与共享 Chat hosting view 为同级。不要把共享 Chat 放入不同标签的 SwiftUI representable 子树再重挂载：在 macOS 的最小实验中，更换外围 hosting view 会销毁并重建内部 StateObject。原生同级容器保留共同 SwiftUI 祖先，切换后保留原状态对象；布局只在容器具有有效尺寸时更新，避免离窗期间清空 WebKit 视口。
- 网页 AI 侧栏仅打开时挂载；其会话、草稿、请求和阅读位置保留在 AIController。侧栏开关按网页标签记忆，完整 Chat 与侧栏共用会话状态。
- Chat 的运行 owner 独立于视图：切换历史、切换或关闭展示标签、新建对话不会取消旧会话；侧栏以可选 `aiOwner` 记录绑定，旧标签默认使用自身 ID。同一会话再次打开复用运行 owner，不从历史快照覆盖正文或重复启动请求。
- 新建对话共用 `AIController.newChatOwner`：当前输入包含文字、附件或引用时，带入新对话；当前已经是空白会话时保留其 owner。文字、网页/已关闭网页引用及选区引用一起复制，旧会话的历史、草稿和请求保留；不同的既存未发送草稿继续可恢复，不覆盖。没有当前草稿时沿用既有空白草稿复用规则，发送仍需用户确认。数据自检覆盖重启与既存草稿，`--verify-web-selection-ai` 覆盖侧栏新对话按钮的实际点击及原生输入框内容。
- 侧栏历史按网页 URL（忽略查询参数和片段）筛选，路径变化后旧网页对话仍保存在全局历史。菜单的「全部历史对话」打开完整 Chat 和历史列表，沿用当前会话 owner 保留输入；空白草稿不进入历史。数据自检覆盖新建会话与重启后的旧记录及网页筛选边界。
- 导航入口复用 Browser.goBack/goForward，未提交导航及连续历史操作由 pendingHistoryItem 管理；共享导航状态同步在当前历史项及 URL 已到达目标时清理 pendingHistoryItem，覆盖页内导航，旧导航失败不得覆盖新状态。
- WebKit 的 `didFinish` 可能先于 `title` 更新，下载后继续导航也会出现此行为。Browser 观察原生 `title` 属性，在已完成的当前文档上同步标签与既有历史项标题，不新增历史、不用延时或页面脚本补偿。
- 标签地址独立于浏览历史记录保存。Browser 在共享导航状态同步中校验原生 URL、当前历史项与显示地址一致后通知 Store，覆盖 `pushState`、`replaceState`、锚点与页内前进后退；URL 通知可先于历史项更新，因此后续原生导航状态通知也参与同步。不保存临时导航地址或启动时的过渡首页。`make test-navigation` 检查保存值与重启恢复，关闭历史记录不影响标签恢复。
- 主框架交接给 `WKDownload` 后即结束该导航的生命周期，保留已提交页面；GitHub 发布资源等跨域下载会在交接后返回 `WebKitErrorDomain` 102，旧导航的迟到失败不能覆盖原页面。不全局屏蔽错误码；子框架下载不结束主页面导航。下载回归覆盖跨域跳转后主页、网页和内部记录页的地址、历史及无错误状态。
- Option 链接预览与书签预览共用临时 Browser，并接入 Store 的下载管理器。预览内的附件进入同一下载记录，保留预览页面且不新增标签或浏览历史；下载任务由 Store 持有，不依赖预览窗口。
- 下载管理器每秒批量发布一次传输字节，创建、完成和失败仍即时更新。近期列表和完整记录页以整数显示体积，下载中保留正常标题颜色，进度条位于任务下方。总大小未知时显示循环滑块；减少动态效果时改用静态滑块。新下载让工具栏入口高亮两次，每次 0.45 秒并逐渐淡出。
- 两处下载列表共用暂停、继续和取消操作。暂停使用 WebKit 返回的续传数据，继续复用原会话和原临时文件；续传数据只留在本次运行的内存中，不写入下载记录。无法续传时明确标记失败。取消清理临时文件并保留灰色「已取消下载」记录；清空只删除活动任务的记录，已暂停且被移除的任务释放临时文件。
- 近期下载弹层的行与分组菜单复用 `NativeHoverRegion`，以原生跟踪区和窗口内鼠标事件更新悬停，避免弹层内 SwiftUI `onHover` 漏事件；装饰跟踪视图不参与命中，监听按窗口生命周期清理。完整 HTML 下载页使用 DOM 悬停和键盘焦点显示操作。
- 下载使用 `WKNavigationAction.shouldPerformDownload`、不可显示的 MIME 响应及 HTTP `Content-Disposition: attachment` 转交 `WKDownload`，保留 WebKit 会话、Cookie 与原始下载请求。仅检查 MIME 无法覆盖 HTML 等可显示的附件；附件 disposition 按分号前的 token 大小写无关匹配。下载转交后恢复当前主页或网页的地址、标题与导航状态，不追加浏览历史。Store 持有 `DownloadController`，任务不由标签视图管理；记录存于独立 `downloads` 本机配置，不归入浏览历史或导出备份。损坏记录保留原数据，重启后的未完成记录标为中断，不自动重新请求。文件在「下载」目录内的独立隐藏临时路径写入，成功时添加系统 quarantine 元数据并避让同名文件后移动到最终位置，失败清理临时文件。
- 下载按钮紧邻更多菜单，圆环显示最新未完成任务；总大小未知时转圈，遵循减少动态效果。近期原生弹层与完整 HTML 列表共用 DownloadController 及文件操作，删除或清空仅影响记录，后台传输继续。文件不存在时禁用打开与 Finder 操作，列表显示期间刷新文件状态。`perch://downloads` 的 scheme handler 返回本地 HTML，直接显示在原 Browser 的 WKWebView 中；地址栏、后退与持久化恢复共用此路径。前端脚本和消息桥使用隔离 content world，Swift 校验对应 WebView、主框架与内部地址，只接受记录 ID；普通网页没有宿主桥权限，文件名与错误使用 textContent。内部地址校验不扩展外部 URL、书签和 AI 引用的信任范围。`make test-downloads` 使用隔离配置、临时文件与本机 HTTP 服务验证下载、导航及 HTML 按钮实际鼠标事件。
- 网页右键在 `Browser.extendContextMenu` 精确移除 WebKit 的导航项，再统一追加中文导航；其他原生链接、图片和编辑项保留。后退、前进、重新加载使用 `NSMenuItem.identifier`；停止加载没有标识，仅匹配 WebKit 转发动作和 macOS 的 Stop tag 11。依据为 WebKit 的 [菜单构造](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/mac/WebContextMenuProxyMac.mm)、[标识定义](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKMenuItemIdentifiers.mm) 和 [动作枚举](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/platform/ContextMenuItem.h)，系统 WebKit 升级时以实际右键回归复核。`PageExport.swift` 共用系统保存面板与原子写入，在原生 `另存为` 子菜单中提供 `HTML…`（`.html`）与 `Markdown…`（`.md`）。保存面板期间页面切换不改变已捕获快照；`--ui-preview --verify-web-context-menu --verify-preview` 验证实际右键事件、格式子菜单、去重、原生项保留、两个保存面板取消与本地文件回读。
- 页面导出通过 `PageSnapshot` 在隔离 world 读取当前已加载、可见的 DOM，复用 AI 的框架登记、可见性、身份与导航校验，不修改现场 DOM、选区或加载额外网页。HTML 保留 doctype、UTF-8、原页面 baseURI 和样式，展开开放 Shadow DOM（其计算样式内联），可见 iframe 以无脚本权限的 `sandbox="" srcdoc` 嵌入子文档，去除远端框架 src、脚本、事件属性、输入及可编辑内容。外部图片、样式仍可需要联网；不补载未渲染虚拟列表、Canvas 或关闭的 Shadow DOM。导出上限为 500,000 个节点与 16 Mi UTF-16 单位，沿用 128 文档和 16 层框架限制，框架无法读取或超限则失败，不保存缺页文件。Markdown 在未挂载的 template 中展开内嵌框架，再由本地 Turndown 与 GFM 转换，保留标题、列表、引用、代码、链接、图片及表格；无额外脚本或资源请求。合成回归覆盖跨域与嵌套框架、动态正文、选区保留、秘密排除、导出结构及重开文件不请求远端框架。
- 页面引用与导出按 DOM/CSS 渲染判断可见性，不以 `aria-hidden` 判断视觉隐藏；该属性仅控制辅助功能树，KaTeX 等渲染器会用它标记仍然可见的字形层。AI HTML 保留元素层级、类名及内联样式，使分数等依赖定位的内容不会变成空容器；不假定页面提供 LaTeX，不从业务状态或脚本读取公式源码。仍过滤 `hidden`、`display:none`、`visibility:hidden/collapse`、零透明度、表单和可编辑内容。依据：[ARIA 定义](https://w3c.github.io/aria/#aria-hidden)、[MDN 说明](https://developer.mozilla.org/en-US/docs/Web/Accessibility/ARIA/Reference/Attributes/aria-hidden)；合成回归覆盖可见 ARIA 隐藏文本、跨域框架、Shadow DOM 及数学字形/定位，同时检查真正隐藏内容不泄漏。
- Markdown 保存图片到最终 `.md` 文件的同名文件夹，正文使用编码后的相对路径；主文档与 iframe 共用图片收集，按实际 `currentSrc` 保存，同网址重复图片只下载一次。HTTP(S) 图片通过临时 URLSession 下载文件，沿用 WebKit 的 Cookie；data 图片直接解码，blob 图片在原框架读取本地 Blob 后转为 data 图片。取消保存不下载 HTTP(S) 图片。文件先暂存，全部图片下载与转换成功后添加到图片目录并原子写入正文；已有目录中的无关文件保留，失败只回滚本次新文件，不覆盖原 Markdown。页面读取不额外请求框架网址，用户确认 Markdown 保存后会请求所需图片资源。
- 文字选区右键保留原生中文「复制」，移除查询、翻译、系统搜索、带高亮链接、分享、朗读与系统写作入口；通过 NSMenu 的公开配置关闭自动追加的上下文插件。`WebSelectionTracker` 在隔离 world 的各 frame 中仅监听 `contextmenu`，冻结最多 12,000 字的非表单选中文字；导航开始时清理，网页脚本不能调用桥接入口。主网页的「问 AI」通过 Store 激活来源标签、打开侧栏、去重添加网页引用并设置文字引用，保留已有问题及运行请求，等待用户发送；引用使用去除凭据、查询和片段的网页 URL。`AIQuote.page` 为可选网页来源，旧回答引用的 `messageID` 数据保持兼容；文字经 XML 转义后作为独立引用发送，焦点请求只在运行时按会话传递。`--ui-preview --verify-web-selection-ai --verify-preview` 覆盖真实选区右键、菜单结束跟踪、选区变化后的快照、侧栏引用和原生输入焦点。
- AppKit 的 Services 菜单不属于 `NSMenu.items`，关闭上下文插件也不能移除；`PageWebView.validRequestor` 返回 nil，网页不参与系统 Services，防止系统追加此入口。原生复制、粘贴及其他视图的 Services 保持原行为。隔离 WKWebView 实验通过实际菜单截图验证，自动回归检查网页 Services 请求者边界。「问 AI」使用侧栏同款 `sparkles`；macOS 27 的 AppKit 默认可能隐藏菜单图片，需通过公开 `preferredImageVisibility` 指定 `NSMenuItemImageVisibilityVisible`（整数值 1）。`NSMenuItem.showImageIfSupported` 先检查 setter，再经 KVC 设置此公开属性，以支持旧 SDK 编译；缺少 setter 的系统沿用默认图片显示。仅运行时 `#available` 不能让旧 SDK 识别新属性。
- 首页由 `HomePageController` 持有独立的非持久化 WKWebView，加载本地 HTML；中央输入、选区与滚动由同一 DOM 保留，草稿同时按标签同步到 Store，工具栏仍使用原生输入。HTML 建议复用 Store 的异步检索与取消机制，输入法组合态不发布草稿、不接管候选键或提交。内部消息桥使用隔离 content world、弱代理和主框架/文档/标签校验，仅接受动作与书签 ID；原生菜单、编辑器、添加及管理入口复用既有控制器。前端不会执行书签或建议内容中的 HTML。`--home-page-state-self-test` 在隔离配置和窗口中验证空白首页复用后的标签及书签更新、草稿/选区/滚动/DOM 保留与桥接隔离；使用合成 DOM 状态，不替代原生输入及指针回归。
- 新标签页首次提交网址或搜索时，Browser 先通过 WKURLSchemeHandler 建立内部 `perch-home://new-tab/` 历史项，再打开目标网页；后退至该项重新挂载保留的首页 WebView，保留同一 Browser 与前进栈。首页中央和工具栏输入草稿按标签独立保留，重新提交沿用 WebKit 的历史分支行为。内部首页不写入浏览历史、不作为 AI 网页引用，历史栈与草稿仅在本次运行中保留。`tests/HomePageSelfCheck.swift` 覆盖原生 WebKit 文本插入、组合态 Return、建议键盘/鼠标事件、切页焦点和选区、前进后退及 DOM 身份。
- 更多菜单的「回到首页」在当前标签打开 `perch://home`，复用同一个 Browser 历史和已保留的首页内容，地址栏显示该 URL，默认标签标题为「首页」。后退回到来源页，前进重新显示首页。首页书签也在当前标签导航；网页中打开书签仍新建标签。新标签优先继承显式来源，否则继承当前标签的分组并插入其后；批量打开书签同样保持组内连续顺序。
- 首页输入法合成检查通过 `NSTextInputClient` 设置组合文本，使用实际 DOM `compositionstart` / `compositionend` 判断组合态；独立 WKWebView 实验中 `hasMarkedText()` 在 DOM 组合态仍会返回 false，不能据此认定输入被清空。下载悬停检查向原生窗口及 WebKit 的 `NSTrackingArea.owner` 发送窗口内鼠标移动事件，验证进入显示、离开隐藏，不点击建立悬停、不移动系统鼠标；WebKit owner 检查仅覆盖其跟踪处理，应用命中与原生窗口事件另外校验，不代表已验证 AppKit 根据真实系统鼠标自动投递跟踪事件的整条链路。这些合成检查不替代真实输入法候选面板及硬件鼠标验收。
- 首页「全部书签」和工具栏「书签管理」进入 `perch://settings/bookmarks`，分别聚焦全部和个人书签。范围是界面状态，不写入书签或首页排序；浏览历史仍用独立页面。
- 设置分类首屏由内部协议按已保存主题生成颜色，外观临时预览只影响当前页面。所有分类共用内容宽度和边距。书签管理的工具栏和底栏固定，宽窗时目录侧栏与结果独立滚动，窄窗时范围导航移到结果上方。进出目录时恢复该范围的列表位置；目录收展的高度和箭头过渡遵循系统「减少动态效果」。
- 浏览历史由右上角更多菜单或 `perch://history` 打开，复用 Browser 的导航、标签恢复及内部 scheme handler。HTML 按本地日期和时间倒序显示，搜索名称与网址，分批展示；全选覆盖全部搜索结果，删除前确认。记录与开关继续由 Store 持久化，暂停只阻止新增；内部页不进入浏览历史。历史桥在独立 content world 中验证 WebView、主框架、完整内部 URL 和记录 ID，页面内容使用 textContent，不请求外部图标。订阅随导航清理，查询、多选及滚动状态由标签桥在返回时恢复。`make test-history` 使用隔离配置与窗口验证原生输入/点击、过滤删除、开关、状态恢复及跨页面桥接拒绝。
- `perch://settings` 是唯一设置界面。各分类保留独立路径和 WebKit 前进、后退记录，在同一文档内切换。轻量分类用首份设置数据预建界面，需要专属数据的分类首次进入时加载；切换后保留各分类的表单和滚动状态。AI 保留原设置的供应商总览和独立编辑界面；书签与分组保留左侧范围导航，右侧按目录树或分组显示列表。HTML 表单通过独立 content world 写入现有 Store、AIController 和 PasswordVault；变更只接受当前选中 WebView 的主框架及对应分类的动作。已保存的密钥、密码及备份内容不会回传到 DOM；新输入的凭据在提交或离开页面时清除。密码查看/复制先通过系统认证，查看用原生临时窗口。文件选择、系统授权及热键事件捕获保留原生实现。`make test-settings` 覆盖分类导航、设置持久化、书签目录操作、供应商编辑及凭据显示边界。
- 首页入口顺序单独保存在 `homeShortcutOrder`，不改变收藏列表与目录顺序。隐藏入口保留其位置，新入口追加；HTML 指针捕获拖拽使用半透明卡片和实时换位，接受网格内落点后才提交 Store 保存，取消、离开区域或外部结构变化时恢复预览，保存失败回读原顺序。遵循减少动态效果；页面离开窗口清理拖拽和未完成建议。顺序归入 v3 书签备份，旧备份缺省时恢复收藏顺序，损坏数据保留并阻止覆盖。
- 首页拖拽落点按相对于网格的布局偏移计算，不读取受动画 transform 影响的卡片位置；顺序不变时不重新排列或重启动画。连续换位先保留当前显示位置、取消旧动画，再测量新布局并衔接动画。原生指针专项在动画尚未完成时连续移动 1pt 并逐次核对顺序，防止只检查动画结束后的落点而遗漏反复换位。
- HTML 书签管理按目录或分组过滤，支持多选、批量打开、剪贴板、移动、删除和同级排序。拖动只在接受页面内落点时提交；Store 验证目录归属、循环和排序，保持首页顺序独立。浏览器导入仍只读，可打开、预览和复制网址；分组可恢复、隐藏、改名、解散或删除。
- 星标、⌘D 和网页收藏菜单通过同一书签编辑请求打开无箭头的原生浮窗，按按钮的屏幕坐标紧贴下方并右对齐，屏幕边缘自动约束；首页右键编辑复用编辑器并显示网址。名称、网址、目录及首页显示标记一起校验、保存；点击完成或在外部关闭时保存，错误保留编辑草稿。新星标书签显式设置 `showOnHome = false`，旧数据缺省值仍视为显示。导入目录保持只读。
- 关闭当前标签按 Chromium 的顺序在当前工作区或独立分组内选择：它打开的标签、同一来源打开的标签、来源标签、同组邻居、其他邻居；同级候选先找下方再找上方。前台新建空白标签临时关联原标签，连续新建时保留这段关联，以支持插在当前标签下方时逐个关闭；切走后清除。关闭后台标签保持当前选择。标签插入、移除与分组展开收起使用连续行高擦除，关闭行保留到擦除完成；列表高度与加号沿用相同过渡，移动期间暂停悬停切换，静止后按实际指针位置恢复，遵循「减少动态效果」。
- 标签插入、移除动画将同一主队列周期的进度与完成回调合并，只通知实际变化的行高，批量结束时统一清理并重排一次；分组色线与成员布局保留同步更新。擦除生命周期由动画完成回调结束，反向操作以修订号拒绝旧完成回调，不能仅凭某次进度值等于目标就提前释放擦除行。元数据未变化的 SwiftUI 视口更新不重建列表，结构变化时仍核对所有缓存行高，保留选中项与复用行的正确布局。同一标签在移除动画中恢复时沿用当前高度，交错关闭按后续行身份保留相对顺序；`--ui-preview --verify-tab-performance --verify-preview` 可测量隔离多标签更新、新建擦除的逐帧行高与反向收放的主线程间隔。
- 普通标签擦除只更新行高和轨道位置；分组展开及侧栏宽度变化才逐帧更新分组装饰。首页把缓存中的 PNG 缩略图直接交给 WebKit，避免在标签布局期间反复解码和转码；图标加载失败时显示默认图标。`--ui-preview --verify-internal-tab-performance --verify-preview` 使用带图标的合成书签测量首次打开首页、下载和历史时的主线程间隔与中间行高，区分页面创建耗时与擦除期间的停顿。
- 窗口中新建下载或历史标签时，先提交标签和选择，内容容器暂时显示内部地址。原生侧栏完成行高插入后通知 Store 创建和加载 WKWebView；减少动态效果或没有擦除时，在同一布局更新后启动。关闭待加载标签会清除请求；若用户已切走，则首次返回该页时再加载。现有标签导航不等待动画。
- 中键关闭不等待行擦除结束：命中保留的关闭行时顺延到下一个仍打开的标签，遇到分组标题停止；按下期间只发生补位且指针未移动时保留原目标，重排、拖动、滚动及分组动画仍取消点击。目标有效性直接读取 Store，避免 SwiftUI 尚未重绘时重复关闭同一标签。
- 标签重命名将可选自定义名称与自动标题分开保存。导航和标题通知继续更新自动标题，清空自定义名称即可恢复；标签列表、分组视图、复制标签与从标签加入书签使用用户看到的名称。
- 窗口只由主动操作收起，失焦不隐藏。保留多屏位置、可用区域、快速反向动画及系统减少动态效果。
- 跨屏时位置和宽高均按屏幕 `visibleFrame` 的比例映射；布局同时保存 `windowFrame` 与源屏 `windowScreenBounds`，兼容旧布局与备份。原生跨屏通知使用保留的源屏几何，避免提前覆盖和重复缩放；跟随鼠标时先换算尺寸，再定位。
- 设置可开启「主窗口跟随鼠标显示」，默认关闭；所有唤出入口在鼠标所在屏幕定位并收敛到可用区域，全屏期间不重定位。
- AppKit 为较高 sheet 抬升父窗口后，会在关闭时动画恢复旧坐标；`Panel.setPlacement` 标记 sheet 期间的显式定位，仅在该 sheet 的 `endSheet` 调用期间由公开的 [`constrainFrameRect(_:to:)`](https://developer.apple.com/documentation/appkit/nswindow/constrainframerect(_:to:)) 约束父窗口保持最新 frame，防止动画先回旧屏。没有显式定位的 sheet 保留系统恢复行为；不在动画结束后移动补偿。回归通过实际「完成」点击观察整个关闭过程的窗口移动通知。
- WebKit 的导航与新窗口委托统一携带后台打开标志，⌘点击/中键保持当前标签；`WKNavigationAction.buttonNumber` 实际是位掩码，中键为 `1 << 2`（参见 [WebEventFactory](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/Shared/mac/WebEventFactory.mm)），不同于 `NSEvent.buttonNumber == 2`。Option 预览的「在 Perch 中打开」由预览控制器回调创建标签并关闭预览。
- 使用原生红黄绿及其原有关闭路由，主窗口关闭保留标签。网页和图表预览为独立窗口，⌘W 按 keyWindow 路由。
- Option 与书签临时浏览共用预览窗口控制器。加入父窗口前设置初始透明度，关闭 AppKit 自动窗口动画，由显式透明度过渡统一负责显示与关闭；遵守减少动态效果，关闭期间立即停止接受操作。淡入回归检查窗口服务器的中间透明度，不能只检查结束值。
- 管理页复用同一窗口；侧栏调整、顶栏避让和分隔线命中按实际布局计算，不遮挡窗口按钮、标签或输入控件。

验证入口：`make test-web`、`make test-navigation`、`make test-window`、`make test-ui`。网页回归覆盖原生 RootView、整页和嵌套滚动、视口、输入选区、JS 身份、后台离窗及关闭释放。

## 输入、会话与交互

- 完整 Chat 与网页侧栏共用 `AIChatPageController` 和本地 `internal/chat.html`，保留原生窗口栏、历史列表及系统打开/保存面板。HTML 输入框使用 WebKit 原生文本输入能力；组合输入期间不回写 value、不发布未提交文字、不抢候选词方向键、回车或 Escape。提交后的输入以递增序号同步，过期状态不能覆盖新输入；输入选区按 owner 保存在 AIController，侧栏与完整页共用。
- 默认回车发送、Shift+回车换行，可设置 Command+回车发送；输入法和网页引用候选确认优先。
- 展开与收窄 Tab 共用 `TabTitleHint` 的白色悬停卡片，标题与网址独立布局；网页显示域名及显式端口，内置页面保留内部地址，不显示内存占用。首次延迟 0.6 秒显示；显示后在同一列表内移到其他 Tab 时立即展示新目标，离开单行会隐藏提示并保留连续浏览状态。卡片使用轻量图层阴影及透明窗口留白；阴影由外层容器按卡片轮廓绘制，避免 AppKit 的圆角卡片 backing layer 裁切阴影。首次淡入、退出淡出；完成回调校验动画序号，快速移入新目标不会被旧淡出关闭，遵循减少动态效果。AppKit 的 `NSView.toolTip` 没有公开的单视图延迟接口，因此使用不激活、不接收鼠标事件的原生提示面板，关闭重复的系统 tooltip。提示由 TabTable 持有，离开列表、点击、滚动、拖拽、离窗或父窗口失焦时取消并重置首次延迟，避免更改应用全局 tooltip 时序。
- 发送受理后清空草稿，未受理保留。生成中可加入会话绑定的 FIFO 队列，冻结问题、附件、引用、模型与联网选择；完成后由 AIController 继续，不依赖视图挂载。
- 停止或失败暂停并保留队列；新对话、历史切换及关闭展示标签后，旧会话的队列继续在后台执行。归档、删除及受理历史编辑清理对应队列，不能发送到其他会话。队列只在内存保存，并保留数量和附件预算限制。
- 回到用户消息只进入编辑状态，保留历史及运行中的请求；取消恢复原草稿，只有发送受理才替换该轮及后续消息，保留会话 ID、标题与此前消息 ID。ACP 编辑关闭旧执行上下文并用保留的历史建立新上下文，不新增历史会话。只有明确 Fork 才在受理发送后创建副本，保留原对话。
- 新对话标题只尝试生成一次，失败回退；历史支持多选、归档、恢复及 Fork。永久删除仅作用于已归档记录，活动会话不能重新插入已删除记录。
- 未发送的新会话只保存在草稿与 owner 绑定中，新建、输入和模型选择均不写入历史；发送受理后才进入历史列表。旧版本保存的空会话保留兼容读取，但所有历史投影隐藏空记录。输入框的附件、存储与长度错误共用框体上方的提示区域。
- 模型供应商 UUID 与模型名随会话持久化，每次选择立即保存，不依赖发送。空白新对话另存自身上次选择的模型，后续新建对话使用该选择；已有消息的会话切换模型只更新自身，不改变新对话偏好或供应商配置。新对话偏好随对话存档保存，未选择或供应商/模型失效时使用配置中的默认值。运行请求及队列保留已捕获的配置。完整 Chat 的加号返回尚未发送的新对话草稿，保留草稿自身的模型，网页侧栏按网页标签独立保留草稿；发送后下次加号创建新的草稿。草稿文字、附件、网页和正文引用及空会话偏好随对话存档保存，退出时统一落盘，空草稿不进入历史列表。
- 历史右键支持重命名与置顶，手动名称优先于未完成的自动标题。置顶独立分组显示在 Chat 上方，保留原始会话来源和时间排序，取消后回原组；归档和 Fork 清除置顶状态。名称及置顶持久化，旧存档默认未置顶。
- macOS 27 默认隐藏 NSMenuItem 图像，会话菜单显式设置 preferredImageVisibility 为 visible，重命名使用 pencil 图标；通过检测公开 Objective-C setter 并使用 KVC 设置枚举原值 1，兼容尚未声明该属性的旧 SDK。旧版系统不存在此 setter，继续使用原生默认行为；macOS 27 UI 回归检查实际属性值。
- 阅读位置持久化为消息 ID 与消息内偏移，网页侧栏和完整 Chat 共用。延迟布局按消息锚点校正，不能用固定绝对坐标或强制滚到底部覆盖用户阅读。
- 手动展开搜索来源或思考过程时，先保留折叠标题的视口位置，再按新的布局记录阅读锚点，避免底部跟随将标题顶走；流式响应自动调整思考区仍沿用原有跟随规则。
- WebKit 在尺寸变化时可能先派发滚动事件、后通知 ResizeObserver；记录新位置前核对视口与消息布局尺寸，布局改变时先恢复已有锚点，避免把重排中的临时坐标写回会话。阅读专项覆盖窗口缩放、延迟排版、连续滚轮和重启恢复。
- Chat 使用一个保留的 WKWebView，按消息 ID 更新 DOM；未变化的消息、表格排序、图表视口和展开状态不随草稿或流式状态重建。桥接字典字段顺序不稳定，内容签名先对对象键排序，数组保留原顺序，不能直接以原始 JSON 字段顺序判断变化。阅读位置仍使用消息 ID 与偏移，布局变化按锚点校正；正文、思考和代码的滚动由 WebKit 管理。桥接视图直接订阅 Store 与 AIController，保证设置、历史切换及后台流式内容更新能到达 HTML。
- 思考、搜索、工具和正文状态分别管理。运行中的 phase 不写入历史，不能仅凭累计正文是否为空推断当前状态。
- 历史行从实时会话读取运行状态：生成中右侧常显原生转圈，悬停不替换成归档；空闲时文字占满，悬停才渐显归档并为图标让位。图标位于行高亮内；减少动态效果时静态显示运行标记，动画随视图离窗暂停。
- 澄清工具在完整工具流验证后保存 awaiting_user 结果并结束本轮，答案作为新一轮续聊。后续建议的直接发送和填入草稿使用独立点击区域，不能冒泡触发彼此。

验证入口：`python3 tests/ai-self-check.py build/self-test/Perch.app/Contents/MacOS/Perch --composer-only`；同一服务也提供 `--background-only`、`--streaming-only`、`--experience-only` 及完整 AI 回归。后台专项使用独立 owner 与可控 SSE 阶段，覆盖历史行鼠标选择、跨会话/网页/侧栏切换、关闭重开、FIFO、显式停止、删除和工具后续轮次。

HTML Chat 入口为 `--ai-chat-html-self-test`；使用合成接口时运行 `python3 tests/ai-self-check.py build/self-test/Perch.app/Contents/MacOS/Perch --chat-html-only`。桥仅接受 `perch-chat://conversation/` 的主框架与当前 owner/会话 ID，位于隔离的 `.defaultClient` world；普通页面世界和生成文件的沙箱子框架没有宿主能力。模型内容经 DOMPurify 净化，操作控件只由受信任脚本创建。WebContent 进程终止后从 Swift 状态恢复页面，不重新发送请求。

嵌入式 WebKit 存在原生命中正确但 DOM 悬停不稳定的既有兼容边界；Chat 与独立 Markdown 共用 `AIWebHoverTracker`，在实际窗口命中后同步来源和消息悬浮操作，离窗清理监听。Chat 底部工具栏使用箭头光标；原生悬停根据 DOM 命中恢复箭头，并用事件修订号丢弃过期回复，避免覆盖随后进入文本区的光标。来源目标按 DOM 节点弱引用登记，支持多条消息和多个来源列表；纯悬浮事件不触发会话状态重绘。

## 模型供应商、协议与联网

- 供应商配置使用可编辑且唯一的 Provider ID；钥匙串身份使用不可变 UUID，改名称或 ID 不丢密钥。探测模型需勾选后加入目录，不自动替换已选模型。
- 新建供应商默认自动适配，手动协议及联网覆盖收进高级设置；旧配置缺少自动字段时保留手动行为。`AICapability.swift` 对单个模型按需发送短探测，聊天仅在接口拒绝时尝试其他协议，鉴权、限流、网络错误停止；每次检测总期限 90 秒，可取消，不随打开设置或读取目录批量调用。
- 检测记录绑定供应商 UUID、规范化连接、协议设置、模型真实 ID 与凭据摘要，只有点击确定才落库。连接或凭据变化使证据失效，备份导入清除检测结果。菜单、聊天和队列共用配置解析；请求不因失败自行重复发送。目录中的推理选项也先保留在草稿中，ACP 的能力仍由外部 Agent 管理。
- 接入 OpenAI Chat Completions、OpenAI Responses 和 Anthropic Messages，按对应 SSE、附件、模型列表及工具回放协议实现；不写入私有服务地址、真实 Key 或专用环境变量名。
- 执行边界：`AIChat.swift` 的 AIController 管理 owner、会话、草稿、队列、归档和 requestID；`AIConfiguration.swift`、`AIConversation.swift` 分别维护配置与兼容数据结构。`AIModelRuntime.swift` 接收冻结的 `AITurnInput`，独立执行 HTTP/SSE 与模型工具循环；供应商协议解析在 `AIModelProtocol.swift`。执行器通过 `AIExecutionEvent` 输出消息快照、阶段、Agent binding 或权限，控制器校验会话及 requestID 后应用，视图不拥有请求。
- 外部执行使用 ACP v1 stdio JSON-RPC，与内置模型运行时并存，不把 ACP 当成模型 API 协议。`ACPConnection` 只处理进程、帧、请求关联、超时与退出；`ACPRuntime` 负责能力协商、Agent 会话、prompt、工具/计划/授权事件。参考 [Zed 外部 Agent](https://zed.dev/docs/ai/external-agents)、[ACP v1](https://agentclientprotocol.com/protocol/v1/initialization) 和 [Codex 客户端/执行服务边界](https://developers.openai.com/codex/app-server/)；Codex app-server 本身不等于 ACP。
- `/` 菜单共用搜索和补全：Perch 的界面操作保持本地处理，外部命令取当前 ACP 会话通过 `available_commands_update` 公布的列表，更新时整体替换，不写入存档。选中仅补全草稿；发送时命令原文位于 `session/prompt` 首块，引用和附件另发。同名本地操作通过菜单中的本地入口触发；ACP 会话手输 `/goal` 交给 Agent，既有 Perch 目标仍通过目标栏管理。
- 每个会话独立 Agent 进程，续轮复用，归档/删除/应用退出时释放。标准输入使用独立写队列，stdout 按换行组帧，stderr 持续排空且不回显；握手和会话操作超时 30 秒，prompt 由取消结束，取消 3 秒后仍不响应则关闭连接。未知客户端方法返回 method-not-found，不宣告 fs、terminal 等能力。授权卡必须携带当前 owner/conversation/permission ID，选项由 Swift 核验；过期或停止时不批准操作。
- ACP binding 保存配置身份、启动配置和 opaque session ID；重启按协商能力 resume/load，历史回放不重复追加。不可恢复时明确报错；分叉和 Agent 历史编辑创建独立上下文并保留原记录，新 Agent 只接收明确标注的可见参考历史。执行器只在空会话选择，已有会话在控制器边界拒绝跨执行器变更，选择模型本身不复制会话。旧版本切换执行器留下的完整副本以相同消息 UUID 和记录内容识别，加载时先备份原存档再合并并重定向 owner；合法分叉具有不同消息 UUID，不受影响。旧模型工具回放格式保持兼容。
- Agent 工作目录由 `provider(for:)` 按 binding、会话可选 `agentDirectory`、供应商默认目录解析；旧存档无需迁移。预连接状态、选项与领取均核对有效启动配置。空对话换目录释放闲置上下文；已有消息时分叉并复制草稿、附件、网页引用和输入选区，草稿回答引用映射到副本消息 ID。原生目录面板回调核对 owner、会话、供应商和当前页面，取消或过期不修改状态；全页与侧栏共用入口。
- 历史列表共享 `AIHistoryList`，按 Agent 身份和标准化工作目录投影二级分组，不扫描文件系统或迁移会话。各叶列表按最近用户输入默认显示 5 条，每次「加载更多」按全局设置追加 10 条、20 条或全部；折叠、各组已加载上限及最近一次手动折叠操作时间由列表协调器持有，操作间隔超过 600 秒恢复默认限制，加载与刷新不续期。行身份区分标题、会话与加载入口。一级标题复用原生吸附，目录标题保持普通行；拖动标题时按原有折叠状态取一屏以内的行生成预览，一级分组顺序随会话存档保存。层级折叠与加载沿用共享逐行高度擦除，按实际子行高度处理嵌套范围，过期溢出行也通过同一高度过渡收拢。擦除进度按视口跨度映射，完整布局模型保留各组状态，表格仅投影已露出的正高度行，避免长列表将可见动效挤到末帧或集中创建近零高度空行。展开时随同一进度最小向下滚动：默认五条列表完整露出「加载更多」，较矮视口优先保证入口可见；已追加会话的列表最多按前五行加第六行的一半高度定位，并受标题下方视口空间限制。已有足够空间时保持原位，减少动态效果时直接完成展开与定位。目录新建以路径匹配草稿，Agent 新建以供应商默认目录匹配；分叉在解除 binding 前保留其工作目录。
- 目录标题以打开／合上的文件夹表示展开状态，保留整行操作与悬停新建入口；`DirectoryIcon` 以同一向量路径生成原生图标与设置书签的 SVG。一级箭头以 AppKit 实际文字绘制的笔画重心对齐，按标题、尺寸和屏幕缩放缓存测量，避免中英文回退字体与字形框的偏差。控制器将目录顺序、置顶和隐藏存入存档可选字段，旧存档保持兼容；同一 Agent 内可拖动排序，置顶目录优先并在各自分区内排序。原生鼠标跟踪区分点击与拖动，拖动不触发展开；协调器临时调整整组行顺序，复用半透明拖动卡片，取消恢复原顺序，成功放置才持久化。原生右键支持置顶、在 Finder 中显示和移除项目；移除只隐藏目录组，不删除会话或磁盘文件，显式选择目录或按目录新建时恢复。拖动保留行身份对应的会话选区和阅读位置，拒绝外部及跨 Agent 放置。
- ACP 展示顺序由 `AIMessage.agentBlocks` 保存：正文与思考只保存一次，块引用 UTF-16 范围、tool ID 或计划状态；连续同类文字合并，工具更新不移动已有块。WebKit 复用稳定节点，引用索引排除思考和工具。旧存档无顺序记录时，将工具显示在回答之前，不补造时间线。
- ACP 工具的 `locations` 与 diff 文件路径保存为可选的 `AIAgentFileLocation`，状态更新省略位置时保留原值；旧工具存档仍可解码。聊天文件链接以普通 Markdown 解析，但渲染时将本地目标改为内部锚点，继续经过 DOMPurify，不放开任意 URI 协议。`AIChatPageController` 校验主框架、会话和助手消息中的目标，再由 `AILocalFileLink` 解析本机绝对路径、文件 URI 或会话 binding 保存的工作目录；唯一匹配的 ACP 文件位置优先解析裸文件名，不扫描磁盘。左键通过 NSWorkspace 打开，右键使用原生菜单打开或在 Finder 中显示；执行菜单动作前重新校验文件存在和可读。远程文件 URI、其他协议、歧义路径和失效文件显示错误，不改变会话或草稿。文件 URI 的行号片段不传给系统默认应用；不实现远程下载、路径映射或任意编辑器行号协议。
- Agent 模型选择使用标准 [Session Config Options](https://agentclientprotocol.com/protocol/session-config-options)：读取 new/resume/load 的 configOptions，接受 config_option_update，在会话空闲时通过 session/set_config_option 设置有序 select 选项（含提供方分组）。启动和启用配置后，控制器在后台为每个 Agent 准备一个会话并读取选项，不创建聊天历史、不发送 prompt；首次使用领取准备好的会话并补充后台准备，已有绑定仍按原会话恢复。停用、删除、配置变化和退出释放未领取会话。连接状态归运行层，菜单只展示转圈、就绪和标红失败，允许重试；管道关闭、超时及协议失败均更新状态。Agent 持有实际选择；未知类型忽略。binding 标记复制历史尚未发送，首次提示词仍携带必要的参考历史。
- 直连推理选项读取标准目录的 reasoning.supported_efforts / default_effort，并兼容 supported_reasoning_levels / reasoning_efforts 等目录字段，保留上游原值与顺序，不添加额外选项或从模型名称推断；官方思考接口按公开文档提供端点能力配置。优先恢复会话的有效选择，其次使用各供应商模型独立记忆的偏好，否则取列表中间偏低档；既有会话不受其他会话后来修改的偏好影响。选择与未发送草稿跨重启保留，排队时冻结，运行时分别发送 reasoning_effort、reasoning.effort、output_config.effort；未公布能力时隐藏选择项。菜单打开、关闭和层级高度采用 Web Animations API，减少动态效果时立即完成。
- `PageSnapshot` 与 `PageFrames` 在浏览器层共用正文、HTML 引用、Agent 视口和页面导出的已加载 DOM 读取。`AIBrowserAccess` 按轮次冻结已引用页面、URL 和编号；另有 `open_page`、`read_page`、`scroll_page` 和 `close_page`，只操作本轮 Agent 在原生置顶分组中打开且仍由它控制的标签。同一轮可并行发起多个网页工具调用，导航类调用并发执行，同时打开的 Agent 网页合计不超过 8 个。选中只查看；显式接管暂停权限并使在途操作失效，交还只恢复本轮权限。轮次结束、失败或取消时释放所有仍登记在该轮的标签，不关闭页面。前台显示与抓取共用同一个 WKWebView：前台容器优先，后台抓取才将页面挂到透明、不接收输入的窗口，使 WebKit 能运行网页动画帧。页面复用 Store 的网站数据存储；不可见内容仍由快照过滤。快照达到等待上限时返回已提取内容和 `timeout`。原生模型和外部 Agent 使用同一网页工具活动事件，在思考时间线上更新状态。支持 HTTP MCP 的 Agent 注册 `ACPBrowserServer`：仅回环监听、随机凭据、校验 Host/Origin、请求大小与生命周期。MCP 地址只能在创建/恢复时注册，监听器随会话保留，权限仅在活动轮次有效；未支持 HTTP MCP 时只提供引用正文快照。外部进程拥有用户账户权限，合作式协议授权不等于操作系统沙箱。
- Agent 配置导入后禁用，不从备份自动执行。模型钥匙串密钥不传给 Agent；Agent 的认证、模型和搜索策略由其原生配置管理。`make test-acp` 使用合成子进程、临时历史、回环 HTTP 和隔离原生点击事件验证协议与权限，无真实账号或浏览数据。
- Responses 使用 instructions/input 及 input_text/input_image，不请求远端存储会话；失败和未完成事件必须报错。工具 ID 和重复完整名称幂等处理，参数增量不能去重，保留旧存档兼容。
- 消息思考字段独立于正文、搜索记录和工具回放；展示限额不能中止回答。原生搜索证据限额只统计搜索内容，不统计普通正文、思考或工具参数。
- 联网能力使用按模型验证的服务端工具或用户手动覆盖，不能根据模型名称、普通文字链接或 HTTP 200 猜测。检测要求完整响应与结构化搜索完成证据，搜索失败不能标成已验证，引用是否返回单独记录；未观测到搜索保持未验证。自动模式只选一个后端，优先已验证的原生搜索，其次已配置的独立服务，失败不静默回退。
- 联网开关与来源选择独立持久化，关闭保留来源，改来源不自动开启。旧 off 值兼容关闭加自动；失效但已选择的路线保持可见。
- standard 原生搜索在 Chat Completions 配置下通过同供应商 Responses 执行，在 Anthropic 配置下使用对应工具；自动模式按该模型已验证的搜索接口执行。保留模型、UUID 和 Key，不写回手动协议；关闭和独立搜索按聊天协议执行。已有明确 deepSeek 值不猜测迁移。
- 供应商的专用原生搜索可能接管网址读取。本轮有可读的网页引用，或用户明确贴出 HTTP(S) 网址且可用 Perch 导航工具时，优先提供本地工具；如果模型还需要查找新来源，可请求在下一轮启用原生搜索。无指定网页的普通搜索仍直接使用所选后端。
- 独立搜索使用独立配置与钥匙串账户，按 DeepSeek HTTP Search 协议发送 query/count/need_content；num 可作 count 的参数别名，两者同时存在必须一致。
- 独立搜索可配置多个供应商，由 `AISearchSettings` 统一保存列表和当前选择，各项密钥独立；编辑不切换当前项，删除当前项后选列表首项。旧单项配置保留 UUID 迁移，备份版本 4 保存完整列表与逐项密钥，兼容版本 1–3。运行和排队请求保留受理时选定的配置。
- 搜索仅由模型工具调用执行，保留响应、参数和调用预算。来源过滤非 HTTP(S) 或含凭据 URL，来源及用量进入历史和导出。
- 提示词采用通用时效性、来源、证据和不确定性规则；提供当前日期与时区，不伪造知识截止日期，不为单个回答案例增加特例。
- 供应商编辑页使用直接密钥输入，不主动执行环境变量导入。旧 keyEnvironment 只兼容读写；AIEnvironment 仅用于明确授权的隔离 CLI 连接检查。
- 设置中的新增模型、搜索供应商和 Agent 由 Swift 消息桥生成临时配置，仅点「确定」才加入配置列表并写入密钥；返回及打开聊天不隐式保存。编辑中的密钥撤销在确定时提交，模型目录探测不持久化未确认的能力变化。独立编辑页共用左侧返回、右侧标题，返回图标与表单文字左边缘对齐。

## 数据、签名与安全边界

- 书签、标签、设置、窗口和浏览历史使用 `dev.perch.menubar` UserDefaults；对话及附件使用 `~/Library/Application Support/Perch/Conversations`。损坏值和文件保留原始内容并阻止覆盖，不重置真实数据。
- 对话索引保存附件 ID 和元数据，内容按 ID 写入同目录下的 `attachments/`；旧索引中的内联附件仍可读取，下一次保存时自动迁移。索引原子提交完成后才清理未引用的附件。手动备份对话时复制整个 `Conversations` 目录。
- 网站密码与 AI Key 分别由 PerchVault 和 PerchAIKeys 管理。AI Key 使用 `dev.perch.menubar.ai` 服务，以 Provider UUID 隔离；密钥不进入 UserDefaults、会话文件、命令参数或日志。用户明确勾选导出密钥时允许写入备份及受限临时目录。
- `~/Library/Application Support/Perch Signing/` 保存稳定本机证书、专用钥匙串与 helper 缓存。不能为修复构建删除它、改用 ad-hoc 签名或重建证书。
- 钥匙串 helper 验证父进程 bundle ID 与签名证书，凭据只通过管道传递。有意修改 helper 时验证升级访问、不同签名拒绝及旧记录迁移；不相关修改不重建缓存。
- 安装脚本在已安装 helper 与新包内容不同的时候停止；比较 CDHash 与签名要求（含证书）而不是原始字节，因为签名内嵌时间会让同一份 helper 在不同构建中字节不同。此类升级需先验证签名和迁移，再安排安装。
- 安装先暂存并验证新包，再替换；退出超时则中止，替换或签名验证失败恢复旧包。临时回滚包成功后清理；源码构建的本机签名不等于 Developer ID 或公证。
- 应用内更新从 GitHub Release 下载固定资产 `Perch-macOS-arm64.zip`，核对 HTTPS 主机、解压后校验 bundle 标识、版本与 `codesign --verify --all-architectures --deep --strict`，并比较 `PerchVault` / `PerchAIKeys` 的 CDHash 与签名要求同已安装版本一致后才允许替换。替换由临时 shell helper 在原进程退出后原子完成，失败恢复旧包并重新打开；发布包与远端安装脚本共用同一套签名与 helper 兼容边界。
- 不自动修改系统信任、钥匙串搜索列表或系统权限，不绕过密码访问认证、macOS 访问控制或 TLS 校验，不自动降低到 HTTP。
- 浏览器导入源库只读，锁定数据库仅在受限临时快照上恢复。保留源隔离和分区 Cookie 跳过行为。
- 设置备份由 `src/App/Backup.swift` 定义版本化 ZIP，v4 按 `BackupScope` 只编码勾选的设置、AI 配置和书签与标签组，兼容 v1 全量、v2 分类及 v3 标签组备份；旧备份没有标签组时不覆盖现有分组。标签组统一导出为隐藏快照，导入校验网址、归属及 ID，生成新的组和标签 ID、清除 AI 会话关联，已有打开页面保留并解除旧分组。新增常规设置只维护原有 Codable 模型，不另列导出字段。布局偏好统一使用 `LayoutPreference` 键，捕获与恢复遍历其全部 case；新增独立配置模型时须接入 SettingsBackup 及 Store 的校验/应用流程。
- ZIP 只允许单个 `perch-backup.json`，限压缩文件 32 MB、正文 16 MB、书签 50,000 个及 64 层，不将归档路径解压到磁盘。先校验和编码，再暂存新密钥、注册快捷键与登录项，失败恢复原快捷键并清理暂存密钥，成功后统一写入所选类别。损坏的本机配置禁止被对应类别的导入导出覆盖。
- AI 密钥默认不导出，勾选后包含已保存的模型和搜索密钥；ZIP 为明文、文件权限 0600，临时目录 0700 且完成后清理。始终不含密码、Cookie、访问历史或会话，标签仅保存分组内的标题与地址及应用元数据。导入配置重新生成凭据 UUID、清除旧账户与环境变量绑定，密钥写入新账户且不覆盖或删除本机已有账户。运行请求保持原配置，备份未含的密钥需重新填写。
- 导入窗口位置由 AppDelegate 立即恢复并适配当前屏幕，全屏或切换期间推迟到退出全屏；等待期间不让窗口移动/缩放通知覆盖导入位置。
- 真实连接检查只在明确授权后使用 `--ai-connectivity-check`，通过通用环境参数传入地址与变量名，使用隔离配置、内存 Key 和合成内容，不写生产配置。

## 网页引用与生成内容

- 网页由输入框 @ 主动引用，发送时提取正文并优先选中文字，排除表单、隐藏内容和秘密。HTML 仅经只读 get_page_html 工具按需获取。
- 正文与 HTML 共用当前 DOM 快照，遍历开放 Shadow DOM，并在原位置合并未隐藏且有布局的已加载 iframe（含跨域与嵌套）。隔离 world 的全 frame 脚本登记 `WKFrameInfo`，父子消息仅关联身份，正文经 WebKit 原生求值返回；不另行加载、调用站点接口或滚动。读取校验文档身份与可见框架树，失效框架标记不完整。总量限制为 128 个登记文档、16 层框架、100,000 个节点、正文 12,000 UTF-16 单位、HTML 2 Mi 单位与 URL 64,000 单位；保留按轮次快照分页。未渲染的虚拟列表、Canvas 文字与关闭的 Shadow DOM 无法提取。
- 框架定位采用公开的 [`WKScriptMessage.frameInfo`](https://developer.apple.com/documentation/webkit/wkscriptmessage/frameinfo) 与 [`callAsyncJavaScript`](https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript(_:arguments:in:in:completionhandler:))；不按 `window.frames` 下标定位，因为开放 Shadow DOM 内 iframe 不在该列表中。登记随 `pagehide/pageshow` 更新，不能在主文档 `pageshow` 时无条件删除先恢复的子框架，事件顺序参考 [WebKit 回归](https://github.com/WebKit/WebKit/blob/main/LayoutTests/fast/events/pageshow-pagehide-expected.txt)。
- 可编辑区按 DOM 的 `isContentEditable` 判断；`contenteditable="false"` 是可读取的只读正文，不能仅凭属性存在就排除。网页引用与右键选区均采用这一语义。
- 发送时在原标签取得一份 DOM 快照；先发送正文，HTML 留在本轮内存里，按调用分页交付。追问可读取仍打开的原文档，按 WebKit 文档令牌辨认，不用同网址的其他标签替代。原文档不可用时需重新引用；编辑旧消息也不自动打开网页。
- 引用地址去除凭据、查询和片段，提取快照按文档身份及完整 URL 校验，读取期间导航需报错。`open_page` 不得重新打开同一引用地址；该工具只用于访问其他网页。
- 原生 Chat 从本地存档派生模型输入。历史按用户轮次保留最近连续的正文和网页引用；附件放不下时保留问答并注明未重发的附件。剩余预算用于按协议回放完整工具链，放不下则使用该回答的可见正文。附件原始数据单独限额，ACP 会话由其执行器管理。
- 模型窗口优先读取当前端点目录，按端点、协议和凭据隔离并短时缓存；缺失时按 HTTPS 端点哈希和精确模型 ID 对照随包目录。动态路由只采信明确的有效上限；不把最大变体窗口当作当前窗口。按协议请求估算 token，为系统提示、当前内容、工具及输出留空间，模型窗口未知时保留 240,000 字节的历史预算。第一轮收到明确上下文超限错误时可缩短历史重试一次；执行工具后的调用不会因此重试。
- 回答选区使用 `AIQuote` 保存消息 ID 与最多 12,000 字的文本快照，归属会话控制器；队列、编辑、取消、保存及导出均携带引用。可引用的可见选区存在时推迟流式 Markdown 替换，清空选区后显示最新正文；隐藏的图表源码选区不阻塞更新。引用经 XML 转义后放入 `quoted_response`，系统指令明确其为参考数据而非指令/已证实事实；三种协议使用同一消息转换。
- 引用提示词设计依据：[OpenAI Prompt engineering](https://platform.openai.com/docs/guides/prompt-engineering) 与 [Anthropic Prompting best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices) 的上下文分隔实践；数据分隔不能保证完全消除提示注入，原有工具权限仍独立校验。
- 独立文本产物通过三协议共用的 create_text_file(name, content) 登记，仅在完整流结束且 ID 和参数有效后处理。不执行源码、不采用模型指定路径。
- 保留文件数量、大小和历史预算，同轮同名更新稳定 ID，后续轮次保留原版本。下载排他创建以避让同名，另存为使用 NSSavePanel。
- 文件版本只关联当前及此前消息，不能泄露后续轮次。表格 CSV 使用 UTF-8 BOM、RFC 引号转义及公式前缀保护，diff 保留计算上限。

## Markdown、图表与资源

- Marked、DOMPurify 和 Mermaid 随应用本地打包，保留第三方许可。Mermaid 按需加载、strict 模式渲染并净化 SVG，未完成或错误图保留源码，旧异步渲染不能覆盖新内容。
- `chat.js` 使用 Marked 扩展兼容 `**中文句子。**后续中文` 的加粗边界，不改 vendor 或预处理代码/转义文本；背景见 [CommonMark 中文标点讨论](https://talk.commonmark.org/t/bold-failure-in-chinese-sentence-because-of-the-usage-of-chinese-punctuation-is-different-from-english/3478)。来源卡片优先匹配搜索元数据，普通 HTTP(S) 链接使用标题/域名回退，按实际行框定位。搜索列表复用同一原生来源弹窗；正文链接、列表按钮和卡片原链接通过显式回调交给 Store.openReferencedPage，网页菜单与预览同样在 Perch 内打开。
- Markdown 网页视图进入窗口时与浏览器网页视图一样开启 acceptsMouseMovedEvents。实机已观察到嵌入 SwiftUI 滚动容器的 WebKit 在正确原生命中、DOM 坐标命中链接时仍不更新 DOM 悬停状态；正文引用因此在现有原生事件监听中通过实际鼠标位置和 DOM 命中判定悬停，不拦截鼠标事件，不依赖 WebKit 私有跟踪区 owner。非嵌入网页保留 DOM 悬停，键盘聚焦共用同一引用状态；移动到同一链接不重置 600 毫秒延迟，离开、拖动选择、重绘及滚动清理预览。来源链接保留行内排版，纵向内边距覆盖文字下沿和虚线下划线附近的命中区域。悬停回归使用完整 Panel、RootHostingView 和 RootView，确认窗口命中正文后通过 NSApp.sendEvent 派发连续 NSEvent，验证停留、切换与离开；不能用直接调用 WebKit 跟踪区 owner 或 JavaScript dispatchEvent 代替应用事件路径。
- 内嵌 WKWebView 不吞掉正文纵向滚轮；图表区域保留 WebKit 缩放，代码和表格保留横向滚动。交互区域按当前可见视口判断，监听按生命周期清理。
- 聊天、独立 Markdown 和展开窗口共用 `tables.js` 的列宽调整：表头分隔线通过 Pointer Events 与指针捕获处理拖动，首次调整冻结各列当前宽度，以 `colgroup` 和固定表格布局只改变目标列；最小列宽 64px，超宽在表格容器中横向滚动。分隔线支持左右键微调，与表头排序分开。`perchRenderMarkdown` 替换正文前保存列宽和横向位置，仅对位置及表头一致的表格恢复，不修改正文或导出数据。消息可选字段 `tableWidths` 按表格位置与表头保存列宽，拖动结束或键盘微调完成后复用对话存档原子写入；旧存档兼容，切换和重启恢复，删除对话一并清理。展开窗口复制原对话、消息和表格身份，切换对话后仍保存回原消息，已删除对话不会被重新创建。
- 图表平移和缩放不改变消息高度，源码切换保留状态；PNG 从完整净化 SVG 导出，不保存平移后的截屏。
- 图表窗口独立于 Markdown 生命周期，关闭移除桥和引用。HTML/SVG 文件预览使用 nonPersistent WebKit 和 sandbox=allow-scripts，不允许 same-origin、网络、文件系统、弹窗、下载或宿主桥。
- 主题通过 PerchTheme 同步原生 UI 与应用自身 Markdown/图表，原生标签显式刷新；不重建网页或聊天、不改变阅读位置和图表状态，不向真实网页注入主题。
- 八套浅色主题共享背景、侧栏、悬停、选中、边界、强调色、正文和辅助文字角色，默认雾蓝；原生 `Style` 与内置页面 CSS 变量读取同一 sRGB 配色表。缺失或已移除的主题字符串回到雾蓝，保留其余设置；错误类型仍走损坏配置保护。设置色样使用强调色，悬停与选中分别使用独立角色，文字在主要背景上保持至少 4.5:1 对比度。参考 [Apple Color](https://developer.apple.com/design/human-interface-guidelines/color)、[Radix 色阶](https://www.radix-ui.com/colors/docs/palette-composition/understanding-the-scale) 与 [Linear 改版](https://linear.app/blog/how-we-redesigned-the-linear-ui)。
- Chat 正文字号由 BrowserSettings 持久化，默认 13 pt，历史标题默认 13 pt；PerchTheme 同步原生文本和 Markdown CSS 变量，其他文字相对正文等比例缩放，行高随文字调整。「AI 聊天」标题固定 13 pt，完整页放在历史侧栏顶部，网页侧栏放在自身顶栏，不随正文字号调整。带来源的历史标题和来源整体垂直居中。更新字号重新排版，不重建内容或清空草稿与选区；图表视口保持独立。
- 会话 Markdown 导出共用 `AIChatPageController.exportMarkdown`：历史列表右键按目标会话 ID 读取正在运行的会话或存档，不切换当前会话；Chat 页通过 WebKit 的原生 `willOpenMenu` 替换 Reload，保留其他原生操作。保存前冻结原文快照，使用所属窗口的保存 sheet；顶部及折叠历史栏不再常驻导出图标。
- Chat 回复和独立 Markdown 视图共用本地 `math.js`：通过 Marked 的 block/inline 扩展在 Markdown 转义前识别 `$…$`、`$$…$$`、`\(...\)`、`\[...\]`，代码块与行内代码沿用 Markdown 语义。既有 HTML 净化后，仅为本轮 tokenizer 生成的随机标记插入 KaTeX MathML；使用 `trust:false`、有限尺寸和宏展开次数，宏仅在单次消息渲染中共享。不开放原始 MathML、HTML、样式或外部资源，使用 WebKit 原生数学排版，无额外字体和网络加载；移除 MathML annotation 防止选区重复包含源码。流式未闭合或无效公式保留原文，公式结构不参加逐字动效，长块公式在自身区域横向滚动。依据：[Marked 扩展](https://marked.js.org/using_pro#extensions)、[KaTeX 输出/安全选项](https://katex.org/docs/options.html)、[MathML 平台支持](https://developer.mozilla.org/en-US/docs/Web/MathML)。思考区保留既有纯文本呈现。
- 原生拖选将每个公式视为一个表达式，从独立公式两侧横向拖过时可完整选中。选区包含公式时，共享复制逻辑在选区副本中替换为带原始定界符的 LaTeX；选中部分公式也保留完整表达式。纯文本和 HTML 剪贴板均保留公式源码及周围文字，普通选区沿用 WebKit 原生复制。源码标记由渲染器在净化后添加，模型 HTML 不能设置；整条消息复制和导出继续使用消息原文。
- 主程序体积优化使用既有编译与符号裁剪方案，并在 LTO 中额外运行一轮 LLVM [MachineOutliner](https://llvm.org/docs/doxygen/MachineOutliner.html) 合并重复机器指令；保留运行时检查、类型元数据及异常展开。`build.sh` 默认生成正式包 `build/Perch.app`；`--self-test` 使用 `-D PERCH_SELF_TEST` 将全部测试源与测试启动分发编入 `build/self-test/Perch.app`，正常启动代码、资源和独立钥匙串组件共用。自检与隔离预览完整保留在开发包，Makefile 自动选择对应包；安装与 CI 发布只使用正式包。条件编译依据 [Swift 官方说明](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/statements/#Conditional-Compilation-Block)。Markdown 资源采用 LZMA 无损压缩并缓存解压结果。每次构建重建包内资源目录，避免旧资源残留。
- 内部页面的 HTML、CSS 和 JavaScript 同样使用 LZMA 无损打包；构建核对每个文件解压后的字节，运行时首次读取后共享解压结果，网页的桥接与内容保持一致。
- ICNS 在 zlib 的标准压缩策略中选择最小 PNG 数据，并验证解压字节及其他 chunks 不变；不能通过删除自检、图标尺寸、语言或图类型缩小体积。

验证入口：`build/self-test/Perch.app/Contents/MacOS/Perch --ai-markdown-self-test`，字号专项为 `--ai-typography-self-test`，文件专项为 Python 服务的 `--files-only`。通过 `open -W` 启动时，必须核对应用自检完成断言和 FAIL，不能把 open 的退出码或焦点超时视为成功。

自动自检及 `--verify-preview` 使用 `SelfCheckApplication` 在应用事件分发入口按事件来源进程过滤桌面鼠标、滚轮和键盘输入，保留夹具通过 `NSApp.sendEvent` 派发的进程内事件及正常窗口生命周期通知。交互预览和正常运行不启用过滤；自检仍需串行运行，并在输入前确认窗口获得焦点，不移动系统鼠标或向系统注入事件。

这些自检在创建 NSApplication 前，通过 UserDefaults 的易失参数域设置 `ApplePersistenceIgnoreState = true`、`NSQuitAlwaysKeepsWindows = false`，隔离 AppKit 窗口恢复。断言失败结束进程后，下一次检查不会被崩溃恢复确认弹窗阻塞；用户的持久化偏好与原有窗口恢复存档不受影响。

原生按钮点击复用 `SelfTests.click`：先派发悬停事件，预排释放事件供 AppKit 同步 tracking 消费，再派发按下事件；释放事件的时间戳晚于按下事件。首页方向键夹具携带平台对应的 `function` 与 `numericPad` 标志。异步网页内容和原生编辑器焦点应等待实际 DOM 或 firstResponder 就绪，再保留原有结果断言。

网页点击先等待目标有实际布局尺寸，再派发悬停和点击，兼容仅悬停显示的操作按钮。设置前进/后退等待 URL 与网页分类一致；目录切换等待 Swift 保存的 scope 回传并应用到网页，再继续操作。图片粘贴前确认 composer 持有网页焦点。不要用延长固定等待或重复执行替代这些就绪条件，也不要通过强制取消菜单后直接执行已关闭菜单的动作来模拟用户选择。

书签编辑专项 `--ui-preview --verify-bookmark-editor --verify-preview` 通过 HTML 卡片几何定位首页按钮，再走原生菜单、编辑及点击事件。若直接运行二进制出现应用失去激活、子窗口提前关闭，可通过 `open -n -W --stdout /tmp/perch-bookmarks.log --stderr /tmp/perch-bookmarks.err build/self-test/Perch.app --args --ui-preview --verify-bookmark-editor --verify-preview` 标准启动；检查日志中两条书签编辑最终 PASS，不以启动器退出码代替断言。阅读位置专项先通过原生点击激活阅读视口，再用滚轮退出底部跟随并建立持久化锚点，避免初始化布局与夹具直接设置 scrollTop 竞争。
