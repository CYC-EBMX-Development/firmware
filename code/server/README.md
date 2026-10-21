# Firmware Management Server (后端 API)

固件管理 Web 平台的后端服务（Go）。为前端提供 REST API：登录鉴权、读写 `firmware.json`、上传固件并计算 MD5、自动同步 `firmware.md5`、管理多语言更新说明（updateInfoFile）、发布到 `test`。

> 当前阶段仅管理 `cyc/` 目录。

## 构建与运行

> ⚠️ 本机 Go 工具链在默认链接器下会产生 `dyld: missing LC_UUID` 崩溃，**必须用 `CGO_ENABLED=0` 构建**（纯 Go，绕过系统链接器）。

```bash
cd server
CGO_ENABLED=0 go build -o fwserver .
FW_USERNAME=admin FW_PASSWORD=你的密码 FW_AUTH_SECRET=随机串 FW_GIT_TOKEN=你的token ./fwserver
```

服务默认监听 `:8080`，默认目标目录为 `cyc/`。运行时会使用 `test` 分支工作区读写固件数据并发布，不直接在当前 `dev` 工作区维护固件数据目录。

## 配置（环境变量）

| 变量 | 默认 | 说明 |
|---|---|---|
| `FW_ADDR` | `:8080` | 监听地址 |
| `FW_REPO_ROOT` | 上级目录 | 管理平台源码所在仓库根目录（默认假设从 `code/server/` 运行） |
| `FW_PUBLISH_WORKTREE` | 仓库同级 `firmware-test-worktree` | `test` 分支固件数据工作区 |
| `FW_TARGET_DIR` | `cyc` | 管理的目录（相对仓库根） |
| `FW_USERNAME` | `admin` | 登录用户名 |
| `FW_PASSWORD` | `admin` | 登录密码（生产务必修改） |
| `FW_AUTH_SECRET` | dev 默认值 | token 签名密钥（生产务必修改为随机串） |
| `FW_GIT_TOKEN` | 无 | git push 用的 token，**必填，未设置则服务拒绝启动** |
| `FW_GIT_AUTHOR_NAME` | `firmware-bot` | 提交作者名 |
| `FW_GIT_AUTHOR_EMAIL` | `firmware-bot@cyc.local` | 提交作者邮箱 |
| `FW_DEFAULT_BRANCH` | `test` | 默认发布分支；平台仅允许发布到该分支 |

> 发布约束：平台只发布到 `test`。Token 仅在内存中使用，push 时拼入 HTTPS URL，错误信息中会被脱敏。

## API 一览

详见《API 契约》。所有 `/api/*`（除 `/api/login`）需 `Authorization: Bearer <token>`。

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/login` | 登录，返回 token |
| POST | `/api/logout` | 登出（客户端丢弃 token） |
| GET | `/api/me` | 当前用户 |
| GET | `/api/firmware` | 读取固件元数据 |
| PUT | `/api/firmware/entry` | 新增/更新条目（自动同步 firmware.md5） |
| DELETE | `/api/firmware/entry` | 删除条目（级联删除关联 .bin/updateInfoFile，自动同步 firmware.md5） |
| POST | `/api/firmware/upload` | 上传 .bin，返回 md5/url |
| DELETE | `/api/firmware/upload` | 删除尚未被固件条目引用的已上传 .bin |
| GET | `/api/updateinfo?file=` | 读取更新说明 |
| PUT | `/api/updateinfo` | 写入更新说明（中英必填） |
| GET | `/api/branches` | 可发布分支与默认值（仅 `test`） |
| GET | `/api/status` | 是否有待发布内容，并返回发布工作区相对远端的 ahead/behind 状态 |
| POST | `/api/publish` | 发布到 `test`，会先同步远端并自动修复可派生的 firmware.md5 冲突 |
| POST | `/api/validate` | 一致性体检结果 |

## 设计要点

- **保真序列化**：`firmware.json` 用有序结构读写，输出与 `generate_firmware_json.py` 的 `json.dump(indent=2, ensure_ascii=False)` 一致，保留设备/变体顺序，最小化 diff。
- **firmware.md5 自动同步**：写 `firmware.json` 后立即重算 MD5 写入 `firmware.md5`（小写、无末尾换行，与 `gen_md5.sh` 一致）；`publish` 前再次校验是否同步，发布 rebase 过程中遇到仅 `firmware.md5` 冲突时按当前 `firmware.json` 自动重算。
- **原子写**：所有文件写入走临时文件 + rename。
- **安全**：上传防路径穿越、仅接受 .bin、同名拒绝（409）；token 脱敏。

## 测试

```bash
cd server
go test ./...
```

`internal/firmware` 含针对真实 `cyc/firmware.json` 的往返序列化测试。
