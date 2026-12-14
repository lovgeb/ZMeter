# ZMeter Project Rules

## 构建后自动启动

- 每次完成本项目的大版本 / Release 构建（例如 `make bundle`、`swift build -c release` 后重新打包，或重大功能/重构收敛阶段）时，**必须主动启动新构建的 ZMeter.app**，不得只停留在构建完成状态。
- 启动步骤：
  1. 先终止正在运行的旧 `ZMeter` 进程（例如 `pkill -x ZMeter || true`），避免菜单栏出现重复图标或仍停留在旧版本进程。
  2. 将 `.build/ZMeter.app` 同步安装到 `/Applications/ZMeter.app`（如 `rm -rf /Applications/ZMeter.app && cp -R .build/ZMeter.app /Applications/ZMeter.app`），保持与登录启动项一致。
  3. 执行 `open /Applications/ZMeter.app` 启动新版，并校验进程已存活（如 `pgrep -fl ZMeter`）。
