# cyc_firmware（管理平台）

CYC 固件分发管理系统的 **固件管理 Web 平台** 分支。把原本手工编辑 `firmware.json`、手动计算并同步 `firmware.md5`、手写多语言更新说明的易错流程，做成可视化的 Web 端操作，供公司内部同事使用。

> 本分支只包含管理平台源码（`code/`），不存放固件数据。

## 目录结构

```
code/
├── server/    后端 API（Go）
└── web/       前端（Vue 3 + TypeScript + Vite + Pinia + Vue Router）
```

- **server/**：REST API。登录鉴权、读写 `firmware.json`、上传固件并计算 MD5、自动同步 `firmware.md5`、管理多语言更新说明（updateInfoFile）、发布固件数据。详见 [`code/server/README.md`](code/server/README.md)。
- **web/**：可视化前端。固件元数据增删改查、拖拽上传 `.bin`、多语言更新说明编辑器（`## ` 小标题语法 + 实时预览、中英必填校验）、发布成功/失败展示。详见 [`code/web/README.md`](code/web/README.md)。

## 快速开始

进入 `code/` 目录，参考 [`code/README.md`](code/README.md) 启动前后端。核心能力：

- 可视化增删改固件元数据（设备 / 变体 / 版本 / 固件文件 / MD5 / 更新说明）
- 拖拽上传 `.bin`，自动计算 MD5
- 多语言更新说明编辑器（`## ` 小标题语法 + 实时预览、中英必填校验）
- 一键发布：自动做一致性校验并提交、推送固件数据，只反馈发布成功/失败
- 自动同步 `firmware.md5`，避免手工遗漏

## 数据一致性约束

平台已内置以下硬约束（也是本项目的核心价值），使用平台维护固件数据可自动满足：

- `firmware.json` 始终为合法 JSON，保留设备/变体顺序（最小化 git diff）。
- 每条 entry 的 `md5` 等于对应 `.bin` 的实际 MD5。
- `firmware.md5` 等于 `firmware.json` 文件字节的 MD5（小写、无末尾换行），写入后自动同步。
- 删除条目时级联删除其独占的 `.bin` / updateInfoFile；被多条引用的共享文件保留。
- 发布前再次校验，`firmware.md5` 不同步则拦截发布；用户只看到发布成功 / 失败。

## 注意事项

- 固件元数据的正确性直接影响线上 App 更新，请谨慎操作。
- 具体的固件数据格式（`firmware.json` 字段、updateInfoFile 结构）与运行、部署说明详见 [`code/README.md`](code/README.md) 及其子目录文档。
