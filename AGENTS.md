# ZMeter Project Rules

## 合回与构建后自动安装重启

- 每次完成本项目的大版本 / Release 构建（例如 `make bundle`、`swift build -c release` 后重新打包，或重大功能/重构收敛阶段），**以及每次将改动或 PR 验收分支合回 `main` 并推送 `lovgeb` 后**，**必须主动完成签名打包、安装并重启新版 `/Applications/ZMeter.app`**，不得只停留在构建或合并完成状态（也不得停下来反问用户是否安装/重启）。
- **签名约束**：安装到 `/Applications/ZMeter.app` 前**必须使用带 Apple 签名的 `make bundle`（默认 `SIGNING_MODE=auto`；或显式 `SIGNING_MODE=signed`）产物**，严禁用 `SIGNING_MODE=adhoc` 产物覆盖 `/Applications/ZMeter.app`，以免剥离 WidgetKit 所需的 App Group entitlements。若本机未检测到有效签名身份，停止覆盖 `/Applications/ZMeter.app` 并如实报告。
- 启动步骤：
  1. 先终止正在运行的旧 `ZMeter` 进程（例如 `pkill -x ZMeter || true`），避免菜单栏出现重复图标或仍停留在旧版本进程。
  2. 将 `.build/ZMeter.app` 同步安装到 `/Applications/ZMeter.app`（如 `rm -rf /Applications/ZMeter.app && cp -R .build/ZMeter.app /Applications/ZMeter.app`），保持与登录启动项一致。
  3. 执行 `open /Applications/ZMeter.app` 启动新版，并校验进程已存活且签名完整（如 `pgrep -fl ZMeter` 与 `codesign -dv /Applications/ZMeter.app 2>&1 | grep TeamIdentifier`）。

## 本地发布打包

- 打包统一基于 XcodeGen（`project.yml`），产出的 `.build/ZMeter.app` 仅包含主程序（`Contents/MacOS/ZMeter`）与 WidgetKit 扩展（`Contents/PlugIns/ZMeterWidget.appex`）；本地需先安装 `xcodegen`（`brew install xcodegen`）。
- 使用以下命令在本地完成版本校验、发布前测试、打包发布归档并生成 SHA-256 校验文件（与 `.github/workflows/release.yml` 一致）：
  1. `make check-version`（或在打标前执行 `RELEASE_TAG=vX.Y.Z make check-version`）：校验 `Resources/Info.plist`、`Resources/ZMeterWidget-Info.plist` 与 `project.yml` 中的版本号与构建号一致；传入 `RELEASE_TAG` 时校验其基础版本号 `MAJOR.MINOR.PATCH`（去掉前缀 `v` 和预发布后缀）与上述文件匹配。
  2. `make test`：运行 `swift test` 执行全部单元测试。
  3. `make dist`：基于统一的 XcodeGen `make bundle` 构建 `.build/ZMeter.app` 并通过 `ditto` 打包为 `.build/ZMeter.app.zip`。
     - **签名模式（`SIGNING_MODE`）**：
       - `SIGNING_MODE=auto`（默认）：自动检测本机钥匙串中的 Apple 签名身份与 `DEVELOPMENT_TEAM`；未找到时回退到显式 ad-hoc 未签名模式并剥离 App Group entitlements。
       - `SIGNING_MODE=signed`（或 `make bundle-widget`）：强制要求 Apple 签名（可显式传入 `CODESIGN_IDENTITY="Developer ID Application: ..."` 与 `DEVELOPMENT_TEAM=XXXXXXXXXX`），保留主程序与 WidgetKit 扩展的 App Group entitlements。
       - `SIGNING_MODE=adhoc`（或 `CODESIGN_IDENTITY=-`）：显式执行 ad-hoc 未签名打包，剥离 App Group entitlements，但仍完整打包 `Contents/PlugIns/ZMeterWidget.appex` 并启用 Hardened Runtime。
  4. `make checksum`：对 `.build/ZMeter.app.zip` 计算 SHA-256 摘要并写入 `.build/SHA256SUMS.txt`。
  5. 校验生成的摘要：`cd .build && shasum -a 256 -c SHA256SUMS.txt`。
- `.github/workflows/release.yml` 通过以下可选 GitHub Actions Secrets 启用签名发布；全部未配置时自动走 `SIGNING_MODE=adhoc` 显式未签名回退（不涉及 Apple 公证或 Sparkle）：
  - `MACOS_CERT_P12_BASE64`、`MACOS_CERT_PASSWORD`、`MACOS_SIGNING_IDENTITY`、`MACOS_DEVELOPMENT_TEAM`。
- 推送 `v*` 标签触发发布前，务必运行 `RELEASE_TAG=vX.Y.Z make check-version`，确保 `Resources/Info.plist`、`Resources/ZMeterWidget-Info.plist` 与 `project.yml` 保持同步；推送带预发布后缀的 `v*` 标签（例如 `v0.2.0-rc.1`）会自动以 GitHub prerelease（`--prerelease`）形式发布，不会覆盖 Latest release。

## 提交前代码格式与静态检查

- 首次配置本地开发环境时，运行 `make install-hooks` 安装 `.pre-commit-config.yaml` 中的 Git pre-commit 钩子，确保每次提交前自动检查：
  - 暂存的 `.swift` 文件（`swiftformat` 与 `swiftlint`）；
  - `.swiftformat`、`.swiftlint.yml`、`.swiftlint-baseline.json` 变更（分别触发 `scripts/check-swiftlint-baseline-format.sh`、`make format-check`、`make lint` 与 `swiftlint-baseline-ratchet` / `make lint-baseline-ratchet`）；
  - `Resources/Info.plist`、`Resources/ZMeterWidget-Info.plist`、`project.yml` 变更（触发 `check-version` / `make check-version`）。
- 本地安装的 `swiftformat` 推荐固定为 `0.64.8`（最低需满足 `.swiftformat` 中的 `--minversion 0.64.8` 校验），以与 CI（`.github/workflows/lint.yml`）规则完全一致。
- 提交或发起 Pull Request 前，**必须运行以下与 CI 完全一致的检查命令并全部通过**：
  1. 运行 `make format`（`swiftformat Sources Tests`）按 `.swiftformat` 规则自动格式化 Swift 代码。
  2. 运行 `make format-check`（`swiftformat --lint -- Sources Tests`）确认无未格式化代码。
  3. 运行 `make lint`（`swiftlint lint --strict --baseline .swiftlint-baseline.json`）确认无新增 SwiftLint 违规（包括 force unwrap、行内/行尾分号与超长行等）。
  4. 如修改了 `.swiftlint-baseline.json`，运行 `make lint-baseline-check`（`scripts/check-swiftlint-baseline-format.sh`，依赖 `jq`）校验规范化多行排序格式，并运行 `make lint-baseline-ratchet`（`scripts/check-swiftlint-baseline-ratchet.py`，依赖 `python3`，默认对比 `origin/main` 并回退至 `main`，可通过 `BASE_REF=<git-ref>` 覆盖）确认未触发基线棘轮失败。
- 如因清理既有违规或调整代码行号需要刷新 `.swiftlint-baseline.json`，**必须运行 `make lint-baseline`**（依赖 `jq`）：该命令会重新生成基线并按 `.violation.location.file`、`.violation.location.line`、`.violation.location.character`、`.violation.ruleIdentifier` 以规范化多行 JSON 格式排序输出，避免单行压缩导致的合并冲突与不可审阅 diff。
- **CI 基线棘轮（ratchet）策略**（见 `.github/workflows/lint.yml`，与本地共享 `scripts/check-swiftlint-baseline-format.sh` 和 `scripts/check-swiftlint-baseline-ratchet.py`）：
  - `push` 与 `pull_request` 均会通过 `scripts/check-swiftlint-baseline-format.sh` 校验 `.swiftlint-baseline.json` 是否保持规范化多行排序格式。
  - `pull_request`（对比目标基线分支 `origin/${GITHUB_BASE_REF}`）与 `main` 分支 `push`（通过 `GITHUB_EVENT_BEFORE` 传入 `github.event.before` 并拉取该提交作为基线对比；当 `github.event.before` 为空、全零 SHA 或无法从 `origin` 拉取时回退至 `HEAD~1`；若目标提交不含 `.swiftlint-baseline.json` 则跳过）均会通过 `scripts/check-swiftlint-baseline-ratchet.py` 执行基线棘轮检查，并校验 `PROTECTED_RULES` 与 `.swiftlint.yml` 中的 `opt_in_rules` / `custom_rules` 保持一致：禁止总基线违规数增加、禁止 `error` 级别基线违规数增加，且禁止受保护规则（`force_unwrapping`、`deprecated_foreground_color`、`deprecated_url_path_api`、`inline_semicolon`、`deprecated_overlay_background`）的基线违规数增加；仅允许持平（如行号偏移）或减少。

## `main` 分支保护规则集（Ruleset as Code）

- `main` 分支保护规则以代码形式维护在 `.github/rulesets/main.json`（作用于 `~DEFAULT_BRANCH`），默认启用以下护栏：
  - 禁止删除分支（`deletion`）与强制推送（`non_fast_forward`）。
  - 要求通过 Pull Request 合并（`required_approving_review_count: 0`，便于单人维护者在检查通过后合并）；仓库管理员（`RepositoryRole` / `actor_id: 5`）保持默认的 `"bypass_mode": "always"`，确保单人维护者在本机验收后可直接合回推送 `main`（非协作者仍受仓库写权限限制，无法推送）。
  - 要求三项 `ubuntu-latest` 必需状态检查 `SwiftFormat`、`SwiftLint`（与 `.github/workflows/lint.yml` 中的 job 名称一致）与 `Validate version metadata`（与 `.github/workflows/ci.yml` 中的 job 名称一致，三项均锁定 GitHub Actions 的 `integration_id: 15368`）全部通过后方可合并；`Build and test (macOS)` 保持为**非必需检查**，避免 GitHub 托管 macOS runner 排队或取消阻塞本机已验收的合入。
- 合入规则集变更后，仓库管理员可通过幂等脚本同步并核验该规则集（需提前完成 `gh auth login`，且仓库为公开仓库或已启用支持 Repository Rulesets 的付费计划）：
  ```bash
  ./scripts/apply-main-ruleset.sh && ./scripts/apply-main-ruleset.sh --check
  ```
  - 也可分步执行 `./scripts/apply-main-ruleset.sh` 与 `./scripts/apply-main-ruleset.sh --check`；`--check` 仅拉取远端 `Repository` / `branch` 规则集并与 `.github/rulesets/main.json` 规范化字段对比，不会调用写接口；若缺失或发生漂移则打印差异并以非零状态退出。
  - 如需指定其他仓库，可传参：`./scripts/apply-main-ruleset.sh owner/repo` 或 `./scripts/apply-main-ruleset.sh --check owner/repo`。

## CI 与 Release Runner 配置

- `.github/workflows/ci.yml` 与 `.github/workflows/release.yml` 均已将 `make check-version` 解耦至独立的 `ubuntu-latest` 预检 job（CI 中的 `validate-version` 与 Release 中的 `validate`），即使托管 macOS runner 排队或不可用也能在数秒内完成版本与标签校验。
- 两个工作流的 macOS 构建 job 均通过仓库变量 `vars.MACOS_RUNNER` 选择 runner（未设置时默认使用 **`macos-15`**，即 Apple Silicon ARM64，确保正式 Release 默认产出 `arm64` 包）。维护者可在 GitHub 仓库 **Settings → Secrets and variables → Actions → Variables** 中配置 `MACOS_RUNNER`，无需修改工作流 YAML 即可切换：
  - 托管 Apple Silicon runner（默认）：`macos-15`；
  - 托管 Intel runner：`macos-15-intel`；
  - 自托管 macOS runner：填写自托管 runner 标签（如 `self-hosted` 或自定义标签，需确保机器已安装 Xcode 命令行工具与 `make`/`python3`/`curl`/`unzip`）。
- **架构注意事项**：`Makefile` 中的 `xcodebuild` 按宿主机架构编译，Release 工作流会自动基于 `runner.arch` 生成对应架构的制品名（如 `zmeter-release-arm64-<tag>` 或 `zmeter-release-x86_64-<tag>`）。若曾临时将 `MACOS_RUNNER` 切至 `macos-15-intel`，发布面向 Apple Silicon 用户的正式版本前请恢复为 `macos-15` 或未设置状态。

## Stitch Loop PR 本机验收工作流

- 因 GitHub 托管 macOS runner 经常资源紧张，Stitch Loop PR 统一采用**本机优先验收 + 小问题直改 / 大问题退回 Stitch 修复闭环**（配合 `~/.gemini/config/skills/stitch-loop-cycle/scripts/stitch_cycle.py` 与 `Stitch Loop - ZMeter` 夜间自动循环）：
  1. **不阻塞等待托管 macOS runner**：先看快速 `ubuntu-latest` 检查结果（若已通过更好），但不因 `Build and test (macOS)` 排队或超时卡住验收；直接在本地 Apple Silicon Mac 上拉取 PR（`git fetch lovgeb --no-tags pull/<N>/head`）至隔离分支/worktree 串行合并验收。
  2. **逐 PR 记录回滚点与完整校验**：合并每个 PR 前先记录 `PRE_SHA=$(git rev-parse HEAD)`，以 `git merge --no-ff FETCH_HEAD -m "Merge PR #<N>: <title>"` 保留原提交 SHA；审阅 `git diff $PRE_SHA..HEAD` 后运行 `stitch_cycle.py verify --workspace zmeter --workdir <worktree_path>`（串联 `make check-version`、`make format-check`、`make lint`、`make lint-baseline-check`、`make lint-baseline-ratchet BASE_REF=main`、`swift build -j 4`、`swift test -j 4`、`make bundle SIGNING_MODE=adhoc`）。
  3. **分级处置（小问题直改 vs 大问题退回 Stitch）**：
     - **小问题本机直改**：格式/Lint 提示、行号偏移导致的 `.swiftlint-baseline.json` 刷新（需运行 `make lint-baseline` + `make lint-baseline-check` + `make lint-baseline-ratchet BASE_REF=main`）、轻微 Swift 6 注解/隔离修正或简单合并冲突，直接在隔离 worktree 修复提交并复跑 `verify` 至全绿，标记 `VERIFIED`。
     - **大问题退回 Stitch 修复**：安全缺陷、功能/逻辑错误、WidgetKit / App Group 契约回退、严重语义冲突或缺失核心行为/测试时，**禁止用 `git revert` 留下回退提交**（以免 Stitch 推送修复后重新 merge 丢失改动）；统一调用：
       ```bash
       python3 ~/.gemini/config/skills/stitch-loop-cycle/scripts/stitch_cycle.py return-pr \
         --workspace zmeter --pr <N> --insight <uuid> --date <YYYY-MM-DD> \
         --workdir <worktree_path> --rollback-to "$PRE_SHA" \
         --summary "<一句话缺陷摘要>" --body "<结构化复现与修复要求>"
       ```
       该命令会干净回滚至 `$PRE_SHA`，使用仓库所有者账号 `lovgeb`（见 `workspaces.json` `gh_user`）发布 PR 评论触发 Stitch 修复，并将清单状态切为 `AWAITING_STITCH_FIX`（最多退回 `2` 轮，超限自动记为 `FAILED` 留待人工处理）。
  4. **自动重入验收（`WAIT_FIX`）**：夜间循环或本机验收遇 `WAIT_FIX` 时以 6 分钟间隔轮询 `stitch_cycle.py nightly-sync --workspace zmeter`（纯 `gh` API 检查 `headRefOid` 变化，无浏览器开销）；检测到 Stitch 推送新提交后自动转回 `READY_UNVERIFIED` 并重新拉取合并验收。
  5. **合回与签名校准**：批量验收多 PR 时注意排查跨 PR 文件与语义冲突，并在最终合并态重生成 `.swiftlint-baseline.json`。验收通过后夜间循环仅通过 `stitch_cycle.py calibrate`（强制 `SIGNING_MODE=signed` 且失败即停，校验 `TeamIdentifier`）构建启动 `/Applications/ZMeter.app` 供人工校准，**不自动推送**；待用户人工确认或说「合回」后，再合并回 `main`、推送 `lovgeb` 并按上方「合回与构建后自动安装重启」执行安装重启与签名校验。

## 提交前构建与测试校验

- 提交或发起 Pull Request 前，**必须运行以下与 `.github/workflows/ci.yml` 一致的本地构建与测试命令并全部通过**：
  1. 运行 `make check-version` 校验 `Resources/Info.plist`、`Resources/ZMeterWidget-Info.plist` 与 `project.yml` 的版本号和构建号一致。
  2. 运行 `make test`（`swift test`）执行全部单元测试。
  3. 运行 `make bundle SIGNING_MODE=adhoc`（或本机带签名运行 `make bundle`）通过 XcodeGen 构建并验证 `.build/ZMeter.app`（含 `Contents/MacOS/ZMeter` 与 `Contents/PlugIns/ZMeterWidget.appex`）。
