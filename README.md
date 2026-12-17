# CYC 固件管理器

英文显示名称为 **CYC Firmware Manager**。这是一个 Flutter 桌面应用，支持 Apple Silicon（macOS 14.0 及以上）的 Mac 和 Windows。应用只管理 `CYC-EBMX-Development/firmware` 的 `test`（测试）和 `main`（生产）分支。两个分支分别克隆到系统应用数据目录，不操作开发者的 `tool` 工作区。

为支持覆盖安装和应用内更新，macOS 的 `.app` 包名、Windows 的 `.exe` 文件名及安装包命名保持不变。

## 开始使用

应用默认以 1280 × 800 打开并居中。屏幕空间不足时会缩小，但窗口内容区最小为 800 × 600 逻辑像素；可用空间若小于这个下限，窗口可能无法完整显示。左侧栏始终固定为 224 逻辑像素，内容可纵向滚动。侧栏「外观」可直接切换「系统 / 浅色 / 深色」，默认跟随系统，应用会记住上次选择。

1. 安装 Git 2.31 或更新版本，确保应用能从 `PATH` 找到 `git`。Windows 安装 Git for Windows 时选择让第三方软件也能使用 Git。
2. 在侧栏打开「Token 管理」，展开「Token 创建指南」或按下方[步骤](#创建-github-token)创建个人访问令牌（PAT），粘贴后点「验证并保存」。不要输入 GitHub 密码。侧栏也显示当前应用版本。
3. Token 验证成功后，弹窗会自动关闭，应用随后同步 `test`。在固件页面顶部切换 `test · 测试` / `main · 生产`，或用「同步分支」刷新当前分支。
4. 在变体行点「修改固件」选择 `.bin`，或点「修改日期」仅调整日期。选择固件后可编辑「发布文件名」，只影响上传到 GitHub 的名称，不会重命名本地文件。工具会识别文件名中唯一有效的日期（`YYMMDD` 或 `YYYYMMDD`）；改名不会自动改日期，可手动采用新识别的日期。要创建设备，请点「设备固件」标题栏右侧的「新增设备」；变体仍从列表中新增。
5. 已修改的行会标记「未发布」，并显示新旧值。不同条目可同时修改，切换分支或重启不会丢失。点该行「上传」可预览并发布此条目；「撤销更改」只撤销该行。
6. `main` 的现有条目只允许更晚的日期，且须单独确认生产发布；`test` 同日更换固件或回退日期也需要确认。工具不强推、不绕过保护规则，只有 GitHub 接受提交才视为发布成功。

每次上传一个设备／变体。支持非空、不超过 100 MiB 的 `.bin`；文件名允许字母、数字、空格、点、横线和下划线。已存在的同名文件只有字节完全相同时才会复用。工具自动更新 `cyc/firmware.json` 和 `cyc/firmware.md5`。仅改日期会保留原固件、固件 MD5 和更新说明；更换固件时移除该条目的旧说明引用，但保留旧说明文件、旧固件文件及其他条目。

如果预览提示草稿中的固件文件缺失或校验失败，可在原条目上重新选择正确的 `.bin` 修复本地缓存，不必先撤销草稿。

## 下载或删除已上传的固件

「设备固件」用于编辑和发布设备／变体。侧栏的「固件库」列出当前分支 `cyc/` 下已上传的 `.bin`（含 `.BIN`），可按文件名搜索，或筛选「在用／未使用」。工具栏显示匹配数量和分支总数。搜索框右侧的 × 只清空搜索文字；没有匹配结果时，「清除筛选」会重置搜索和状态筛选。「在用」状态下方列出当前分支清单引用的设备／变体，这些文件只提供下载；「未使用」不显示引用列表。两页共用分支选择。

- **下载：** 在任意文件行点「下载」并选择保存位置。若远端无法连接，但页面有本地快照，仍可下载该快照中的文件。
- **删除：** 同步后，只能逐个删除未被当前分支固件清单或本地发布草稿引用的文件。引用无法确认、有待推提交或分支分叉时不能删除。确认框会显示完整文件名和目标分支；若远端分支已变化，请检查刷新后的列表并重新确认。
- **删除范围：** GitHub 接受提交后才算删除成功。提交仅从目标分支的最新内容移除选中的文件，不改其他分支、清单、说明文件或历史提交。工具不提供撤销；若推送结果不确定，先用「同步分支」核实，不要直接重试。

如果之前已验证并保存 Token，且启动时因断网、超时或 GitHub 服务暂不可用而无法重新验证，应用会进入「离线 · 只读」模式。可切换分支、浏览并下载已有的本地快照，但不能编辑草稿、发布或删除。恢复连接后点「重新验证并同步」。如果 GitHub 明确拒绝授权，则不会进入此模式。

点结果栏的「多选」可勾选文件。同一栏会显示已选数量、当前结果数和批量操作；行内「下载」「删除」在退出多选后恢复。全选只作用于当前搜索与筛选结果，隐藏的文件会取消勾选。退出多选、切换分支或同步到新快照时会清空选择。

- **批量下载 ZIP：** 选择一次保存位置，将所选固件按原文件名导出到一个 ZIP；本地快照也可导出。默认名称包含分支和本机导出时间，例如 `CYC-Firmware-test-20261216-162814.zip`，保存时可改名。文件名不兼容或解压时会冲突，应用会提示，不会静默改名。
- **批量删除：** 所选文件必须全部可删除；包含任何受保护项时，请先取消勾选该项。确认后重新同步并复核整个清单，全部通过才提交一次；任何文件未通过校验时整批停止。

## 更新应用

Windows x64 和 macOS Apple Silicon 正式版默认在启动后后台检查应用更新；可在侧栏关闭「自动检查更新」，也可随时点「检查更新」。将鼠标悬停在状态标签上可查看详情。检查使用本机已保存的 GitHub Token；未授权时不会自动弹窗，保存有效 Token 后会补查。

Debug 和 Profile 版也显示相同的更新入口，但不会检查更新。「自动检查更新」开关不可编辑，不影响正式版的设置；手动点「检查更新」会弹窗提示使用 Release 版。

发现新版后，先显示版本号、安装包大小和 GitHub Release 的「更新内容」。点「下载更新」才开始下载，可查看进度或取消。通过 SHA-256 校验后再询问是否「退出并安装」；选「稍后」可从侧栏继续本次运行中已经下载的更新。应用不会打断编辑、同步或发布，也不会静默安装。

- **macOS：** 确认后，应用再次校验 DMG，并检查 Developer ID 签名、公证和发布团队。系统接手打开 DMG 后应用退出。把新版拖入「应用程序」并选择「替换」，再从 Finder 启动。验证或交接失败时，应用不会退出。
- **Windows：** 确认后，应用退出并启动安装向导；向导沿用原有安装目录。内部试用包可能未签名并触发 SmartScreen；SHA-256 只确认完整性，不证明发布者身份。

旧版没有更新入口或应用内更新失败时，请用有仓库读取权限的 GitHub 账号从 [Releases](https://github.com/CYC-EBMX-Development/firmware/releases) 手动下载安装。覆盖安装不会清除本机设置、Token 和未发布改动。首次从开发签名版切换到 macOS 正式版时，如果无法读取旧 Token，请在「Token 管理」重新验证并保存，不需要删除应用数据目录。

## 创建 GitHub Token

请使用对 `CYC-EBMX-Development/firmware` 具有 **Write** 或更高权限的 GitHub 账号，并为 Token 设置有效期。也可在 GitHub 中依次打开 **Settings → Developer settings → Personal access tokens**，选择所需类型。

### Fine-grained Token（推荐）

1. 打开 [Fine-grained Token 创建页](https://github.com/settings/personal-access-tokens/new)，填写名称和有效期。
2. **Resource owner** 选 `CYC-EBMX-Development`；在 **Repository access** 选 **Only select repositories**，只选 `firmware`。
3. 在 **Repository permissions** 中将 **Contents** 设为 **Read and write**，然后点 **Generate token**。若组织要求审批，等管理员批准后再使用。若找不到组织，请先确认账号和组织的 Token 政策。

### Classic Token（备选）

1. 如果组织允许 Classic Token，打开 [Classic Token 创建页](https://github.com/settings/tokens/new)，填写备注和有效期。访问私有仓库勾选 `repo`；仅操作公开仓库可选 `public_repo`。Classic 无法限定为单个仓库，权限范围比 Fine-grained 更广。
2. 点 **Generate token**。如果组织要求 SAML SSO，回到 Token 列表，点 **Configure SSO → Authorize** 为该组织授权。详见 [GitHub SSO 说明](https://docs.github.com/authentication/authenticating-with-single-sign-on/authorizing-a-personal-access-token-for-use-with-single-sign-on)。

生成后立即复制 Token，只粘贴到工具。不要发到聊天、截图、提交记录或安装包中。验证通过后，Token 存在本机系统安全存储，重启无需再次填写。可在「Token 管理」查看授权状态、验证已保存的 Token、填写新 Token 或清除本机 Token。清除不会删除未发布改动，也不会在 GitHub 撤销 Token；不再使用或疑似泄露时，请到 GitHub 的 Token 列表撤销。旧版本的 GitHub App 授权不会迁移；如不再使用，可在旧版退出并到 GitHub 账号设置中撤销旧 App 授权。

登录仅进行只读检查，不能代替实际写入验证。如果推送被拒，请检查 Token 的 Contents 写权限、组织设置和分支规则。如果规则要求 Pull Request，工具会显示 GitHub 的拒绝原因；首版不提供 PR 发布流程。

## 本地开发和打包

本地开发推荐使用 [FVM](https://fvm.app/documentation/getting-started/installation)。项目使用 [`.fvmrc`](.fvmrc) 固定 Flutter 3.50.1（自带 Dart 3.14.0）。macOS 需要 Xcode；当前工作区也引用 CocoaPods，运行 `pod` 时需要 UTF-8 locale。Windows 可使用 Visual Studio 2022 或 2026，安装时勾选「使用 C++ 的桌面开发」工作负载（包括 MSVC、Windows SDK 和 CMake 工具；VS 2026 的生成器需要 CMake 4.2 或更新版本）。使用 FVM 时，在项目根目录运行：

```shell
fvm install
fvm flutter doctor -v
fvm flutter pub get
fvm flutter analyze --no-pub
fvm flutter test --no-pub
```

VS Code 使用 FVM 为此项目创建的 SDK 链接。初次安装后，如果编辑器仍显示旧版 Flutter，重新加载 VS Code 窗口。

在对应平台执行（构建时不需要 GitHub 凭据）：

```shell
fvm flutter build macos --release
fvm flutter build windows --release
```

macOS 产物位于 `build/macos/Build/Products/Release/`，Windows 产物位于 `build/windows/x64/runner/Release/`。如果直接分发 Windows 构建产物，不能只复制 EXE；应保留整个 Release 目录，并确保目标机具有 x64 MSVC 运行库。如果升级后因旧的构建缓存报错，先运行 `fvm flutter clean` 和 `fvm flutter pub get`，再重新构建。

只想在本机运行 Windows Release 版时，可双击 [`run_windows.bat`](run_windows.bat)，或在项目根目录执行 `.\run_windows.bat`。脚本优先使用 FVM，构建成功后直接打开应用，不生成安装包。

Git 集成测试使用临时本地仓库，不需要 Token 或访问真实分支。Windows CI 在 `windows-2022` 上读取同一份 `.fvmrc`，执行分析、测试和 Release 构建。

### macOS 安装包

在 Apple Silicon 打包机上使用原生终端和完整 Xcode。脚本优先使用 FVM，首次先运行 `fvm install`；未安装 FVM 时，把与 [`.fvmrc`](.fvmrc) 一致的 Flutter 加入 `PATH`。钥匙串须有有效的 **Developer ID Application** 证书及对应私钥；`Apple Development`、ad-hoc 签名不能外发。通过以下命令找到该身份的 40 位 SHA-1 指纹，并创建公证 profile。`notarytool` 会提示输入 Apple 账户的 App 专用密码，不要把密码写入命令、脚本或仓库。

```shell
security find-identity -v -p codesigning
xcrun notarytool store-credentials firmware-tool-notary \
  --apple-id 'YOUR_APPLE_ID' --team-id 'YOUR_TEAM_ID'
```

公证凭据只需配置一次。在项目根目录用 [`build_macos.sh`](build_macos.sh) 打包：

```shell
export MACOS_SIGNING_SHA1='YOUR_DEVELOPER_ID_SHA1'
./build_macos.sh
```

证书指纹只是身份标识，不是私钥。可将 `export` 加入本机的 `~/.zshrc`，方便在新终端复用；换证书时更新该值即可。若使用其他公证 profile，可设置 `MACOS_NOTARY_PROFILE`，默认是 `firmware-tool-notary`。私钥和公证密码仍留在钥匙串，不要写进脚本或环境变量。

脚本构建 Flutter arm64 Release、签名、创建 DMG 并提交 Apple 公证。通过公证票据和 Gatekeeper 验证后，输出 `build/macos/installer/FirmwareTool-<版本>-macos-arm64.dmg`，不自动上传。默认不覆盖已有同版本安装包；本地重打包可运行 `./build_macos.sh --overwrite`，只有新包通过全部检查后才替换旧包，失败会保留旧包。已正式发布的版本应升版本号，不要替换同版本的发布资产。公证被拒时，用脚本输出的提交 ID 查看详情：`xcrun notarytool log <提交ID> --keychain-profile firmware-tool-notary`。参见 [Apple 分发打包指南](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)。

发布前，在另一台 Apple Silicon Mac（至少覆盖声明的 macOS 14.0）从实际下载渠道下载，拖入「应用程序」并从 Finder 启动。接收者不用装 Flutter 或完整 Xcode，但仍需安装 Git 2.31+，并确认 Finder 启动的应用能找到 Git（终端能找到不代表 Finder 也能找到）。同时验证旧版覆盖安装后能访问设置、Token 和未发布改动。

正式分发时，把 macOS DMG 和同版本 Windows x64 EXE 上传到同一个私有 `tool-vX.Y.Z` Release，确认两者的资产 API 都提供有效的 `sha256` 摘要后再发布。保持 Mac 发布包使用同一个 Apple Developer Team；更换同团队的证书无需更改更新流程。只有有仓库读取权限的账号才能下载。**单平台内部试用请走公司内部下载渠道**；两平台客户端都会选中最高正式版本，缺少对应安装包时会报告错误。

### Windows 安装包

在 Windows x64 开发机上，除上述 Visual Studio C++ 工具链外，还需安装 [Inno Setup 6.7 或更新版本](https://jrsoftware.org/isdl.php)。组织内部使用也请参阅 Inno Setup 的[商业许可说明](https://jrsoftware.org/inno-setup/purchase)。如果 Inno Setup 不在默认安装位置，请把 `ISCC.exe` 所在目录加入 `PATH`。

脚本优先使用 `PATH` 上的 `fvm`（首次需运行 `fvm install`）。如果找不到 `fvm`，则直接使用 `PATH` 上的 `flutter`，推荐使用与 [`.fvmrc`](.fvmrc) 一致的版本。双击项目根目录的 [`build_windows.bat`](build_windows.bat)，或在终端运行：

```powershell
.\build_windows.bat
```

脚本会构建 Windows x64 Release，打包 DLL、Flutter 资源和 x64 MSVC 运行库，成功后打印安装包路径；失败时暂停，便于查看错误。例如，`1.0.0+1` 对应 `build\windows\installer\FirmwareTool-1.0.0-windows-x64-Setup.exe`。构建号不参与更新比较，也不出现在安装包名称中。只需分发这个安装包，不用另附 DLL。

在 Windows 10 或 11 x64 上双击安装包，无需管理员权限，也不用安装 Flutter、Visual Studio 或额外的 MSVC 运行库。安装后从开始菜单打开 **CYC Firmware Manager**；覆盖安装或从「设置 → 应用」卸载都不会清除应用数据和已保存的凭据。用于同步和发布的 Git 2.31+ 仍需单独安装并加入 `PATH`。安装包未签名，Windows SmartScreen 可能提示未知发布者；请仅使用可信渠道取得的内部安装包。

### 发布应用更新

1. 在 `tool` 分支将 `pubspec.yaml` 中的三段版本号升为比已发布版本更高的值，如 `1.1.0`。只改变 `+` 后的构建号不会被当成更新；已发布的三段版本不要用于重新发行不同内容。
2. 打包并用旧版执行一次覆盖安装测试。macOS 使用公司 Developer ID 签名并公证；Windows 内部试用可以不签名，正式推广前请用公司的 Authenticode 签名。还没有更新入口的旧 macOS 版，第一次需要手动覆盖安装。
3. 在现有私有仓库的 **Releases → Draft a new release** 中创建 `tool-v1.1.0` 标签，指向实际打包的提交。将 `FirmwareTool-1.1.0-windows-x64-Setup.exe` 和 `FirmwareTool-1.1.0-macos-arm64.dmg` 同时上传。不要把安装包提交到 Git，也不要标为 Pre-release。
4. 在 Release 描述中写「新增 / 修复 / 注意事项」；应用会将这段内容以文本形式展示，例如：

   ```text
   新增：支持侧栏手动检查更新。
   修复：切换分支后正确显示同步状态。
   注意事项：macOS 打开磁盘映像后会退出应用，请将新版拖入「应用程序」。
   ```

5. 确认两个安装包都已上传完成，GitHub [Release 资产 API](https://docs.github.com/rest/releases/assets#get-a-release-asset) 返回的 `digest` 与包的 SHA-256 一致（Windows 用 `Get-FileHash -Algorithm SHA256 <安装包路径>`，macOS 用 `shasum -a 256 <安装包路径>`），再正式发布。用两平台已有更新入口的旧版确认能看到说明、完成下载和安装，并显示新版本。

## 同步或发布失败

- 右上角浮层只提示关键结果：撤销未发布改动或清除本机 Token、上传或重试推送的结果，以及无法继续的操作失败。浮层不挤动页面，3 秒后关闭，也可手动关闭；「最近通知」保留本次运行的最近 20 条关键消息。日常同步成功、切换分支、保存修改不弹通知。
- 远端同步失败但仍有本地快照时，页面显示「本地快照」及「同步详情」，不弹通知；恢复网络后点「同步分支」。通知关闭不会解锁上传。
- 如果提交成功但推送被拒绝，解决网络、权限或分支规则问题后，在对应行点「重试推送」，不会重复提交。同一分支请先处理这条提交，再上传其他条目。
- 如果待推提交与远端分叉，在对应行点「恢复改动」。工具会保留原提交，再同步到新的远端基线；请重新检查该条目，然后再上传。其他未发布条目不受影响。
