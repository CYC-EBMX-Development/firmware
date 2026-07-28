# 固件管理 Web 端（前端）

固件管理平台的 Web 前端（Vue 3 + TypeScript + Vite + Pinia + Vue Router）。对接 `server/` 提供的后端 API，可视化维护 `cyc/` 下的固件元数据、上传固件、编辑多语言更新说明，并发布到 `test`。

## 功能

- **登录**：账号密码登录，token 持久化，登录态失效自动跳回登录页。
- **固件元数据**：按 设备 → 变体 分组展示；新增/编辑/删除条目；搜索过滤。
- **固件上传**：拖拽或点击上传 `.bin`，显示进度，自动回填后端返回的 `md5` 与 `url`。
- **多语言更新说明编辑器**：11 种语言的 version/date/title/content；`## ` 小标题语法 + 实时预览；中英必填校验。
- **发布**：显示是否有内容可发布；若发布工作区已有待推送提交，会提示并允许继续发布；发布检查结果以及成功/失败通过通知反馈。

## 开发运行

需要先启动后端（见 `../server/README.md`）。前端开发服务器会把 `/api` 代理到后端。

```bash
cd web
npm install
# 后端默认 :8080；如不同请用 VITE_API_TARGET 覆盖
VITE_API_TARGET=http://localhost:8080 npm run dev
```

打开 http://localhost:5173 。

## 构建（生产）

```bash
npm run build      # 输出到 dist/
npm run preview    # 本地预览构建产物
```

生产部署时把 `dist/` 作为静态资源托管，并让 `/api` 反向代理到后端服务（同源即可，无需 CORS / 域名）。

## 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `VITE_API_TARGET` | `http://localhost:8080` | 开发服务器 `/api` 代理目标（后端地址） |

## 目录结构

```
src/
  api/         # 类型定义、HTTP 客户端（含 token 注入、401 处理、上传进度）、接口封装
  components/  # 上传、更新说明编辑器/预览、条目编辑弹窗、Modal、Toast
  composables/ # useToast 全局通知
  stores/      # auth、firmware（Pinia）
  views/       # Login、AppLayout、Firmware（列表/编辑）、Publish（发布）
  router/      # 路由 + 登录守卫
```

## 与后端契约

严格遵循 `files/api-contract.md`：统一响应包裹 `{code,data,message}`、`Authorization: Bearer <token>` 鉴权、`firmware.json` 写入后端自动同步 `firmware.md5`、删除条目级联删除独占的 `.bin`/updateInfoFile、发布前体检并只向用户展示成功/失败。
