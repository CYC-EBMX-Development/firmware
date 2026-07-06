# Firmware Management Server (后端 API)

固件管理 Web 平台的后端服务（Go）。为前端提供 REST API：登录鉴权、读写 `firmware.json`、上传固件并计算 MD5、自动同步 `firmware.md5`、管理多语言更新说明（updateInfoFile）、按分支发布（git commit & push）。

> 当前阶段仅管理 `test/cyc/` 目录。

## 构建与运行

> ⚠️ 本机 Go 工具链在默认链接器下会产生 `dyld: missing LC_UUID` 崩溃，**必须用 `CGO_ENABLED=0` 构建**（纯 Go，绕过系统链接器）。

```bash
cd server
CGO_ENABLED=0 go build -o fwserver .
FW_USERNAME=admin FW_PASSWORD=你的密码 FW_AUTH_SECRET=随机串 ./fwserver
```

服务默认监听 `:8080`，从仓库的 `test/cyc/` 目录读写。

## 配置（环境变量）

| 变量 | 默认 | 说明 |
|---|---|---|
| `FW_ADDR` | `:8080` | 监听地址 |
| `FW_REPO_ROOT` | 上级目录 | 仓库根目录（默认假设从 `server/` 运行） |
| `FW_TARGET_DIR` | `test/cyc` | 管理的目录（相对仓库根） |
| `FW_USERNAME` | `admin` | 登录用户名 |
| `FW_PASSWORD` | `admin` | 登录密码（生产务必修改） |
| `FW_AUTH_SECRET` | dev 默认值 | token 签名密钥（生产务必修改为随机串） |
| `FW_GIT_TOKEN` | 空 | git push 用的 token（未设置则 `/api/publish` 不可用） |
| `FW_GIT_AUTHOR_NAME` | `firmware-bot` | 提交作者名 |
| `FW_GIT_AUTHOR_EMAIL` | `firmware-bot@cyc.local` | 提交作者邮箱 |
| `FW_DEFAULT_BRANCH` | `dev` | 默认发布分支 |

> 发布约束：服务当前所在分支必须与 `publish` 目标分支一致（dev/main）。Token 仅在内存中使用，push 时拼入 HTTPS URL，错误信息中会被脱敏。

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
| GET | `/api/updateinfo?file=` | 读取更新说明 |
| PUT | `/api/updateinfo` | 写入更新说明（中英必填） |
| GET | `/api/branches` | 可发布分支与默认值 |
| GET | `/api/status` | 待发布的改动文件 |
| POST | `/api/publish` | 提交并推送到所选分支 |
| POST | `/api/validate` | 一致性体检（md5/文件存在/同步） |

## 设计要点

- **保真序列化**：`firmware.json` 用有序结构读写，输出与 `generate_firmware_json.py` 的 `json.dump(indent=2, ensure_ascii=False)` 一致，保留设备/变体顺序，最小化 diff。
- **firmware.md5 自动同步**：写 `firmware.json` 后立即重算 MD5 写入 `firmware.md5`（小写、无末尾换行，与 `gen_md5.sh` 一致）；`publish` 前再次校验是否同步。
- **原子写**：所有文件写入走临时文件 + rename。
- **安全**：上传防路径穿越、仅接受 .bin、同名拒绝（409）；token 脱敏。

## 测试

```bash
cd server
go test ./...
```

`internal/firmware` 含针对真实 `test/cyc/firmware.json` 的往返序列化测试。
