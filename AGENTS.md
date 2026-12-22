# ZMeter Project Rules

## 构建后自动启动

- 每次完成本项目的大版本 / Release 构建（例如 `make bundle`、`swift build -c release` 后重新打包，或重大功能/重构收敛阶段）时，**必须主动启动新构建的 ZMeter.app**，不得只停留在构建完成状态。
- 启动步骤：
  1. 先终止正在运行的旧 `ZMeter` 进程（例如 `pkill -x ZMeter || true`），避免菜单栏出现重复图标或仍停留在旧版本进程。
  2. 将 `.build/ZMeter.app` 同步安装到 `/Applications/ZMeter.app`（如 `rm -rf /Applications/ZMeter.app && cp -R .build/ZMeter.app /Applications/ZMeter.app`），保持与登录启动项一致。
  3. 执行 `open /Applications/ZMeter.app` 启动新版，并校验进程已存活（如 `pgrep -fl ZMeter`）。

## 本地发布打包

- 使用以下命令在本地完成发布前测试、打包发布归档并生成 SHA-256 校验文件（与 `.github/workflows/release.yml` 一致）：
  1. `make test`：运行 `swift test` 执行全部单元测试。
  2. `make dist`：基于 `make bundle` 构建 `.build/ZMeter.app` 并通过 `ditto` 打包为 `.build/ZMeter.app.zip`。
  3. `make checksum`：对 `.build/ZMeter.app.zip` 计算 SHA-256 摘要并写入 `.build/SHA256SUMS.txt`。
  4. 校验生成的摘要：`cd .build && shasum -a 256 -c SHA256SUMS.txt`。
- 推送 `v*` 标签触发发布前，确保 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 与标签的基础版本号 `MAJOR.MINOR.PATCH`（去掉前缀 `v` 和预发布后缀）一致，且 `CFBundleVersion` 为非空整数。
- 推送带预发布后缀的 `v*` 标签（例如 `v0.2.0-rc.1`）会自动以 GitHub prerelease（`--prerelease`）形式发布，不会覆盖 Latest release。

## 提交前代码格式与静态检查

- 首次配置本地开发环境时，运行 `make install-hooks` 安装 `.pre-commit-config.yaml` 中的 Git pre-commit 钩子，确保每次提交前自动检查暂存的 `.swift` 文件，以及 `.swiftformat`、`.swiftlint.yml`、`.swiftlint-baseline.json` 变更（分别触发 `scripts/check-swiftlint-baseline-format.sh`、`make format-check` 和 `make lint`）。
- 本地安装的 `swiftformat` 推荐固定为 `0.64.8`（最低需满足 `.swiftformat` 中的 `--minversion 0.64.8` 校验），以与 CI（`.github/workflows/lint.yml`）规则完全一致。
- 提交或发起 Pull Request 前，**必须运行以下与 CI 完全一致的检查命令并全部通过**：
  1. 运行 `make format`（`swiftformat Sources Tests`）按 `.swiftformat` 规则自动格式化 Swift 代码。
  2. 运行 `make format-check`（`swiftformat --lint -- Sources Tests`）确认无未格式化代码。
  3. 运行 `make lint`（`swiftlint lint --strict --baseline .swiftlint-baseline.json`）确认无新增 SwiftLint 违规（包括 force unwrap、行内/行尾分号与超长行等）。
  4. 如修改了 `.swiftlint-baseline.json`，运行 `make lint-baseline-check`（`scripts/check-swiftlint-baseline-format.sh`，依赖 `jq`）校验规范化多行排序格式，并运行 `make lint-baseline-ratchet`（`scripts/check-swiftlint-baseline-ratchet.py`，依赖 `python3`，默认对比 `origin/main` 并回退至 `main`，可通过 `BASE_REF=<git-ref>` 覆盖）确认未触发基线棘轮失败。
- 如因清理既有违规或调整代码行号需要刷新 `.swiftlint-baseline.json`，**必须运行 `make lint-baseline`**（依赖 `jq`）：该命令会重新生成基线并按 `.violation.location.file`、`.violation.location.line`、`.violation.location.character`、`.violation.ruleIdentifier` 以规范化多行 JSON 格式排序输出，避免单行压缩导致的合并冲突与不可审阅 diff。
- **CI 基线棘轮（ratchet）策略**（见 `.github/workflows/lint.yml`，与本地共享 `scripts/check-swiftlint-baseline-format.sh` 和 `scripts/check-swiftlint-baseline-ratchet.py`）：
  - `push` 与 `pull_request` 均会通过 `scripts/check-swiftlint-baseline-format.sh` 校验 `.swiftlint-baseline.json` 是否保持规范化多行排序格式。
  - `pull_request` 会通过 `scripts/check-swiftlint-baseline-ratchet.py` 将 PR 的 `.swiftlint-baseline.json` 与目标基线分支对比：禁止总基线违规数增加、禁止 `error` 级别基线违规数增加，且禁止受保护规则（`force_unwrapping`、`deprecated_foreground_color`、`deprecated_url_path_api`、`inline_semicolon`）的基线违规数增加；仅允许持平（如行号偏移）或减少。

## 提交前构建与测试校验

- 提交或发起 Pull Request 前，**必须运行以下与 `.github/workflows/ci.yml` 一致的本地构建与测试命令并全部通过**：
  1. 运行 `make test`（`swift test`）执行全部单元测试。
  2. 运行 `make bundle` 构建 Release 二进制并打包验证 `.build/ZMeter.app`。
  3. 运行 `make build-widget-ci` 通过 XcodeGen 校验 `project.yml` 并在无签名凭据模式下编译验证 `ZMeterWidget.appex`。
