#!/bin/bash
# Web站擎（WebEngine）管理后端
# 提供组件状态、站点增删改查（Nginx/Apache）、ACME 证书管理（lego）等接口

ACTION="$1"
DATA_DIR="${TRIM_PKGVAR:-/var/apps/WebEngine/var}"
ETC_DIR="${TRIM_PKGETC:-/var/apps/WebEngine/etc}"
APP_DIR="${TRIM_APPDEST:-/var/apps/WebEngine/target}"
SITES_JSON="$DATA_DIR/sites.json"
CERTS_JSON="$DATA_DIR/certs.json"
NGINX_SITES_DIR="$ETC_DIR/sites"
APACHE_VHOSTS_DIR="$ETC_DIR/vhosts"
LEGO_PATH="$DATA_DIR/certs"
CERT_LIVE_DIR="$LEGO_PATH/live"

ARCH=$(uname -m)
case "$ARCH" in aarch64|arm64) ARCH_DIR="aarch64"; LIB_DIR="aarch64-linux-gnu" ;; *) ARCH_DIR="x86_64"; LIB_DIR="x86_64-linux-gnu" ;; esac
NGINX_BIN="$APP_DIR/bin/$ARCH_DIR/nginx/usr/sbin/nginx"
APACHE_BIN="$APP_DIR/bin/$ARCH_DIR/apache/usr/sbin/apache2"
APACHE_LD="$APP_DIR/bin/$ARCH_DIR/apache/usr/lib/$LIB_DIR"
LEGO_BIN="$APP_DIR/bin/$ARCH_DIR/lego"

# 端口配置（由安装向导写入）
if [ -f "$DATA_DIR/ports.conf" ]; then
  # shellcheck disable=SC1090
  . "$DATA_DIR/ports.conf"
fi
NGINX_PORT="${NGINX_PORT:-28431}"
APACHE_PORT="${APACHE_PORT:-26137}"
MARIADB_PORT="${MARIADB_PORT:-13306}"
PMA_PORT="${PMA_PORT:-29741}"
IPV6_ENABLE="${IPV6_ENABLE:-false}"

port_listening() { ss -tln 2>/dev/null | grep -q ":$1 "; }
sock_exists() { [ -S "$1" ]; }
is_on() { case "${1:-false}" in true|1|yes|on) return 0 ;; *) return 1 ;; esac; }

urldecode() {
  local v="$1"
  if command -v python3 >/dev/null 2>&1; then
    python3 -c "import sys,urllib.parse;print(urllib.parse.unquote(sys.argv[1]))" "$v" 2>/dev/null
  else
    printf '%b' "${v//%/\\x}"
  fi
}

read_body() {
  if [ -n "$CONTENT_LENGTH" ] && [ "$CONTENT_LENGTH" -gt 0 ] 2>/dev/null; then
    dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null
  fi
}

body_get() {
  local body="$1" key="$2"
  local v
  v=$(printf '%s\n' "$body" | grep "^${key}=" | head -1 | cut -d= -f2-)
  v="${v%$'\r'}"
  printf '%s' "$v"
}

load_sites() { [ -f "$SITES_JSON" ] && cat "$SITES_JSON" || echo '[]'; }
save_sites() { printf '%s' "$1" > "$SITES_JSON"; }
list_certs() { [ -f "$CERTS_JSON" ] && cat "$CERTS_JSON" || echo '[]'; }
save_certs() { printf '%s' "$1" > "$CERTS_JSON"; }

php_socket() {
  case "$1" in
    8.2|82) echo "$DATA_DIR/php82-fpm.sock" ;;
    8.3|83) echo "$DATA_DIR/php83-fpm.sock" ;;
    8.4|84) echo "$DATA_DIR/php84-fpm.sock" ;;
    *) echo "" ;;
  esac
}

# 取某域名对应的证书（fullchain + privkey），无则返回空
cert_paths_of() {
  local domain="$1" base
  # 1. 精确域名匹配
  if [ -f "$CERT_LIVE_DIR/$domain/fullchain.pem" ] && [ -f "$CERT_LIVE_DIR/$domain/privkey.pem" ]; then
    echo "$CERT_LIVE_DIR/$domain/fullchain.pem $CERT_LIVE_DIR/$domain/privkey.pem"
    return
  fi
  # 2. 通配符匹配：git.giraff.fun → *.giraff.fun → 存于 giraff.fun
  base="${domain#*.}"
  if [ -n "$base" ] && [ "$base" != "$domain" ] \
     && [ -f "$CERT_LIVE_DIR/$base/fullchain.pem" ] && [ -f "$CERT_LIVE_DIR/$base/privkey.pem" ]; then
    echo "$CERT_LIVE_DIR/$base/fullchain.pem $CERT_LIVE_DIR/$base/privkey.pem"
  fi
}

server_name_of() {
  local mode="$1" domain="$2"
  if [ "$mode" = "domain" ] && [ -n "$domain" ]; then echo "$domain"; else echo "_"; fi
}

# 输出站点通用 location（安全/静态缓存/主入口/伪静态/PHP）
gen_nginx_locations() {
  local sock="$1" root="$2" rewrite="$3"
  # 安全：拒绝隐藏文件
  echo '    location ~ /\. { deny all; }'
  # 静态资源缓存
  echo '    location ~* \.(js|css|png|jpe?g|gif|svg|ico|woff2?|ttf|eot|map)$ {'
  echo '        expires 30d;'
  echo '        access_log off;'
  echo '        try_files $uri =404;'
  echo '    }'
  # 主入口 / 伪静态
  if [ -n "$rewrite" ]; then
    echo '    location / {'
    printf '%s\n' "$rewrite" | sed 's/^/        /'
    echo '    }'
  else
    if [ -n "$sock" ]; then
      # 单一入口框架（WordPress/Laravel/ThinkPHP 等）通用前端控制器
      echo '    location / { try_files $uri $uri/ /index.php?$query_string; }'
    else
      echo '    location / { try_files $uri $uri/ =404; }'
    fi
  fi
  # PHP（含 PATH_INFO 支持）
  if [ -n "$sock" ]; then
    echo '    location ~ \.php(/|$) {'
    echo '        fastcgi_split_path_info ^(.+\.php)(/.+)$;'
    echo "        fastcgi_pass unix:$sock;"
    echo '        fastcgi_index index.php;'
    echo "        include $ETC_DIR/fastcgi_params;"
    echo '        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;'
    echo '        fastcgi_param PATH_INFO $fastcgi_path_info;'
    echo '    }'
  fi
}

gen_nginx_block() {
  local mode="$1" domain="$2" ports="$3" php="$4" root="$5" rewrite="$6"
  local sock sname p cert fullchain privkey
  sock=$(php_socket "$php")
  sname=$(server_name_of "$mode" "$domain")

  # 域名模式且证书存在：生成 HTTP（NGINX_PORT）跳转 + 8443 SSL
  if [ "$mode" = "domain" ] && [ -n "$domain" ]; then
    cert=$(cert_paths_of "$domain")
    if [ -n "$cert" ]; then
      fullchain=$(echo "$cert" | awk '{print $1}')
      privkey=$(echo "$cert" | awk '{print $2}')
      # HTTP 跳转
      echo "server {"
      echo "    listen $NGINX_PORT;"
      is_on "$IPV6_ENABLE" && echo "    listen [::]:$NGINX_PORT;"
      echo "    server_name $sname;"
      echo "    return 301 https://\$host:\$server_port\$request_uri;"
      echo "}"
      # HTTPS
      echo "server {"
      echo "    listen 8443 ssl;"
      is_on "$IPV6_ENABLE" && echo "    listen [::]:8443 ssl;"
      echo "    http2 on;"
      echo "    server_name $sname;"
      echo "    ssl_certificate $fullchain;"
      echo "    ssl_certificate_key $privkey;"
      echo "    ssl_protocols TLSv1.2 TLSv1.3;"
      echo "    root \"$root\";"
      echo "    index index.php index.html;"
      gen_nginx_locations "$sock" "$root" "$rewrite"
      echo "}"
      return
    fi
  fi

  # 无证书：按端口生成 HTTP server
  IFS=',' read -ra _ports <<< "$ports"
  for p in "${_ports[@]}"; do
    p=$(echo "$p" | tr -d ' ')
    [ -z "$p" ] && continue
    echo "server {"
    echo "    listen $p;"
    is_on "$IPV6_ENABLE" && echo "    listen [::]:$p;"
    echo "    server_name $sname;"
    echo "    root \"$root\";"
    echo "    index index.php index.html;"
    gen_nginx_locations "$sock" "$root" "$rewrite"
    echo "}"
  done
}

gen_apache_vhost() {
  local mode="$1" domain="$2" ports="$3" php="$4" root="$5" rewrite="$6"
  local sname p
  sname=$(server_name_of "$mode" "$domain")
  IFS=',' read -ra _ports <<< "$ports"
  for p in "${_ports[@]}"; do
    p=$(echo "$p" | tr -d ' ')
    [ -z "$p" ] && continue
    echo "Listen 0.0.0.0:$p"
    is_on "$IPV6_ENABLE" && echo "Listen [::]:$p"
    echo "<VirtualHost *:$p>"
    echo "    ServerName $sname"
    echo "    DocumentRoot $root"
    echo "    <Directory $root>"
    echo "        Options Indexes FollowSymLinks"
    echo "        AllowOverride All"
    echo "        Require all granted"
    if [ -n "$rewrite" ]; then
      printf '%s\n' "$rewrite" | sed 's/^/        /'
    fi
    echo "    </Directory>"
    echo "</VirtualHost>"
  done
}

# 重新生成主配置（nginx.conf / httpd.conf），镜像 cmd/main 的替换逻辑
regenerate_main_configs() {
  local username bindir client_max_body apache_ipv6 nginx_ipv6 pma_ipv6
  username="${TRIM_USERNAME:-$(id -un 2>/dev/null || echo WebEngine)}"
  bindir="$APP_DIR/bin/$ARCH_DIR"
  client_max_body="$(cat "$DATA_DIR/upload-limit.conf" 2>/dev/null || echo 1024M)"

  if is_on "$IPV6_ENABLE"; then
    apache_ipv6="Listen [::]:$APACHE_PORT"
    nginx_ipv6="        listen [::]:$NGINX_PORT default_server;"
    pma_ipv6="        listen [::]:$PMA_PORT;"
  else
    apache_ipv6=""
    nginx_ipv6=""
    pma_ipv6=""
  fi

  sed -e "s|\${TRIM_APPDEST}|$APP_DIR|g" \
      -e "s|\${TRIM_PKGVAR}|$DATA_DIR|g" \
      -e "s|\${TRIM_PKGETC}|$ETC_DIR|g" \
      -e "s|\${TRIM_USERNAME}|$username|g" \
      -e "s|\${TRIM_CLIENT_MAX_BODY}|$client_max_body|g" \
      -e "s|\${TRIM_NGINX_PORT}|$NGINX_PORT|g" \
      -e "s|\${TRIM_APACHE_PORT}|$APACHE_PORT|g" \
      -e "s|\${TRIM_MARIADB_PORT}|$MARIADB_PORT|g" \
      -e "s|\${TRIM_PMA_PORT}|$PMA_PORT|g" \
      -e "s|\${TRIM_APACHE_IPV6_LISTEN}|$apache_ipv6|g" \
      -e "s|\${TRIM_NGINX_IPV6_LISTEN}|$nginx_ipv6|g" \
      -e "s|\${TRIM_PMA_IPV6_LISTEN}|$pma_ipv6|g" \
      "$APP_DIR/etc/nginx.conf.template" > "$ETC_DIR/nginx.conf"

  sed -e "s|\${TRIM_BINDIR}|$bindir|g" \
      -e "s|\${TRIM_PKGVAR}|$DATA_DIR|g" \
      -e "s|\${TRIM_PKGETC}|$ETC_DIR|g" \
      -e "s|\${TRIM_APACHE_PORT}|$APACHE_PORT|g" \
      -e "s|\${TRIM_APACHE_IPV6_LISTEN}|$apache_ipv6|g" \
      "$APP_DIR/etc/httpd.conf.template" > "$ETC_DIR/httpd.conf"
}

regenerate_all() {
  mkdir -p "$NGINX_SITES_DIR" "$APACHE_VHOSTS_DIR"
  rm -f "$NGINX_SITES_DIR"/*.conf "$APACHE_VHOSTS_DIR"/*.conf 2>/dev/null

  local sites row name engine mode domain ports php root enabled
  sites=$(load_sites)
  printf '%s' "$sites" | python3 -c '
import json,sys
try:
    data=json.load(sys.stdin)
except Exception:
    data=[]
for s in data:
    print(json.dumps(s,ensure_ascii=False))
' 2>/dev/null | while IFS= read -r row; do
    [ -z "$row" ] && continue
    name=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('name',''))" 2>/dev/null)
    engine=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('engine','nginx'))" 2>/dev/null)
    mode=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('mode','port'))" 2>/dev/null)
    domain=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('domain',''))" 2>/dev/null)
    ports=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('port',''))" 2>/dev/null)
    php=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('php','-'))" 2>/dev/null)
    root=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('root',''))" 2>/dev/null)
    rewrite=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('rewrite',''))" 2>/dev/null)
    enabled=$(printf '%s' "$row" | python3 -c "import json,sys;print(json.load(sys.stdin).get('enabled',True))" 2>/dev/null)
    [ "$enabled" != "True" ] && [ "$enabled" != "true" ] && continue
    [ -z "$name" ] || [ -z "$root" ] || [ -z "$ports" ] && continue

    if [ "$engine" = "apache" ]; then
      gen_apache_vhost "$mode" "$domain" "$ports" "$php" "$root" "$rewrite" > "$APACHE_VHOSTS_DIR/$name.conf"
    else
      gen_nginx_block "$mode" "$domain" "$ports" "$php" "$root" "$rewrite" > "$NGINX_SITES_DIR/$name.conf"
    fi
  done

  if [ -x "$NGINX_BIN" ]; then
    "$NGINX_BIN" -p "$DATA_DIR/nginx" -c "$ETC_DIR/nginx.conf" -s reload >/dev/null 2>&1
  fi
  # Apache：运行中则始终 reload（含删除最后一个站点时释放端口）；有站点但未运行则启动
  has_apache=$(load_sites | python3 -c "import json,sys;d=json.load(sys.stdin);print('1' if any(s.get('engine')=='apache' and s.get('enabled',True) for s in d) else '0')" 2>/dev/null)
  if [ "$has_apache" = "1" ]; then
    # 有 Apache 站点时自动启用 Apache（更新运行时开关）
    sed -i 's/^ENABLE_APACHE=.*/ENABLE_APACHE=true/' "$DATA_DIR/components.conf" 2>/dev/null
  fi
  if [ -x "$APACHE_BIN" ]; then
    if pgrep -f "$APACHE_BIN" >/dev/null 2>&1; then
      LD_LIBRARY_PATH="$APACHE_LD:$LD_LIBRARY_PATH" "$APACHE_BIN" -f "$ETC_DIR/httpd.conf" -k graceful >/dev/null 2>&1
    elif [ "$has_apache" = "1" ]; then
      LD_LIBRARY_PATH="$APACHE_LD:$LD_LIBRARY_PATH" "$APACHE_BIN" -f "$ETC_DIR/httpd.conf" >/dev/null 2>&1 &
    fi
  fi
}

# ---------------------------------------------------------------
# ACME 证书
# ---------------------------------------------------------------

apply_cert() {
  local body domain provider email key secret
  body=$(read_body)
  domain=$(body_get "$body" domain); domain=$(urldecode "$domain")
  provider=$(body_get "$body" provider)
  email=$(body_get "$body" email); email=$(urldecode "$email")
  key=$(body_get "$body" key); key=$(urldecode "$key")
  secret=$(body_get "$body" secret); secret=$(urldecode "$secret")

  [ -z "$domain" ] && { echo '{"ok":false,"error":"缺少域名"}'; exit 0; }
  [ -z "$provider" ] && { echo '{"ok":false,"error":"缺少 DNS 服务商"}'; exit 0; }
  [ -z "$email" ] && { echo '{"ok":false,"error":"请输入有效邮箱（Lets Encrypt 需要）"}'; exit 0; }
  [ -x "$LEGO_BIN" ] || { echo '{"ok":false,"error":"lego 未安装"}'; exit 0; }

  case "$provider" in
    alidns|dnspod|cloudflare) ;;
    *) echo '{"ok":false,"error":"不支持的服务商"}'; exit 0 ;;
  esac

  # 保存 DNS 凭据
  mkdir -p "$DATA_DIR/secrets"
  printf '{"provider":"%s","key":"%s","secret":"%s"}' "$provider" "$key" "$secret" > "$DATA_DIR/secrets/$provider.json"

  # 后台签发（日志实时写入）
  nohup "$APP_DIR/server/cert_issue.sh" "$domain" "$provider" "$email" "$key" "$secret" \
    >/dev/null 2>&1 &
  echo "{\"ok\":true,\"message\":\"签发已开始\",\"domain\":\"$domain\"}"
}

cert_log() {
  local body domain log done result content base provider expiry certs new_certs
  body=$(read_body)
  domain=$(body_get "$body" domain); domain=$(urldecode "$domain")
  [ -z "$domain" ] && { echo '{"ok":false,"error":"缺少域名"}'; exit 0; }
  log="$DATA_DIR/lego-$domain.log"
  done="$log.done"
  result=""
  provider=""
  if [ -f "$done" ]; then
    result=$(grep -o 'RESULT=[a-z]*' "$done" 2>/dev/null | cut -d= -f2)
    provider=$(grep -o 'PROVIDER=[a-z0-9]*' "$done" 2>/dev/null | cut -d= -f2)
  fi
  content=$(tail -c 4000 "$log" 2>/dev/null)

  # 成功/失败都记录到 certs.json（仅记录一次）
  if [ "$result" = "success" ] || [ "$result" = "failed" ]; then
    base="${domain#\*.}"
    if [ ! -f "$log.recorded" ]; then
      expiry=""
      error=""
      status="$result"
      if [ "$result" = "success" ]; then
        status="issued"
        expiry=$(python3 -c "
import ssl
try:
    c=ssl._ssl._test_decode_cert('$CERT_LIVE_DIR/$base/fullchain.pem')
    print(c.get('notAfter',''))
except Exception:
    print('')
" 2>/dev/null)
      else
        error=$(grep 'ERROR' "$log" 2>/dev/null | tail -1 | sed 's/^[0-9T:+. -]*//' | cut -c1-300)
      fi
      certs=$(list_certs)
      new_certs=$(printf '%s' "$certs" | BASE="$base" PROVIDER="$provider" STATUS="$status" EXPIRY="$expiry" ERROR="$error" python3 -c '
import json, sys, os
s = sys.stdin.read().strip()
data = json.loads(s) if s else []
base = os.environ["BASE"]
provider = os.environ["PROVIDER"]
status = os.environ["STATUS"]
expiry = os.environ["EXPIRY"]
error = os.environ["ERROR"]
data = [c for c in data if c.get("domain") != base]
rec = {"domain": base, "provider": provider, "status": status}
if status == "issued":
    rec["expiry"] = expiry
else:
    rec["error"] = error
data.append(rec)
print(json.dumps(data, ensure_ascii=False))
')
      save_certs "$new_certs"
      if [ "$result" = "success" ]; then
        regenerate_all
        touch "$CERT_LIVE_DIR/$base/.finalized"
      fi
      touch "$log.recorded"
    fi
  fi

  python3 - "$result" "$content" <<'PYEOF'
import json, sys
result = sys.argv[1]
content = sys.argv[2]
done = result in ('success', 'failed')
print(json.dumps({'done': done, 'result': result, 'log': content}, ensure_ascii=False))
PYEOF
}

renew_certs() {
  [ -x "$LEGO_BIN" ] || { echo '{"ok":false,"error":"lego 未安装"}'; exit 0; }
  local log="$DATA_DIR/lego-renew.log"
  : > "$log"
  # 逐证书续期（lego v5 用 run 命令续期）
  list_certs | python3 -c '
import json,sys
try:
    data=json.load(sys.stdin)
except Exception:
    data=[]
for c in data:
    print(c.get("domain",""), c.get("provider",""))
' 2>/dev/null | while IFS=' ' read -r domain provider; do
    [ -z "$domain" ] || [ -z "$provider" ] && continue
    key=$(python3 -c "import json;print(json.load(open('$DATA_DIR/secrets/$provider.json')).get('key',''))" 2>/dev/null)
    secret=$(python3 -c "import json;print(json.load(open('$DATA_DIR/secrets/$provider.json')).get('secret',''))" 2>/dev/null)
    case "$provider" in
      alidns) export ALICLOUD_ACCESS_KEY="$key"; export ALICLOUD_SECRET_KEY="$secret" ;;
      dnspod) export DNSPOD_API_KEY="$key" ;;
      cloudflare) export CLOUDFLARE_DNS_API_TOKEN="$secret" ;;
    esac
    "$LEGO_BIN" run --path "$LEGO_PATH" --dns "$provider" --domains "$domain" --accept-tos >>"$log" 2>&1
  done
  echo '{"ok":true,"message":"续期完成"}'
}

# ---------------------------------------------------------------
# 动作分发
# ---------------------------------------------------------------

# 读取组件开关配置
comp_get() {
  grep "^${1}=" "$DATA_DIR/components.conf" 2>/dev/null | tail -1 | cut -d= -f2
}

# 应用 PHP 版本开关（启动/停止对应 php-fpm）
apply_php_state() {
  local v="$1" state="$2" dot bin conf pid sock
  dot="8.${v#8}"
  bin="$APP_DIR/bin/$ARCH_DIR/php$v/usr/sbin/php-fpm$dot"
  conf="$ETC_DIR/php$v-fpm.conf"
  pid="$DATA_DIR/php$v-fpm.pid"
  sock="$DATA_DIR/php$v-fpm.sock"
  if is_on "$state"; then
    if [ ! -S "$sock" ] && [ -x "$bin" ] && [ -f "$conf" ]; then
      rm -f "$sock" 2>/dev/null
      "$bin" -y "$conf" -c "$ETC_DIR/php-ini/php$v" -g "$pid" >> "$DATA_DIR/php$v-fpm.log" 2>&1 &
    fi
  else
    [ -f "$pid" ] && kill "$(cat "$pid" 2>/dev/null)" 2>/dev/null
    sleep 1
    [ -f "$pid" ] && kill -9 "$(cat "$pid" 2>/dev/null)" 2>/dev/null
    rm -f "$pid" "$sock" 2>/dev/null
  fi
}

# PHP 扩展/参数管理
PHP_EXT_DEFAULT="mysqlnd pdo mysqli pdo_mysql pdo_sqlite sqlite3 gd curl mbstring intl zip exif fileinfo opcache bcmath bz2 calendar ctype dom iconv tokenizer xml xmlreader xmlwriter simplexml phar posix sockets"

php_config_get() { [ -f "$DATA_DIR/php-config.json" ] && cat "$DATA_DIR/php-config.json" || echo '{}'; }

php_config_save() { printf '%s' "$1" > "$DATA_DIR/php-config.json"; }

php_config_get_ext() {
  local ver="$1" key="php$1" v
  v=$(printf '%s' "$(php_config_get)" | python3 -c "import json,sys;print(' '.join(json.load(sys.stdin).get('$key',{}).get('extensions',[])))" 2>/dev/null)
  [ -z "$v" ] && v="$PHP_EXT_DEFAULT"
  echo "$v"
}

php_config_get_ini() {
  local ver="$1" key="$2" def="$3" k="php$1" v
  v=$(printf '%s' "$(php_config_get)" | python3 -c "import json,sys;print(json.load(sys.stdin).get('$k',{}).get('ini',{}).get('$key','$def'))" 2>/dev/null)
  [ -z "$v" ] && v="$def"
  echo "$v"
}

gen_php_ini_all() {
  local ext_list memory upload post maxtime v apiver inidir inifile
  for v in 82 83 84; do
    ext_list=$(php_config_get_ext "$v")
    memory=$(php_config_get_ini "$v" memory_limit 256M)
    upload=$(php_config_get_ini "$v" upload_max_filesize 1024M)
    post=$(php_config_get_ini "$v" post_max_size 1024M)
    maxtime=$(php_config_get_ini "$v" max_execution_time 300)
    case $v in 82) apiver=20220829 ;; 83) apiver=20230831 ;; 84) apiver=20240924 ;; esac
    inidir="$ETC_DIR/php-ini/php$v"
    inifile="$inidir/php.ini"
    mkdir -p "$inidir"
    mkdir -p "$DATA_DIR/tmp" "$DATA_DIR/sessions" 2>/dev/null
    {
      echo "extension_dir = $APP_DIR/bin/$ARCH_DIR/php$v/usr/lib/php/$apiver"
      # 依赖优先：mysqlnd / pdo 必须最先加载
      echo "extension = mysqlnd"
      echo "extension = pdo"
      for ext in $ext_list; do
        [ "$ext" = "mysqlnd" ] || [ "$ext" = "pdo" ] && continue
        if [ "$ext" = "opcache" ]; then
          echo "zend_extension = opcache"
        else
          echo "extension = $ext"
        fi
      done
      echo ""
      echo "memory_limit = $memory"
      echo "mysqli.default_socket = $DATA_DIR/mariadb.sock"
      echo "pdo_mysql.default_socket = $DATA_DIR/mariadb.sock"
      echo "upload_max_filesize = $upload"
      echo "post_max_size = $post"
      echo "max_execution_time = $maxtime"
      echo "max_input_time = 300"
      echo "date.timezone = Asia/Shanghai"
      echo "upload_tmp_dir = $DATA_DIR/tmp"
      echo "session.save_path = $DATA_DIR/sessions"
      echo "display_errors = Off"
      echo "log_errors = On"
    } > "$inifile"
  done
}

reload_php_fpm() {
  local v state
  for v in 82 83 84; do
    state=$(comp_get "ENABLE_PHP$v")
    is_on "$state" || continue
    apply_php_state "$v" false
    sleep 1
    apply_php_state "$v" true
  done
}

case "$ACTION" in
  nginx-status)
    echo "{\"installed\":true,\"running\":$(port_listening "$NGINX_PORT" && echo true || echo false),\"version\":\"1.30.1\",\"config_exists\":$([ -f "$ETC_DIR/nginx.conf" ] && echo true || echo false)}"
    ;;
  apache-status)
    echo "{\"installed\":true,\"running\":$(port_listening "$APACHE_PORT" && echo true || echo false),\"version\":\"2.4.62\",\"config_exists\":$([ -f "$ETC_DIR/httpd.conf" ] && echo true || echo false),\"default_site_enabled\":false}"
    ;;
  php-status)
    echo "{\"installed\":true,\"versions\":[{\"version\":\"8.2\",\"running\":$(sock_exists "$DATA_DIR/php82-fpm.sock" && echo true || echo false)},{\"version\":\"8.3\",\"running\":$(sock_exists "$DATA_DIR/php83-fpm.sock" && echo true || echo false)},{\"version\":\"8.4\",\"running\":$(sock_exists "$DATA_DIR/php84-fpm.sock" && echo true || echo false)}]}"
    ;;
  php-settings)
    php82=$(comp_get ENABLE_PHP82); [ -z "$php82" ] && php82=true
    php83=$(comp_get ENABLE_PHP83); [ -z "$php83" ] && php83=true
    php84=$(comp_get ENABLE_PHP84); [ -z "$php84" ] && php84=true
    echo "{\"php82\":$php82,\"php83\":$php83,\"php84\":$php84}"
    ;;
  php-settings-set)
    body=$(read_body)
    php82=$(body_get "$body" php82); [ -z "$php82" ] && php82=true
    php83=$(body_get "$body" php83); [ -z "$php83" ] && php83=true
    php84=$(body_get "$body" php84); [ -z "$php84" ] && php84=true
    # 保留 ENABLE_NGINX / ENABLE_APACHE / ENABLE_MARIADB，避免覆盖丢失
    nginx=$(comp_get ENABLE_NGINX)
    apache=$(comp_get ENABLE_APACHE); [ -z "$apache" ] && apache=true
    mariadb=$(comp_get ENABLE_MARIADB)
    {
      [ -n "$nginx" ] && printf 'ENABLE_NGINX=%s\n' "$nginx"
      printf 'ENABLE_APACHE=%s\n' "$apache"
      [ -n "$mariadb" ] && printf 'ENABLE_MARIADB=%s\n' "$mariadb"
      printf 'ENABLE_PHP82=%s\nENABLE_PHP83=%s\nENABLE_PHP84=%s\n' "$php82" "$php83" "$php84"
    } > "$DATA_DIR/components.conf"
    apply_php_state 82 "$php82"
    apply_php_state 83 "$php83"
    apply_php_state 84 "$php84"
    echo '{"ok":true,"message":"已更新"}'
    ;;
  php-ext-list)
    body=$(read_body)
    ver=$(body_get "$body" version); [ -z "$ver" ] && ver=82
    case $ver in 82) apiver=20220829 ;; 83) apiver=20230831 ;; 84) apiver=20240924 ;; *) apiver=20220829 ;; esac
    available=$(ls "$APP_DIR/bin/$ARCH_DIR/php$ver/usr/lib/php/$apiver" 2>/dev/null | sed 's/\.so$//' | sort | tr '\n' ' ')
    enabled=$(php_config_get_ext "$ver")
    python3 - "$available" "$enabled" <<'PYEOF'
import json, sys
available = sys.argv[1].split()
enabled = set(sys.argv[2].split())
print(json.dumps({"available": available, "enabled": list(enabled)}, ensure_ascii=False))
PYEOF
    ;;
  php-ext-set)
    body=$(read_body)
    ver=$(body_get "$body" version); [ -z "$ver" ] && ver=82
    ext=$(body_get "$body" ext)
    en=$(body_get "$body" enabled)
    cur=$(php_config_get_ext "$ver")
    cfg=$(php_config_get)
    newcfg=$(printf '%s' "$cfg" | VER="php$ver" EXT="$ext" EN="$en" CUR="$cur" python3 -c '
import json, sys, os
s = sys.stdin.read().strip()
d = json.loads(s) if s else {}
ver = os.environ["VER"]
ext = os.environ["EXT"]
en = os.environ["EN"] == "true"
cur = os.environ["CUR"].split()
if en and ext not in cur:
    cur.append(ext)
if not en and ext in cur:
    cur.remove(ext)
d.setdefault(ver, {})["extensions"] = cur
print(json.dumps(d, ensure_ascii=False))
')
    php_config_save "$newcfg"
    gen_php_ini_all
    reload_php_fpm
    echo '{"ok":true,"message":"已更新"}'
    ;;
  php-ext-set-all)
    body=$(read_body)
    ver=$(body_get "$body" version); [ -z "$ver" ] && ver=82
    exts=$(body_get "$body" exts)
    cfg=$(php_config_get)
    newcfg=$(printf '%s' "$cfg" | VER="php$ver" EXTS="$exts" python3 -c '
import json, sys, os
s = sys.stdin.read().strip()
d = json.loads(s) if s else {}
ver = os.environ["VER"]
exts = [e for e in os.environ["EXTS"].split(",") if e.strip()]
d.setdefault(ver, {})["extensions"] = exts
print(json.dumps(d, ensure_ascii=False))
')
    php_config_save "$newcfg"
    gen_php_ini_all
    reload_php_fpm
    echo '{"ok":true,"message":"已保存"}'
    ;;
  php-ini-get)
    body=$(read_body)
    ver=$(body_get "$body" version); [ -z "$ver" ] && ver=82
    printf '{"memory_limit":"%s","upload_max_filesize":"%s","post_max_size":"%s","max_execution_time":"%s"}' \
      "$(php_config_get_ini "$ver" memory_limit 256M)" \
      "$(php_config_get_ini "$ver" upload_max_filesize 1024M)" \
      "$(php_config_get_ini "$ver" post_max_size 1024M)" \
      "$(php_config_get_ini "$ver" max_execution_time 300)"
    ;;
  php-ini-set)
    body=$(read_body)
    ver=$(body_get "$body" version); [ -z "$ver" ] && ver=82
    memory=$(body_get "$body" memory_limit); upload=$(body_get "$body" upload_max_filesize)
    post=$(body_get "$body" post_max_size); maxtime=$(body_get "$body" max_execution_time)
    cfg=$(php_config_get)
    newcfg=$(printf '%s' "$cfg" | VER="php$ver" MEM="$memory" UPL="$upload" POST="$post" MT="$maxtime" python3 -c '
import json, sys, os
s = sys.stdin.read().strip()
d = json.loads(s) if s else {}
ver = os.environ["VER"]
ini = d.get(ver, {}).get("ini", {})
for k, ek in [("memory_limit","MEM"),("upload_max_filesize","UPL"),("post_max_size","POST"),("max_execution_time","MT")]:
    v = os.environ[ek]
    if v:
        ini[k] = v
d.setdefault(ver, {})["ini"] = ini
print(json.dumps(d, ensure_ascii=False))
')
    php_config_save "$newcfg"
    gen_php_ini_all
    reload_php_fpm
    echo '{"ok":true,"message":"已更新"}'
    ;;
  check-db-status)
    dbstatus="stopped"
    port_listening "$MARIADB_PORT" && dbstatus="running"
    echo "{\"ok\":true,\"pma_port\":\"$PMA_PORT\",\"databases\":[{\"name\":\"mariadb\",\"type\":\"system\",\"status\":\"$dbstatus\"}]}"
    ;;
  db-init)
    body=$(read_body)
    password=$(body_get "$body" password); password=$(urldecode "$password")
    old_password=$(body_get "$body" old_password); old_password=$(urldecode "$old_password")
    [ -z "$password" ] && { echo '{"ok":false,"error":"缺少新密码"}'; exit 0; }
    password=$(printf '%s' "$password" | sed "s/'/''/g")
    old_password=$(printf '%s' "$old_password" | sed "s/'/''/g")
    MARIADB_BIN="$APP_DIR/bin/$ARCH_DIR/mariadb/usr/bin/mariadb"
    SQL="ALTER USER 'root'@'localhost' IDENTIFIED BY '$password'; ALTER USER 'root'@'127.0.0.1' IDENTIFIED BY '$password'; FLUSH PRIVILEGES;"
    if [ -n "$old_password" ]; then
      "$MARIADB_BIN" --socket="$DATA_DIR/mariadb.sock" -u root -p"$old_password" -e "$SQL" >/dev/null 2>&1
    else
      "$MARIADB_BIN" --socket="$DATA_DIR/mariadb.sock" -u root -e "$SQL" >/dev/null 2>&1
    fi
    if [ $? -eq 0 ]; then
      echo '{"ok":true,"message":"root 密码已设置"}'
    else
      echo '{"ok":false,"error":"设置失败，旧密码可能不正确"}'
    fi
    ;;
  get-web-server-settings)
    echo '{"ok":true,"type":"nginx"}'
    ;;
  set-web-server-type)
    echo '{"ok":true,"message":"ok"}'
    ;;
  list-sites-json)
    # 动态检测目录权限异常：只检查站点内容子目录（不含根目录自身），
    # 目录 POSIX 权限位最后一位为 0（如 0000 / 700 / 750）视为异常。
    # 根目录自身即使 700/0000 也由 trimacl 保证访问，不影响安装，故忽略，避免误判。
    sites=$(load_sites)
    printf '%s' "$sites" | python3 -c '
import json, sys, subprocess
data = json.load(sys.stdin)
for s in data:
    root = s.get("root", "")
    warn = False
    if root:
        try:
            r = subprocess.run(
                ["sh", "-c", "find \"$0\" -mindepth 1 -maxdepth 3 -type d 2>/dev/null | while IFS= read -r d; do stat -c \"%a\" \"$d\"; done", root],
                capture_output=True, text=True, timeout=8)
            for line in r.stdout.splitlines():
                line = line.strip()
                if line and line.endswith("0"):
                    warn = True
                    break
        except Exception:
            warn = False
    s["perm_warning"] = warn
print(json.dumps(data, ensure_ascii=False))
'
    ;;
  list-proxies)
    echo '[]'
    ;;
  list-certs)
    list_certs
    ;;
  apply-cert)
    apply_cert
    ;;
  cert-log)
    cert_log
    ;;
  cert-check)
    body=$(read_body)
    domain=$(body_get "$body" domain); domain=$(urldecode "$domain")
    if [ -n "$(cert_paths_of "$domain")" ]; then
      echo "{\"ok\":true,\"has_cert\":true}"
    else
      echo "{\"ok\":true,\"has_cert\":false}"
    fi
    ;;
  renew-certs)
    renew_certs
    ;;
  create-site)
    body=$(read_body)
    name=$(body_get "$body" name); name=$(urldecode "$name")
    root=$(body_get "$body" root)
    mode=$(body_get "$body" mode); [ -z "$mode" ] && mode="port"
    ws_type=$(body_get "$body" ws_type); [ -z "$ws_type" ] && ws_type="nginx"
    use_http=$(body_get "$body" use_http)
    use_https=$(body_get "$body" use_https)
    port=$(body_get "$body" port)
    port_https=$(body_get "$body" port_https)
    domain=$(body_get "$body" domain); domain=$(urldecode "$domain")
    php=$(body_get "$body" php_version); [ -z "$php" ] || [ "$php" = "-" ] && php="-"
    rewrite=$(body_get "$body" rewrite); rewrite=$(urldecode "$rewrite")
    [ -z "$name" ] && { echo '{"ok":false,"error":"缺少网站名称"}'; exit 0; }
    [ -z "$root" ] && { echo '{"ok":false,"error":"缺少根目录"}'; exit 0; }
    ports=""
    if [ "$mode" = "domain" ]; then
      ports="$NGINX_PORT,8443"
    else
      is_on "$use_http" && ports="$port"
      is_on "$use_https" && { [ -n "$ports" ] && ports="$ports,"; ports="$ports$port_https"; }
    fi
    [ -z "$ports" ] && ports="80"
    # 端口占用检查（仅端口模式；域名模式使用固定端口由系统层校验）
    if [ "$mode" = "port" ]; then
      for _p in "$port" "$port_https"; do
        [ -z "$_p" ] && continue
        if port_listening "$_p"; then
          echo "{\"ok\":false,\"error\":\"端口 $_p 已被占用，请更换\"}"
          exit 0
        fi
      done
    fi
    is_ssl=False
    is_on "$use_https" && is_ssl=True
    sites=$(load_sites)
    new_sites=$(printf '%s' "$sites" | NAME="$name" WS="$ws_type" MODE="$mode" DOMAIN="$domain" PORTS="$ports" PHP="$php" ROOT="$root" REWRITE="$rewrite" SSL="$is_ssl" python3 -c '
import json, sys, os
s = sys.stdin.read().strip()
data = json.loads(s) if s else []
name = os.environ["NAME"]
data = [x for x in data if x.get("name") != name]
data.append({
  "name": name,
  "engine": os.environ["WS"],
  "mode": os.environ["MODE"],
  "domain": os.environ["DOMAIN"],
  "port": os.environ["PORTS"],
  "php": os.environ["PHP"],
  "root": os.environ["ROOT"],
  "rewrite": os.environ["REWRITE"],
  "enabled": True,
  "is_ssl": os.environ["SSL"] == "True"
})
print(json.dumps(data, ensure_ascii=False))
')
    save_sites "$new_sites"
    regenerate_all
    echo '{"ok":true,"message":"创建成功"}'
    ;;
  delete-site)
    body=$(read_body)
    name=$(body_get "$body" name); name=$(urldecode "$name")
    sites=$(load_sites)
    new_sites=$(printf '%s' "$sites" | python3 -c "
import json,sys
data=json.load(sys.stdin)
data=[s for s in data if s.get('name')!='$name']
print(json.dumps(data,ensure_ascii=False))
")
    save_sites "$new_sites"
    regenerate_all
    echo '{"ok":true,"message":"删除成功"}'
    ;;
  enable-site|disable-site)
    body=$(read_body)
    name=$(body_get "$body" name); name=$(urldecode "$name")
    flag=$([ "$ACTION" = "enable-site" ] && echo True || echo False)
    sites=$(load_sites)
    new_sites=$(printf '%s' "$sites" | python3 -c "
import json,sys
data=json.load(sys.stdin)
for s in data:
    if s.get('name')=='$name':
        s['enabled']=$flag
print(json.dumps(data,ensure_ascii=False))
")
    save_sites "$new_sites"
    regenerate_all
    echo '{"ok":true,"message":"ok"}'
    ;;
  update-site-port)
    body=$(read_body)
    name=$(body_get "$body" name); name=$(urldecode "$name")
    port=$(body_get "$body" port)
    port_https=$(body_get "$body" port_https)
    ports="$port"; [ -n "$port_https" ] && ports="$port,$port_https"
    # 端口占用检查（排除该站点当前占用的旧端口）
    old_ports=$(printf '%s' "$(load_sites)" | python3 -c "import json,sys;d=json.load(sys.stdin);print(next((s.get('port','') for s in d if s.get('name')==sys.argv[1]),''))" "$name" 2>/dev/null)
    for _p in "$port" "$port_https"; do
      [ -z "$_p" ] && continue
      if printf '%s' "$old_ports" | tr ',' '\n' | grep -qx "$_p"; then continue; fi
      if port_listening "$_p"; then
        echo "{\"ok\":false,\"error\":\"端口 $_p 已被占用，请更换\"}"
        exit 0
      fi
    done
    sites=$(load_sites)
    new_sites=$(printf '%s' "$sites" | python3 -c "
import json,sys
name=sys.argv[1]; ports=sys.argv[2]
data=json.load(sys.stdin)
found=False
for s in data:
    if s.get('name')==name:
        s['port']=ports
        found=True
        break
if not found:
    sys.exit(2)
print(json.dumps(data,ensure_ascii=False))
" "$name" "$ports")
    rc=$?
    if [ $rc -ne 0 ]; then
      echo '{"ok":false,"error":"未找到对应站点，端口未修改"}'
    else
      save_sites "$new_sites"
      regenerate_all
      echo '{"ok":true,"message":"修改成功"}'
    fi
    ;;
  fix-permissions)
    body=$(read_body)
    name=$(body_get "$body" name); name=$(urldecode "$name")
    root=$(printf '%s' "$(load_sites)" | python3 -c "
import json,sys
data=json.load(sys.stdin)
for s in data:
    if s.get('name')=='$name':
        print(s.get('root','')); break
" 2>/dev/null)
    [ -z "$root" ] && { echo '{"ok":false,"error":"站点不存在"}'; exit 0; }
    [ -d "$root" ] || { echo '{"ok":false,"error":"网站目录不存在"}'; exit 0; }
    # 在同一父目录建临时目录（同文件系统，mv 即时）→ 复制换属主 → chmod → 删除原目录 → 改名为原路径
    parent=$(dirname "$root")
    tmp=$(mktemp -d "$parent/.permfix.XXXXXX")
    cp -a "$root/." "$tmp/" 2>/dev/null
    find "$tmp" -type d -exec chmod 755 {} \; 2>/dev/null
    find "$tmp" -type f -exec chmod 644 {} \; 2>/dev/null
    rm -rf "$root" 2>/dev/null
    mv "$tmp" "$root" 2>/dev/null
    echo '{"ok":true,"message":"权限已修复"}'
    ;;
  extract-archive)
    body=$(read_body)
    archive=$(body_get "$body" archive); archive=$(urldecode "$archive")
    root=$(body_get "$body" root); root=$(urldecode "$root")
    [ -z "$archive" ] && { echo '{"ok":false,"error":"缺少压缩包路径"}'; exit 0; }
    [ -z "$root" ] && { echo '{"ok":false,"error":"缺少网站目录"}'; exit 0; }
    [ -f "$archive" ] || { echo '{"ok":false,"error":"压缩包不存在"}'; exit 0; }
    mkdir -p "$root" 2>/dev/null
    # 复制压缩包到网站目录（保留原压缩包）
    cp "$archive" "$root/" 2>/dev/null
    # 解压到临时目录，用于平铺处理（去掉可能存在的单一顶层目录）
    tmp=$(mktemp -d)
    case "$archive" in
      *.zip) unzip -q -o "$archive" -d "$tmp" 2>&1 ;;
      *.tar.gz|*.tgz) tar -xzf "$archive" -C "$tmp" 2>&1 ;;
      *) rm -rf "$tmp"; echo '{"ok":false,"error":"仅支持 .zip / .tar.gz 格式"}'; exit 0 ;;
    esac
    # 平铺：若解压后只有一个顶层目录，则取该目录内容；否则取全部内容
    top=$(ls -A "$tmp" 2>/dev/null | head -1)
    top_cnt=$(ls -A "$tmp" 2>/dev/null | wc -l)
    if [ "$top_cnt" = "1" ] && [ -d "$tmp/$top" ]; then
      cp -a "$tmp/$top/." "$root/" 2>/dev/null
    else
      cp -a "$tmp/." "$root/" 2>/dev/null
    fi
    rm -rf "$tmp"
    # 修正权限：目录 755，文件 644（解压后文件属主为 WebEngine，可 chmod）
    find "$root" -type d -exec chmod 755 {} \; 2>/dev/null
    find "$root" -type f -exec chmod 644 {} \; 2>/dev/null
    echo '{"ok":true,"message":"解压完成，权限已修正"}'
    ;;
  get-upload-limit)
    limit=$(cat "$DATA_DIR/upload-limit.conf" 2>/dev/null || echo "1024M")
    echo "{\"ok\":true,\"limit\":\"$limit\"}"
    ;;
  set-upload-limit)
    body=$(read_body)
    limit=$(body_get "$body" limit); limit=$(urldecode "$limit")
    [ -z "$limit" ] && limit="1024M"
    printf '%s' "$limit" > "$DATA_DIR/upload-limit.conf"
    # 更新已生成的 nginx.conf 的 client_max_body_size 并 reload
    if [ -f "$ETC_DIR/nginx.conf" ]; then
      sed -i "s|client_max_body_size [^;]*;|client_max_body_size $limit;|" "$ETC_DIR/nginx.conf"
    fi
    if [ -x "$NGINX_BIN" ]; then
      "$NGINX_BIN" -p "$DATA_DIR/nginx" -c "$ETC_DIR/nginx.conf" -s reload >/dev/null 2>&1
    fi
    echo '{"ok":true,"message":"已保存"}'
    ;;
  get-ipv6)
    [ -f "$DATA_DIR/ports.conf" ] && . "$DATA_DIR/ports.conf"
    IPV6_ENABLE="${IPV6_ENABLE:-false}"
    echo "{\"ok\":true,\"ipv6_enable\":$(is_on "$IPV6_ENABLE" && echo true || echo false)}"
    ;;
  set-ipv6)
    body=$(read_body)
    val=$(body_get "$body" ipv6_enable)
    new=false; [ "$val" = "true" ] && new=true
    # 仅更新 IPV6_ENABLE 行，保留其它端口配置
    [ -f "$DATA_DIR/ports.conf" ] && sed -i "/^IPV6_ENABLE=/d" "$DATA_DIR/ports.conf"
    echo "IPV6_ENABLE=$new" >> "$DATA_DIR/ports.conf"
    IPV6_ENABLE="$new"
    regenerate_main_configs
    regenerate_all
    echo '{"ok":true,"message":"已保存并生效"}'
    ;;
  get-install-log)
    echo '{"ok":true,"log":""}'
    ;;
  web-server-restart)
    regenerate_all
    echo '{"ok":true,"message":"已重启"}'
    ;;
  install-db)
    echo '{"ok":false,"error":"数据库已内置，无需安装"}'
    ;;
  list-logs)
    logs=""
    for f in "$DATA_DIR"/*.log "$DATA_DIR"/nginx/*.log "$DATA_DIR"/certs/*.log; do
      [ -f "$f" ] || continue
      base=$(basename "$f")
      size=$(stat -c %s "$f" 2>/dev/null || echo 0)
      logs="$logs{\"name\":\"$base\",\"size\":$size},"
    done
    logs="${logs%,}"
    echo "{\"ok\":true,\"logs\":[$logs]}"
    ;;
  get-log)
    body=$(read_body)
    name=$(body_get "$body" name)
    case "$name" in
      */*) echo '{"ok":false,"error":"非法文件名"}'; exit 0 ;;
    esac
    f="$DATA_DIR/$name"
    [ -f "$f" ] || f="$DATA_DIR/nginx/$name"
    [ -f "$f" ] || f="$DATA_DIR/certs/$name"
    [ -f "$f" ] || { echo '{"ok":false,"error":"日志不存在"}'; exit 0; }
    python3 -c '
import json, sys
f = sys.argv[1]
lines = open(f, errors="replace").read().splitlines()[-500:]
print(json.dumps({"ok": True, "name": f, "content": "\n".join(lines)}, ensure_ascii=False))
' "$f"
    ;;
  resource-usage)
    sites_count=$(load_sites | python3 -c "import json,sys;d=json.load(sys.stdin);print(len(d))" 2>/dev/null || echo 0)
    load=$(cat /proc/loadavg 2>/dev/null | awk '{print $1" "$2" "$3}')
    mem_total=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')
    mem_used=$(free -m 2>/dev/null | awk '/^Mem:/{print $3}')
    disk=$(du -sh "$DATA_DIR" 2>/dev/null | awk '{print $1}')
    roots=""
    for f in nginx.pid apache.pid mariadb.pid php82-fpm.pid php83-fpm.pid php84-fpm.pid; do
      if [ -f "$DATA_DIR/$f" ]; then
        roots="$roots $(cat "$DATA_DIR/$f" 2>/dev/null | tr -dc '0-9')"
      fi
    done
    comp_mem=$(ps -eo pid=,ppid=,comm=,rss= 2>/dev/null | awk -v roots="$roots" '
BEGIN {
  n=split(roots, rr, " ");
  for (i=1; i<=n; i++) if (rr[i] ~ /^[0-9]+$/) ROOT[rr[i]]=1;
}
{
  pid=$1; ppid=$2; comm=$3; rss=$4;
  P[pid]=ppid; C[pid]=comm; R[pid]=rss;
}
END {
  for (pid in P) {
    cur=pid;
    while (cur in P && cur != 0) {
      if (cur in ROOT) { APP[pid]=1; break; }
      cur=P[cur];
    }
  }
  n=a=m=ph=0;
  for (pid in APP) {
    c=C[pid];
    if (c ~ /^nginx/) n+=R[pid];
    else if (c ~ /^apache2/) a+=R[pid];
    else if (c ~ /^mariadbd/) m+=R[pid];
    else if (c ~ /^php-fpm/) ph+=R[pid];
  }
  printf "%.0f,%.0f,%.0f,%.0f", n/1024, a/1024, m/1024, ph/1024;
}
')
    echo "{\"ok\":true,\"sites\":$sites_count,\"load\":\"$load\",\"mem_total\":${mem_total:-0},\"mem_used\":${mem_used:-0},\"disk\":\"$disk\",\"comp_mem\":\"$comp_mem\"}"
    ;;
  *)
    echo '{"ok":false,"error":"unknown action"}'
    ;;
esac
