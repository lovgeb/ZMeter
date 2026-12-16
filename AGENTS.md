# ZMeter Project Rules

## 构建后自动启动

- 每次完成本项目的大版本 / Release 构建（例如 `make bundle`、`swift build -c release` 后重新打包，或重大功能/重构收敛阶段）时，**必须主动启动新构建的 ZMeter.app**，不得只停留在构建完成状态。
- 启动步骤：
  1. 先终止正在运行的旧 `ZMeter` 进程（例如 `pkill -x ZMeter || true`），避免菜单栏出现重复图标或仍停留在旧版本进程。
  2. 将 `.build/ZMeter.app` 同步安装到 `/Applications/ZMeter.app`（如 `rm -rf /Applications/ZMeter.app && cp -R .build/ZMeter.app /Applications/ZMeter.app`），保持与登录启动项一致。
  3. 执行 `open /Applications/ZMeter.app` 启动新版，并校验进程已存活（如 `pgrep -fl ZMeter`）。

## 本地发布打包

- 使用以下命令在本地打包发布归档并生成 SHA-256 校验文件（与 `.github/workflows/release.yml` 一致）：
  1. `make dist`：基于 `make bundle` 构建 `.build/ZMeter.app` 并通过 `ditto` 打包为 `.build/ZMeter.app.zip`。
  2. `make checksum`：对 `.build/ZMeter.app.zip` 计算 SHA-256 摘要并写入 `.build/SHA256SUMS.txt`。
  3. 校验生成的摘要：`cd .build && shasum -a 256 -c SHA256SUMS.txt`。
- 推送 `v*` 标签触发发布前，确保 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 与标签版本号（去掉前缀 `v`）一致，且 `CFBundleVersion` 为非空整数。
