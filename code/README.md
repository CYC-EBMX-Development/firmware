# 固件管理 Web 平台（code/）

CYC 固件分发管理系统的 **Web 管理平台**源码目录。把原本"手工编辑 `firmware.json` / 计算并同步 `firmware.md5` / 手写多语言更新说明"的易错流程，做成可视化的 Web 端，供公司内部同事使用。

> 当前阶段仅管理仓库的 **`test/cyc/`** 目录（内部体验）。功能验证完成后再扩展到生产目录 `cyc/`。

## 目录结构

```
code/
├── server/    后端 API（Go）
└── web/       前端（Vue 3 + TypeScript + Vite + Pinia + Vue Router）
```

- **server/**：REST API。登录鉴权、读写 `firmware.json`、上传固件并计算 MD5、**自动同步 `firmware.md5`**、管理多语言更新说明（updateInfoFile）、按分支（dev/main）`git commit & push` 发布。详见 [`server/README.md`](server/README.md)。
- **web/**：可视化前端。固件元数据增删改查、拖拽上传 `.bin`、多语言更新说明编辑器（`## ` 小标题语法 + 实时预览、中英必填校验）、发布（main 二次确认）。详见 [`web/README.md`](web/README.md)。

> 仓库根目录的 `test/cyc/`、`cyc/` 等数据目录**不在** `code/` 内：`code/` 只放平台源码，数据资产仍在仓库根。后端通过 `FW_REPO_ROOT` 定位仓库根，再读写 `test/cyc/`。

## 架构与数据流

```
浏览器 ──/api──▶ web (Vite/dist) ──反向代理/同源──▶ server (Go, :8080) ──读写──▶ <repo>/test/cyc/
                                                                              ├── firmware.json
                                                                              ├── firmware.md5  (自动同步)
                                                                              ├── *.bin
                                                                              └── *.json (updateInfoFile)
App 端：直接从 GitHub 仓库读取 firmware.json（与本平台解耦，本平台只负责维护数据）。
```

**数据一致性硬约束**（平台核心价值）：

- `firmware.json` 始终为合法 JSON，保留设备/变体顺序（最小化 git diff）。
- 每条 entry 的 `md5` == 对应 `.bin` 的实际 MD5。
- `firmware.md5` == `md5(firmware.json 字节)`，**小写、无末尾换行**，写入后自动同步。
- 删除条目时**级联删除**其独占的 `.bin` / updateInfoFile；被多条引用的共享文件保留。
- 发布前再次校验：`firmware.md5` 不同步则**拦截发布**（409）。

## 环境要求

- **Go** 1.22+（后端）
- **Node.js** 20+（前端，已在 24.11.1 验证）、npm
- macOS 注意：本机 Go 工具链默认链接器会触发 `dyld: missing LC_UUID` 崩溃，故后端**必须用 `CGO_ENABLED=0` 构建**（`start.sh` 已内置）。

## 快速启动

### 一键生产模式启动/停止

运维本地体验或内网单机部署可直接从 `code/` 同时启动后端与前端构建产物：

```bash
cd code
./start-prod.sh
```

脚本会执行：

1. `CGO_ENABLED=0 go build` 构建后端；
2. `npm install && npm run build` 构建前端 `dist/`；
3. 后台启动后端（默认 `:8080`）与前端 Vite preview（默认 `http://0.0.0.0:4173`）；
4. 把 PID 与日志写入 `code/.runtime/`。

一键停止：

```bash
cd code
./stop.sh
```

常用覆盖项：

```bash
FW_ADDR=:9090 PORT=8081 FW_PASSWORD='强密码' FW_AUTH_SECRET='随机长字符串' ./start-prod.sh
```

> 生产/内网部署务必覆盖默认 `FW_PASSWORD` 与 `FW_AUTH_SECRET`；需要发布到 git 时还需设置 `FW_GIT_TOKEN`。

后端与前端各有 `start.sh`，分别在两个终端启动。**先启动后端，再启动前端。**

### 1. 启动后端

```bash
cd code/server
./start.sh
```

`start.sh` 会用 `CGO_ENABLED=0` 构建并运行，默认账号 `admin` / 密码 `123456`，监听 `:8080`，并自动把 `FW_REPO_ROOT` 指向仓库根，从而读写 `<repo>/test/cyc/`。启动日志会打印实际的 `repo root` 与 `managing` 路径，确认无误：

```
firmware management server starting on :8080
repo root:   /path/to/firmware
managing:    /path/to/firmware/test/cyc
```

> 想改端口/账号密码，可在运行前导出环境变量（如 `FW_ADDR=:9090`），或参见 `server/README.md` 的完整变量表。

### 2. 启动前端

```bash
cd code/web
./start.sh
```

`start.sh` 会执行 `npm install && npm run dev`，开发服务器默认监听 `:5173`，并把 `/api` 代理到后端（默认 `http://localhost:8080`；后端地址不同的话用 `VITE_API_TARGET` 覆盖）。

打开浏览器访问 **http://localhost:5173** ，用 `admin` / `123456` 登录。

## 生产部署（简版）

无需域名，单台服务器即可：

```bash
cd code/web && npm run build        # 产物输出到 web/dist/
cd code/server && CGO_ENABLED=0 go build -o fwserver .
```

把 `web/dist/` 作为静态资源托管，让 `/api` 反向代理到后端 `fwserver`（同源即可，无需 CORS）。后端运行时务必修改默认 `FW_PASSWORD` 与 `FW_AUTH_SECRET`，发布功能需配置 `FW_GIT_TOKEN`。详见 `server/README.md`。

## 测试

```bash
# 后端单元测试（Go）
cd code/server && CGO_ENABLED=0 go test ./...

# 前端单元测试（Vitest）
cd code/web && npm run test

# 端到端数据一致性测试（启动真实后端 + 沙箱副本，校验磁盘产物）
cd code/web && npm run test:e2e
```

端到端测试在 `test/cyc` 的临时副本上跑完整发布链路（登录 → 上传 → 写条目 → 写更新说明 → 体检 → 级联删除 → 发布拦截），并断言磁盘上的 `firmware.json` 合法、md5 一致、`firmware.md5` 同步无末尾换行、级联删除正确——不会污染真实数据。
