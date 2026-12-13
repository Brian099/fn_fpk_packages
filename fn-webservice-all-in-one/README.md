# 飞牛建站（webstack）

飞牛原生建站中心：一键集成 Nginx/Apache 双引擎、PHP 8.2/8.3/8.4、MariaDB 与 phpMyAdmin，支持 ACME 泛域名证书、域名/端口建站，内置 WordPress、Typecho、ThinkPHP、Discuz 等常见 CMS 伪静态模板一键套用。以独立包用户（`package`）运行，不依赖 root、不使用 systemctl、全程图形化管理。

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
fn-webservice-all-in-one/
├── manifest                 # 应用清单（platform=all，appname=webstack）
├── config/
│   ├── privilege            # run-as: package
│   └── resource
├── cmd/
│   ├── main                 # 统一编排 start/stop/status
│   └── install_callback     # 安装后初始化
├── wizard/
│   ├── install              # 三步安装向导（Web服务器/PHP/数据库，端口可自定义）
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
| 8080 | Nginx 默认站点 / 域名站 HTTP |
| 8081 | Apache 默认站点 |
| 8082 | phpMyAdmin |
| 8443 | 域名站 HTTPS |
| 13306 | MariaDB |

> 80/443 由飞牛系统自用，本应用不占用。

## 打包

```bash
fnpack build
```

产物为 `webstack.fpk`。打包前需确保 `app/bin/{arch}/` 内组件二进制与 `app/phpmyadmin/` 已就位。

## 架构原则

- **应用私有**：所有二进制、配置、pid、数据都在 `TRIM_APPDEST` / `TRIM_PKGETC` / `TRIM_PKGVAR` 下。
- **零 systemctl / 零 dpkg**：运行时直接运行内置二进制。
- **非 root**：以包用户运行，组件 socket/pid/日志全部落到数据目录。
