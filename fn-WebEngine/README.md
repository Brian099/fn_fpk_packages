# Web站擎（WebEngine）

一站式原生建站中心：一键集成 Nginx/Apache 双引擎、PHP 8.2/8.3/8.4、MariaDB 与 phpMyAdmin，支持 ACME 泛域名证书、域名/端口建站，内置 WordPress、Typecho、ThinkPHP、Discuz 等常见 CMS 伪静态模板一键套用。以独立包用户（`package`）运行，不依赖 root、不使用 systemctl、全程图形化管理。

## 功能

- **双 Web 引擎**：Nginx（默认）+ Apache，按站点选择。
- **PHP 三版本**：8.2 / 8.3 / 8.4 独立开关、扩展管理、参数（memory_limit 等）配置。
- **数据库**：内置 MariaDB + phpMyAdmin 5.2，root 密码可初始化/修改。
- **建站管理**：端口模式 / 域名模式、HTTP/HTTPS、PATH_INFO、静态缓存、HTTP2。
- **伪静态模板**：内置 WordPress、Typecho、ThinkPHP、Laravel、Z-BlogPHP、Discuz X、帝国CMS、Drupal 等常见 CMS 规则，选中即用，Nginx/Apache 双引擎均支持。
- **证书**：lego DNS-01 自动签发/续期（阿里云 DNS、腾讯云 DNSPod）。
- **运维**：运行日志查看、首页资源占用、组件启停。

## 目录结构

```
fn-WebEngine/
├── manifest                 # 应用清单（appname=WebEngine；platform 由拆分脚本写入 x86/arm）
├── config/
│   ├── privilege            # run-as: package
│   └── resource
├── cmd/
│   ├── main                 # 统一编排 start/stop/status
│   └── install_callback     # 安装后初始化
├── wizard/
│   ├── install              # 五页安装向导（Nginx/Apache/MariaDB/PHP/IPv6）
│   └── uninstall
├── app/
│   ├── bin/{x86_64,aarch64}/# 内置组件二进制（nginx/apache/php/mariadb/lego）
│   ├── etc/                 # 配置模板
│   ├── server/              # 管理后端（sites_backend.sh / cert_issue.sh）
│   ├── ui/                  # CGI 网关（index.cgi）与 iframe 配置
│   ├── www/                 # 管理面板前端
│   └── phpmyadmin/          # 内置 phpMyAdmin
├── ICON.PNG / ICON_256.PNG
```

## 端口（安装向导可自定义）

| 端口 | 用途 |
|---|---|
| 28431 | Nginx 默认站点 / 域名站 HTTP |
| 26137 | Apache 默认站点 |
| 29741 | phpMyAdmin |
| 8443 | 域名站 HTTPS |

> 80/443 由系统自用，本应用不占用。MariaDB 已内置为仅本机回环监听（127.0.0.1），不对外、不提供端口配置。
>
> `manifest` 的 `service_port` 使用 `service_port = ${wizard_nginx_port}` 动态声明（需 fnOS ≥ 1.2.1200）：系统启动前检查的是安装向导里实际填写的 Nginx 端口，不再固定检查 8080。

## 打包（拆分 x86 / arm 两个架构包）

源码目录保持一份（架构无关代码共享，仅 `app/bin/{x86_64,aarch64}/` 不同）。用拆分脚本一次性产出两个 fpk：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ..\.tools\build-split.ps1
```

产物：

| 文件 | platform | 说明 |
|---|---|---|
| `WebEngine-x86_64.fpk` | `x86` | 仅内置 x86_64 组件 |
| `WebEngine-aarch64.fpk` | `arm` | 仅内置 aarch64 组件 |

脚本流程：复制源码到临时目录 → 删除另一架构的 `app/bin/<arch>/` → 写入 `platform = x86` 或 `platform = arm` → `fnpack build` → 重命名产物并复制回源码目录。

> 源码 `manifest` 中 `platform` 保留为 `all`（表示该源码同时含两种架构），最终平台值由拆分脚本在打包时写入各自 fpk。不要直接 `fnpack build` 生成 all 单包。

GitHub Actions 工作流（`.github/workflows/build.yml`）已内置上述拆分逻辑：对 `app/bin/` 下存在多个架构目录的应用按架构分别打包，产物命名为 `WebEngine_v<版本>_x86.fpk` / `WebEngine_v<版本>_arm.fpk`，并在 `fnpack.json` 同一版本下分别登记 `x86` / `arm` 两个包。

打包前需确保 `app/bin/{arch}/` 内组件二进制与 `app/phpmyadmin/` 已就位。

## 架构原则

- **应用私有**：所有二进制、配置、pid、数据都在 `TRIM_APPDEST` / `TRIM_PKGETC` / `TRIM_PKGVAR` 下。
- **零 systemctl / 零 dpkg**：运行时直接运行内置二进制。
- **非 root**：以包用户运行，组件 socket/pid/日志全部落到数据目录。
