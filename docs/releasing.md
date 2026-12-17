# 应用发布指南

本文面向打包和发布 **CYC Firmware Manager** 的维护者。普通使用见 [README](../README.md)。

## 发布前

- 在 `tool` 分支更新 [`pubspec.yaml`](../pubspec.yaml) 的三段版本号，确保高于已发布版本。仅修改 `+` 后的构建号不会触发应用更新；不要用已发布的版本号重新发行不同内容。
- 两个平台使用同一份 [Flutter SDK 配置](../.fvmrc)。使用 FVM 时，先在仓库根目录运行 `fvm install`。
- 准备可运行旧正式版的测试环境，覆盖升级后检查本机设置、Token 和未发布草稿是否保留。

## macOS 打包

在 Apple Silicon Mac 上使用原生终端和完整 Xcode。钥匙串须有公司的 **Developer ID Application** 证书及对应私钥。正式版本须使用同一个 Apple Developer Team，以便旧版识别更新的发布者。

首次打包时，查询签名身份的证书指纹，并创建公证凭据：

```shell
security find-identity -v -p codesigning
xcrun notarytool store-credentials firmware-tool-notary \
  --apple-id 'YOUR_APPLE_ID' --team-id 'YOUR_TEAM_ID'
```

按提示输入 Apple 账户的 App 专用密码，不要将密码写入脚本、环境变量或仓库。然后在仓库根目录运行：

```shell
export MACOS_SIGNING_SHA1='YOUR_DEVELOPER_ID_SHA1'
./build_macos.sh
```

- [`build_macos.sh`](../build_macos.sh) 打印通过公证和校验的 DMG 路径，不会上传。使用自定义公证凭据时设置 `MACOS_NOTARY_PROFILE`。
- 本地重打包同一未发布版本可运行 `./build_macos.sh --overwrite`。若公证被拒，用输出中的提交 ID 执行 `xcrun notarytool log <提交ID> --keychain-profile firmware-tool-notary`；自定义 profile 时替换为对应名称。
- 在另一台 Apple Silicon Mac 上从实际下载渠道安装，至少验证 macOS 14.0。通过 Finder 启动，确认程序能找到 Git；终端能找到 Git 并不代表 Finder 启动的程序也能找到。

## Windows 打包

在 Windows x64 上安装 Visual Studio 的「使用 C++ 的桌面开发」工作负载，以及 [Inno Setup 6.7 或更新版本](https://jrsoftware.org/isdl.php)（参见 [Inno Setup 商业许可说明](https://jrsoftware.org/inno-setup/purchase)）。如果 Inno Setup 不在默认位置，将 `ISCC.exe` 所在目录加入 `PATH`。

在仓库根目录双击 [`build_windows.bat`](../build_windows.bat)，或运行：

```powershell
.\build_windows.bat
```

分发脚本生成的安装包，不要只复制应用 EXE。内部试用包可以未签名；正式推广前请使用公司的 Authenticode 签名。发布前在没有 Flutter、Visual Studio 和额外 MSVC 运行库的 Windows 10 或 11 x64 环境中测试安装和覆盖升级。

## 发布与验收

1. 在 [GitHub Releases](https://github.com/CYC-EBMX-Development/firmware/releases) 创建草稿，使用 `tool-vX.Y.Z` 标签，指向实际打包的提交。把同版本的 macOS DMG 和 Windows x64 安装包上传到同一个 Release。单平台内部试用请走公司内部渠道，不要发布到正式更新通道。
2. 在 Release 描述中写清用户能感知的变化、升级注意事项和需要手动完成的操作。不要把安装包提交到 Git，也不要将正式版本标为 Pre-release。
3. 签名、公证以及其他会改变文件的步骤都应在上传前完成。检查 [Release 资产 API](https://docs.github.com/rest/releases/assets#get-a-release-asset) 返回的 `digest` 与最终文件的 SHA-256 一致，再发布草稿。macOS 可用 `shasum -a 256 <安装包路径>`，Windows 可用 `Get-FileHash -Algorithm SHA256 <安装包路径>`。
4. 在两个平台上用旧正式版验证应用内更新：能读取发布说明、下载、交接安装并显示新版本，同时保留原有本机数据。没有更新入口的旧版本走手动覆盖安装。
