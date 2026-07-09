# 固件管理 Web 平台（code/）

CYC 固件分发管理系统的 **Web 管理平台**源码目录。把原本"手工编辑 `firmware.json` / 计算并同步 `firmware.md5` / 手写多语言更新说明"的易错流程，做成可视化的 Web 端，供公司内部同事使用。

> 默认管理目标为 **`cyc/`**，运行时通过 `test` 分支工作区维护和发布固件数据；当前 `dev` 分支只保留管理平台代码。

## 目录结构

```
code/
├── server/    后端 API（Go）
└── web/       前端（Vue 3 + TypeScript + Vite + Pinia + Vue Router）
```

- **server/**：REST API。登录鉴权、读写 `firmware.json`、上传固件并计算 MD5、**自动同步 `firmware.md5`**、管理多语言更新说明（updateInfoFile）、发布到 `test`。详见 [`server/README.md`](server/README.md)。
- **web/**：可视化前端。固件元数据增删改查、拖拽上传 `.bin`、多语言更新说明编辑器（`## ` 小标题语法 + 实时预览、中英必填校验）、发布成功/失败展示。详见 [`web/README.md`](web/README.md)。

> `code/` 只放平台源码。后端通过 `FW_REPO_ROOT` 定位源码仓库，再使用 `FW_PUBLISH_WORKTREE` 指向的 `test` 分支工作区读写 `cyc/`，避免在当前 `dev` 工作区直接维护固件数据目录。

## 架构与数据流

```
浏览器 ──/api──▶ web (Vite/dist) ──反向代理/同源──▶ server (Go, :8080) ──读写/发布──▶ <test worktree>/cyc/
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
- 发布前再次校验：`firmware.md5` 不同步则**拦截发布**（409）；用户只看到发布成功/失败。

## 环境要求

- **Go** 1.22+（后端）
- **Node.js** 20+（前端，已在 24.11.1 验证）、npm
- macOS 注意：本机 Go 工具链默认链接器会触发 `dyld: missing LC_UUID` 崩溃，故后端**必须用 `CGO_ENABLED=0` 构建**（`start.sh` 已内置）。

## 快速启动

### 场景 A：只在本地预览测试（开发模式）

适合开发、调试和单人本机预览。需要打开两个终端，**先启动后端，再启动前端**。

#### 1. 启动后端

```bash
cd /Users/cycbrooksren/Documents/firmware/code/server
```

需要先设置 `FW_GIT_TOKEN`，否则后端会拒绝启动：

```bash
export FW_GIT_TOKEN='你的token'
./start.sh
```

默认配置：

- 后端地址：`http://localhost:8080`
- 管理目标：`test` 工作区里的 `cyc/`
- 发布分支：`test`
- 登录账号：`admin`
- 登录密码：`123456`

#### 2. 启动前端

```bash
cd /Users/cycbrooksren/Documents/firmware/code/web
./start.sh
```

浏览器打开：

```text
http://localhost:5173
```

停止方式：在两个终端里分别按 `Ctrl + C`。

### 场景 B：打包部署到当前电脑，供其他同事访问

适合在当前电脑上构建并启动一个内网可访问的版本。推荐使用 `code/` 目录下的一键脚本：

```bash
cd /Users/cycbrooksren/Documents/firmware/code

FW_PASSWORD='换成强密码' \
FW_AUTH_SECRET='换成一段随机长字符串' \
FW_GIT_TOKEN='你的token' \
./start-prod.sh
```

脚本会自动完成：

1. 构建 Go 后端；
2. 安装前端依赖；
3. 打包前端 `dist/`；
4. 启动后端，默认监听 `:8080`，并使用 `test` 工作区管理 `cyc`；
5. 启动前端预览服务，默认监听 `0.0.0.0:4173`。

本机访问：

```text
http://127.0.0.1:4173
```

同事访问：

```text
http://你的电脑局域网IP:4173
```

> 脚本启动成功后会自动探测并打印一行 `LAN access: http://<局域网IP>:4173`，直接复制转发给同事即可，通常无需再手动查 IP。

查看当前电脑的局域网 IP：

```bash
ipconfig getifaddr en0
```

如果 `en0` 没有结果，可以用：

```bash
ifconfig | grep "inet "
```

停止服务：

```bash
cd /Users/cycbrooksren/Documents/firmware/code
./stop.sh
```

日志位置：

```text
code/.runtime/logs/server.log
code/.runtime/logs/web.log
```

如果需要修改端口，例如前端用 `8081`、后端用 `9090`：

```bash
cd /Users/cycbrooksren/Documents/firmware/code

FW_ADDR=:9090 \
PORT=8081 \
FW_PASSWORD='换成强密码' \
FW_AUTH_SECRET='换成随机长字符串' \
FW_GIT_TOKEN='你的token' \
./start-prod.sh
```

同事访问：

```text
http://你的电脑局域网IP:8081
```

> 如果要让同事访问，当前电脑和同事电脑需要在同一个局域网/VPN，macOS 防火墙也要允许对应端口访问。当前平台默认目标是 `cyc/`，发布只面向 `test`。

### 一键生产模式启动/停止

运维本地体验或内网单机部署可直接从 `code/` 同时启动后端与前端构建产物：

```bash
cd code
FW_GIT_TOKEN='你的token' ./start-prod.sh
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
FW_ADDR=:9090 PORT=8081 FW_PASSWORD='强密码' FW_AUTH_SECRET='随机长字符串' FW_GIT_TOKEN='你的token' ./start-prod.sh
```

> 生产/内网部署务必覆盖默认 `FW_PASSWORD` 与 `FW_AUTH_SECRET`；`FW_GIT_TOKEN` 必填，否则服务不会启动。

后端与前端各有 `start.sh`，分别在两个终端启动。**先启动后端，再启动前端。**

### 1. 启动后端

```bash
cd code/server
FW_GIT_TOKEN='你的token' ./start.sh
```

`start.sh` 会用 `CGO_ENABLED=0` 构建并运行，默认账号 `admin` / 密码 `123456`，监听 `:8080`，并自动把 `FW_REPO_ROOT` 指向源码仓库根。后端会使用 `test` 分支工作区读写 `cyc/`。启动日志会打印实际路径，确认无误：

```
firmware management server starting on :8080
source repo:       /path/to/firmware
publish worktree:  /path/to/firmware-test-worktree
managing:          /path/to/firmware-test-worktree/cyc
publish branch:    test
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
FW_PASSWORD='强密码' FW_AUTH_SECRET='随机长字符串' FW_GIT_TOKEN='你的token' ./fwserver
```

把 `web/dist/` 作为静态资源托管，让 `/api` 反向代理到后端 `fwserver`（同源即可，无需 CORS）。后端运行时务必修改默认 `FW_PASSWORD` 与 `FW_AUTH_SECRET`，并配置必填的 `FW_GIT_TOKEN`。详见 `server/README.md`。

## 测试

```bash
# 后端单元测试（Go）
cd code/server && CGO_ENABLED=0 go test ./...

# 前端单元测试（Vitest）
cd code/web && npm run test

# 端到端数据一致性测试（启动真实后端 + 沙箱副本，校验磁盘产物）
cd code/web && npm run test:e2e
```

端到端测试在 `cyc` 的临时副本上跑完整发布链路（登录 → 上传 → 写条目 → 写更新说明 → 体检 → 级联删除 → 发布拦截），并断言磁盘上的 `firmware.json` 合法、md5 一致、`firmware.md5` 同步无末尾换行、级联删除正确——不会污染真实数据。
