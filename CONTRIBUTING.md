# 参与贡献

欢迎提交问题和改进。提交前请先阅读 [AGENTS.md](AGENTS.md)，并在 macOS 13 或更新版本上使用 Xcode 或 Apple Command Line Tools 构建。

应用源码按职责放在 `src/App`、`src/Browser` 和 `src/AI`，独立钥匙串组件放在 `src/Helpers`；隔离自检放在 `tests`，工具放在 `scripts`，应用元数据放在 `resources`。新增 Swift 源文件时同步更新根目录 `build.sh` 中对应的编译列表。

运行 `make test` 验证正式包、自检包的编译与签名，以及隔离数据自检；涉及 WebKit、窗口或 UI 的修改还应运行对应的 `make test-web`、`make test-window` 或 `make test-ui`。全部自检和隔离预览在 `build/self-test/Perch.app` 中保留，安装与发布使用不包含测试代码的 `build/Perch.app`。GUI 检查需要可用的桌面会话。请在变更说明中注明运行的检查及无法验证的边界。

请勿提交 API 密钥、个人浏览数据、证书、钥匙串或构建产物。提交贡献即表示你同意以本项目的 MIT 许可证提供你的贡献；第三方材料须保留其原有许可与署名。

仓库内的 PR 运行 `make check`；有新提交时自动取消同一 PR 的旧任务。合并后不会在 `main` 上重复跑，需要验证直接推送的提交时可手动运行 CI。

CI 用 `PERCH_RELEASE_CHECK=1 make check` 跑同一套发布回归。自检包省去完整链接优化，并排除只有桌面专项或隔离预览使用的大段测试代码；正式包和本机桌面专项继续使用各自的正常构建入口。

发布 PR 使用 `release/<版本>` 分支，版本与 `resources/Info.plist` 一致。发布标签会复用该 PR 通过检查后生成的签名包，前提是源码树、版本及校验和匹配，且候选任务晚于上一次正式发布。找不到可用签名包时，标签会完整构建并运行 `make check`。
