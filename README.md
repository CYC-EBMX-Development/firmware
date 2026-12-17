# CYC 固件管理器

**CYC Firmware Manager** 用于在桌面上发布和管理 [`CYC-EBMX-Development/firmware`](https://github.com/CYC-EBMX-Development/firmware) 的固件。日常验证用 `test`（测试），正式发布用 `main`（生产）。工具不会修改开发者的 `tool` 工作区。

## 安装与授权

1. 用有仓库读取权限的 GitHub 账号前往 [Releases](https://github.com/CYC-EBMX-Development/firmware/releases)，下载对应安装包。支持 Apple Silicon Mac（macOS 14.0 起）和 Windows 10/11 x64。Mac 将应用拖到「应用程序」并从 Finder 启动；Windows 运行安装向导，无需管理员权限。
2. 安装 Git 2.31 或更新版本，确认应用能从 `PATH` 找到 `git`。Windows 安装 Git 时，选择允许第三方软件使用 Git。若 Mac 在终端能运行 Git、应用却找不到，请检查 Finder 启动时的环境。
3. 打开侧栏「Token 管理」，按内置指南创建个人访问令牌（PAT），再点「验证并保存」。使用有仓库 **Write** 或更高权限的账号。推荐 Fine-grained Token，仅授予该仓库的 **Contents: Read and write**；若组织要求审批或 SSO，请先完成授权。

只在工具里粘贴 Token，不要在聊天、截图或 Git 提交中泄露。清除本机 Token 不会在 GitHub 撤销它；不再使用或疑似泄露时，请到 GitHub 撤销。

## 发布固件

1. 在「设备固件」选择目标分支并同步。变体直接列在设备下方，点击变体可查看详情。在对应层级新增，点击行尾「编辑」修改，或在「⋯」中选择「删除」。设备可改名；变体可在同一表单编辑名称、版本日期或替换固件。**不选择替换固件时，原固件和更新说明保持不变。**
2. 已发布信息和草稿分开显示，编辑草稿只列变化的字段。点草稿区的「上传」，核对目标、版本和文件后再确认。草稿保存在本机，切换分支或重启后还能继续。
3. `main` 修改现有条目的日期或替换固件时，只接受更晚的日期；纯改名可保留日期。`main` 发布须单独确认，`test` 同日更换固件或回退日期也需要确认。只有 GitHub 接受提交才算发布成功。

删除设备会同时移除其变体；单独删除最后一个变体会保留空设备。删除先保存为草稿，可在上传前撤销。默认勾选「同时清理不再引用的固件」，取消则只改清单；仍被清单或草稿引用、无法安全识别的文件会保留，具体结果见上传预览。删除仅影响所选分支，不触碰本机原始文件、更新说明或 Git 历史。删除或设备改名前，请先上传或撤销受影响的草稿。

如果预览提示草稿中的固件缺失或校验失败，在原条目上重新选择正确的 `.bin` 即可，不必先撤销草稿。

## 下载或删除固件

在侧栏打开「固件库」，确认当前分支后选择文件。可单独下载，或多选导出 ZIP。**离线只读**时可浏览和下载已有快照，但不能编辑、发布或删除；联网后选择「重新验证并同步」。

只可删除未被当前分支清单或本地草稿引用、且已确认可删除的文件。**删除不可在工具中撤销**，仅影响目标分支的最新内容，不清除 Git 历史。若推送结果不确定，先同步确认文件是否仍在，不要直接重试。

## 更新应用

在正式版侧栏选择「检查更新」，查看发布说明后再下载和安装。Mac 打开 DMG 后，将新版拖到「应用程序」并选择「替换」；Windows 按安装向导操作。若内部试用包触发 SmartScreen，请先向发布者确认来源。

没有更新入口或更新失败时，可从 [Releases](https://github.com/CYC-EBMX-Development/firmware/releases) 手动覆盖安装。本机设置、Token 和草稿会保留；若 Mac 从开发签名版切到正式版后读不到旧 Token，重新授权即可，不必删除应用数据。

## 同步或发布遇到问题

- **只能看到本地快照：** 查看「同步详情」，恢复连接后重新同步。看得到快照不代表远端已同步。
- **推送被拒绝：** 检查 Token 的写权限、组织设置和分支规则。若规则要求 Pull Request，请走团队的 PR 流程。处理原因后先同步，再按条目状态操作。
- **待推送或需恢复：** 确认远端没有回退或分叉后再「重试推送」。若条目标记「需恢复」，用「恢复改动」保留原提交，在最新基线上重新预览并确认发布。

## 本地开发

使用 [FVM](https://fvm.app/documentation/getting-started/installation) 安装 [`.fvmrc`](.fvmrc) 固定的 SDK。macOS 需要 Xcode 和 CocoaPods（使用 UTF-8 环境）；Windows 需要带 C++ 桌面开发工作负载的 Visual Studio。以下检查不需要 GitHub Token：

```shell
fvm install
fvm flutter pub get
fvm flutter analyze --no-pub
fvm flutter test --no-pub
```

使用 `fvm flutter run -d macos` 或 `fvm flutter run -d windows` 本地运行。需要在 Windows 本机运行 Release 版时，可用 [`run_windows.bat`](run_windows.bat)。

安装包入口：macOS 用 [`build_macos.sh`](build_macos.sh)，Windows 用 [`build_windows.bat`](build_windows.bat)。签名、公证和发布验收见[应用发布指南](docs/releasing.md)。
