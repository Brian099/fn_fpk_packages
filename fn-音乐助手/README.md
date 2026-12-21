# 飞牛 NAS 原生应用 (FnOS App) 打包说明

本文档记录如何维护与打包 `music-toolkit.fpk` 飞牛官方格式应用包。

## 目录结构

```
音乐助手/
├── README.md          # 本文档
├── package.ps1        # 一键打包脚本
├── 源代码/             # 主程序 Go 源码
└── 飞牛应用/           # fnOS 应用打包目录
    ├── manifest       # 飞牛应用清单文件（版本号、架构、名称、桌面入口等）
    ├── app/
    │   ├── music-toolkit-linux-amd64   # 主程序二进制（由 源代码/ 编译而来）
    │   ├── bin/        # 内置静态依赖二进制（ffmpeg、ffprobe、fpcalc）
    │   └── ui/         # 应用桌面快捷方式及配置
    ├── cmd/            # 生命周期脚本（main、install_init、install_callback 等）
    ├── config/         # 权限与应用配置
    ├── wizard/         # 安装/卸载向导
    ├── ICON.PNG、ICON_256.PNG
    └── music-toolkit.fpk   # 打包产物
```

---

## 本地打包流程 (PowerShell)

在项目根目录下直接运行一键打包脚本：

```powershell
.\package.ps1
```

脚本会自动完成：

1. 在 `源代码/` 编译 Linux AMD64 二进制（无 CGo 纯静态）
2. 复制到 `飞牛应用/app/`
3. 在 `飞牛应用/` 目录调用 `fnpack build`
4. 清理临时产物

> `fnpack.exe` 位于上一级目录（`..\fnpack.exe`）。

执行后，将在 `飞牛应用/` 下生成最新的 `music-toolkit.fpk`，可直接在飞牛 NAS 的【应用中心】->【手动安装】中上传使用。

> 自 2.1.2 起，安装包不再纳入 Git 版本库，改为发布到 GitHub Release 附件：
> `gh release create v<版本> 飞牛应用/music-toolkit.fpk`

---

## 访问入口与登录（统一网关）

从 2.2.0 起，本应用不再开放独立端口，也不再有本地管理员账号：

- 安装后从飞牛桌面「音乐工具箱」入口打开，使用统一网关地址 `/app/music-toolkit`（`type: url`，新标签页打开，不挤在 iframe 里）。
- 访问登录态完全由飞牛统一网关负责：`app/ui/config` 使用 `gatewayPrefix` + `gatewaySocket: app.sock`，Go 程序只监听 `${TRIM_APPDEST}/app.sock`。
- 仅管理员可用：入口 `allUsers=false`，后端还会校验网关传入的 `X-Trim-Isadmin`。
- 系统要求：`os_min_version=1.2.0401`（个人文件授权开放 API 的最低版本；统一网关本身最低 1.1.3100）。
- 网关会保留 `/app/music-toolkit` 前缀并把请求转发到应用 socket；后端会剥离前缀，并给首页注入 `<base>` 与 `window.__APP_BASE__` 供前端拼接 `/api`、`/static` 地址。

## 飞牛音乐关联登录

不再需要输入飞牛 NAS 地址、用户名、密码或安全码，也不再在数据库中保存密码哈希：

1. 用飞牛管理员账号登录系统（即统一网关登录态）。
2. 打开「飞牛音乐」页面，点击「关联飞牛音乐」。
3. 前端先读取同源 Cookie `music-token`（飞牛音乐自己的登录令牌，非 HttpOnly）：
   - 有 → 直接 POST `/api/feiniu/session` 交给后端使用；
   - 没有 → 读取 `/music/api/v1/sys/config` 的 `nasOAuth.clientId`，打开 `/signin?client_id=...&redirect_uri=<origin>/music/oauth/result&app_name=brand.music` 授权窗口，飞牛系统登录态会完成授权并写回 `music-token`。
4. 后端只在内存中保存 token（`feiniu.Client.SetSessionToken`），不保存密码；重启后打开页面会自动重新读取并关联。
5. 若飞牛音乐自身还没有初始化账号，请先在飞牛音乐里完成初始化；如登录态失效，重新点击「关联飞牛音乐」。

## 音乐目录授权（个人授权，各页面均可操作）

`.fpk` 安装后默认没有任何目录访问权限，扫描也无法进行。现在改为**个人授权**：

1. 在格式检查 / 去重 / 无损三个检测页面的目录选择栏点「＋授权」（或顶栏「＋授权目录」）。
2. 系统打开飞牛个人目录选择器（`sdk.pickUserFile({directory:true})`；`type:url` 外部页面会自动走 `openAppAuth` 跳转授权）。
3. 授权结果即时生效、无需重启；所有页面的目录下拉框会自动刷新为已授权目录，可直接选择单个目录或「全部已授权目录」。

机制说明：

- `config/resource` 只声明 `trim.file.userAccess`（个人授权 scope）。
- 后端按网关注入的 `X-Trim-Userid` 调用 `trim.file.getUserAccessibleFolders {uid}`，按用户分别缓存授权目录。
- 后端 `resolveTargetDirs` 只接受当前用户已授权的目录；不再接受任意手动路径，也不再从 `TRIM_DATA_ACCESSIBLE_PATHS` / `MUSIC_DIR` 环境变量兜底。
- 目录选择输入框已改为只读，只能通过选择器授权；如要执行原地改后缀、删除重复、移入回收站等操作，需在个人授权时给足写权限。
- 数据库与输出目录仍在 `TRIM_PKGVAR` 下（`DB_PATH` / `OUTPUT_DIR`），不需要额外文件授权。
- 升级后首次使用需重新点一次「＋授权」：旧版管理员共享授权不会迁移为个人授权。

## 卸载与数据保留

应用数据（AcoustID 声学指纹缓存、格式检测记录、真假无损记录、歌单提取历史）统一保存在应用数据目录 `@appdata/music-toolkit` 下的 `music_toolkit.db`。

卸载时会弹出 `wizard/uninstall` 询问是否删除数据，**默认保留**：

| 选择 | 行为 |
| :--- | :--- |
| 关闭「同时删除应用数据」（默认） | 只卸载程序，保留 `@appdata/music-toolkit`；重新安装后指纹缓存、历史记录还在 |
| 开启「同时删除应用数据」 | 卸载后由 `cmd/uninstall_callback` 删除整个应用数据目录，**不可恢复** |

实现要点：

- `wizard/uninstall` 的 `switch` 字段 `wizard_delete_data` 会以同名环境变量传给生命周期脚本
- `cmd/uninstall_callback` 仅在取值为 `true/1/yes/on` 时才执行删除，并带有安全护栏：`TRIM_PKGVAR` 必须非空、存在且路径匹配 `*/@appdata/*`，否则直接退出，杜绝误删
- 停止进程仍由 `cmd/uninstall_init` 负责，删除动作放在 `uninstall_callback`（程序文件清理之后）
