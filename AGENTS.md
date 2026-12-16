# ZMeter Project Rules

## 构建后自动启动

- 每次完成本项目的大版本 / Release 构建（例如 `make bundle`、`swift build -c release` 后重新打包，或重大功能/重构收敛阶段）时，**必须主动启动新构建的 ZMeter.app**，不得只停留在构建完成状态。
- 启动步骤：
  1. 先终止正在运行的旧 `ZMeter` 进程（例如 `pkill -x ZMeter || true`），避免菜单栏出现重复图标或仍停留在旧版本进程。
  2. 将 `.build/ZMeter.app` 同步安装到 `/Applications/ZMeter.app`（如 `rm -rf /Applications/ZMeter.app && cp -R .build/ZMeter.app /Applications/ZMeter.app`），保持与登录启动项一致。
  3. 执行 `open /Applications/ZMeter.app` 启动新版，并校验进程已存活（如 `pgrep -fl ZMeter`）。

## 提交前代码格式与静态检查

- 首次配置本地开发环境时，运行 `make install-hooks` 安装 `.pre-commit-config.yaml` 中的 Git pre-commit 钩子，确保每次提交前自动检查暂存的 `.swift` 文件。
- 提交或发起 Pull Request 前，**必须运行以下与 CI 完全一致的检查命令并全部通过**：
  1. 运行 `make format`（`swiftformat Sources Tests`）按 `.swiftformat` 规则自动格式化 Swift 代码。
  2. 运行 `make format-check`（`swiftformat --lint -- Sources Tests`）确认无未格式化代码。
  3. 运行 `make lint`（`swiftlint lint --strict --baseline .swiftlint-baseline.json`）确认无新增 SwiftLint 违规（包括 force unwrap、行内/行尾分号与超长行等）。
