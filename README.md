# CYC 固件管理工具

Flutter 桌面应用，只支持 macOS 12+ 和 Windows。应用只管理 `CYC-EBMX-Development/firmware` 的 `test`（测试）和 `main`（生产）分支。两个分支分别克隆到系统应用数据目录，不操作开发者的 `tool` 工作区。

## 开始使用

1. 安装 Git 2.31 或更新版本，确保应用能从 `PATH` 找到 `git`。Windows 安装 Git for Windows 时选择让第三方软件也能使用 Git。
2. 在 GitHub 创建自己的[个人访问令牌（PAT）](#创建-github-token)，然后在应用里点「输入 GitHub Token」，粘贴并点「验证并保存」。不要输入 GitHub 密码。
3. 授权后应用自动同步 `test`。切换到 `main` 时才同步生产分支；工具栏「更新」可再次同步当前分支。
4. 选中设备下的变体，点「更新固件」并选取 `.bin`。也可新增设备或在已有设备下新增变体。工具尽可能从文件名预填版本日期（`YYMMDD` 或 `YYYYMMDD`）；不对时可修改，无法识别时需填写。用户不需要编辑清单或输入 MD5。
5. 点「上传」，核对目标、设备和新旧版本后提交并推送。`main` 的现有条目只允许更晚的日期，且须单独确认生产发布；`test` 同日更新或回退也需要确认。工具不强推、不绕过保护规则，只有 GitHub 接受提交才视为发布成功。

每次上传一个设备／变体。支持非空、不超过 100 MiB 的 `.bin`；文件名允许字母、数字、空格、点、横线和下划线。已存在的同名文件只有字节完全相同时才会复用。工具自动更新 `cyc/firmware.json` 和 `cyc/firmware.md5`。首版不创建更新说明：发布新版本时移除该条目的旧说明引用，但保留旧说明、旧固件文件及其他条目。

## 创建 GitHub Token

请使用对 `CYC-EBMX-Development/firmware` 具有 **Write** 或更高权限的 GitHub 账号，并为 Token 设置有效期。也可在 GitHub 中依次打开 **Settings → Developer settings → Personal access tokens**，选择所需类型。

### Fine-grained Token（推荐）

1. 打开 [Fine-grained Token 创建页](https://github.com/settings/personal-access-tokens/new)，填写名称和有效期。
2. **Resource owner** 选 `CYC-EBMX-Development`；在 **Repository access** 选 **Only select repositories**，只选 `firmware`。
3. 在 **Repository permissions** 中将 **Contents** 设为 **Read and write**，然后点 **Generate token**。若组织要求审批，等管理员批准后再使用。若找不到组织，请先确认账号和组织的 Token 政策。

### Classic Token（备选）

1. 如果组织允许 Classic Token，打开 [Classic Token 创建页](https://github.com/settings/tokens/new)，填写备注和有效期。访问私有仓库勾选 `repo`；仅操作公开仓库可选 `public_repo`。Classic 无法限定为单个仓库，权限范围比 Fine-grained 更广。
2. 点 **Generate token**。如果组织要求 SAML SSO，回到 Token 列表，点 **Configure SSO → Authorize** 为该组织授权。详见 [GitHub SSO 说明](https://docs.github.com/authentication/authenticating-with-single-sign-on/authorizing-a-personal-access-token-for-use-with-single-sign-on)。

生成后立即复制 Token，只粘贴到工具。不要发到聊天、截图、提交记录或安装包中。验证通过后，Token 存在本机系统安全存储，重启应用无需再次填写。过期或撤销后创建新 Token 再填写，也可主动点「更换 Token」。「清除本机 Token」不会删除草稿，也不会在 GitHub 撤销 Token；不再使用或疑似泄露时，请到 GitHub 的 Token 列表撤销。旧版本的 GitHub App 授权不会迁移；如不再使用，可在旧版退出并到 GitHub 账号设置中撤销旧 App 授权。

登录仅进行只读检查，不能代替实际写入验证。如果推送被拒，请检查 Token 的 Contents 写权限、组织设置和分支规则。如果规则要求 Pull Request，工具会显示 GitHub 的拒绝原因；首版不提供 PR 发布流程。

## 本地开发和打包

使用 Flutter 3.35.6（Dart 3.9.2）或更新的兼容版本。macOS 需要 Xcode 和 CocoaPods；Windows 需要带有「使用 C++ 的桌面开发」工作负载的 Visual Studio。运行：

```shell
flutter pub get
flutter analyze
flutter test
```

在对应平台执行（构建时不需要 GitHub 凭据）：

```shell
flutter build macos --release
flutter build windows --release
```

macOS 产物位于 `build/macos/Build/Products/Release/`，Windows 产物位于 `build/windows/x64/runner/Release/`（分发时保留整个目录）。如果 Flutter 3.35.6 在 Xcode 27 上因 `lipo` 的 `-verify_arch` 行为无法打通通用构建，可以在 Apple Silicon 上改为构建本机版本：

```shell
flutter build macos --release --config-only
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
  -derivedDataPath build/macos -destination 'platform=macOS,arch=arm64' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
```

Git 集成测试使用临时本地仓库，不需要 Token 或访问真实分支。Windows CI 检查分析、测试和构建。

## 同步或发布失败

- 网络异常时可以查看本地快照；恢复网络后点「更新」，再重新检查草稿。切换分支或退出应用不会丢失草稿。
- 如果提交成功但推送被拒绝，解决网络、权限或分支规则问题后点「重试推送」，不会重复提交。
- 如果待推提交与远端分叉，先点「恢复草稿」。工具会保留原提交，再同步到新的远端基线；请重新检查设备和版本，然后再上传。
