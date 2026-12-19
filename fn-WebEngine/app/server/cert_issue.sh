#!/bin/bash
# 后台证书签发脚本（由 sites_backend.sh 调用，nohup 后台运行）
# 用法: cert_issue.sh <domain> <provider> <email> <key> <secret>

DOMAIN="$1"; PROVIDER="$2"; EMAIL="$3"; KEY="$4"; SECRET="$5"
DATA_DIR="${TRIM_PKGVAR:-/var/apps/WebEngine/var}"
APP_DIR="${TRIM_APPDEST:-/var/apps/WebEngine/target}"

ARCH=$(uname -m)
case "$ARCH" in aarch64|arm64) ARCH_DIR="aarch64" ;; *) ARCH_DIR="x86_64" ;; esac
LEGO_BIN="$APP_DIR/bin/$ARCH_DIR/lego"
LEGO_PATH="$DATA_DIR/certs"
LOG="$DATA_DIR/lego-$DOMAIN.log"
DONE="$LOG.done"

case "$PROVIDER" in
  alidns) export ALICLOUD_ACCESS_KEY="$KEY"; export ALICLOUD_SECRET_KEY="$SECRET" ;;
  dnspod) export DNSPOD_API_KEY="$KEY" ;;
  cloudflare) export CLOUDFLARE_DNS_API_TOKEN="$SECRET" ;;
esac

: > "$DONE"
echo "开始签发证书: $DOMAIN (provider=$PROVIDER)" > "$LOG"

"$LEGO_BIN" run --path "$LEGO_PATH" --email "$EMAIL" --dns "$PROVIDER" \
  --domains "$DOMAIN" --accept-tos \
  --dns.resolvers "${DNS_RESOLVERS:-223.5.5.5:53}" >> "$LOG" 2>&1
RC=$?

BASE="${DOMAIN#\*.}"
SAN=$(echo "$DOMAIN" | tr '*' '_')
if [ "$RC" -eq 0 ] && [ -f "$LEGO_PATH/certificates/$SAN.crt" ] && [ -f "$LEGO_PATH/certificates/$SAN.key" ]; then
  mkdir -p "$LEGO_PATH/live/$BASE"
  cp "$LEGO_PATH/certificates/$SAN.crt" "$LEGO_PATH/live/$BASE/fullchain.pem"
  cp "$LEGO_PATH/certificates/$SAN.key" "$LEGO_PATH/live/$BASE/privkey.pem"
  chmod 600 "$LEGO_PATH/live/$BASE/privkey.pem"
  echo "RESULT=success" > "$DONE"
  echo "PROVIDER=$PROVIDER" >> "$DONE"
else
  echo "RESULT=failed" > "$DONE"
  echo "PROVIDER=$PROVIDER" >> "$DONE"
fi
echo "签发流程结束" >> "$LOG"
