#!/usr/bin/env bash
#
# gen-sub.sh — generate a Clash / mihomo / sing-box compatible subscription
#              生成 Clash / mihomo / sing-box 通用订阅
#
# Edit the CONFIG block below, then run:  ./gen-sub.sh
# 修改下面的配置区后直接运行即可。
#
# The "GPT 专用" group uses https://chatgpt.com/ as its health-check URL, so the
# target site doubles as the probe. Nodes that cannot open ChatGPT are skipped.
# 「GPT 专用」组用 chatgpt.com 本身做健康检查，连不上就自动跳过。

set -eu

# ============================== CONFIG ==============================
VPS_IP="${VPS_IP:-1.2.3.4}"
UUID="${UUID:-00000000-0000-0000-0000-000000000000}"
OUT="${OUT:-./sub.yaml}"

# --- base lines (set ENABLE_* to 0 to skip)  基础线路，置 0 则跳过 ---
ENABLE_HY2=1
HY2_PORT=8443
HY2_PASSWORD="change-me"
HY2_SNI="www.bing.com"

ENABLE_REALITY=1
REALITY_PORT=443
REALITY_SNI="www.microsoft.com"
REALITY_PUBKEY="change-me"
REALITY_SHORTID="change-me"

ENABLE_WS=1
WS_PORT=8443
WS_SNI="hk.local"
WS_PATH="/ray"

ENABLE_ANYTLS=1
ANYTLS_PORT=8445
ANYTLS_PASSWORD="change-me"
ANYTLS_SNI="hk.local"

# cloudflared quick tunnel hostname; empty = skip  隧道域名，留空跳过
CF_TUNNEL_DOMAIN=""

# --- relay lines  中转线路 ---
# Format: "CC|PORT|Label(CN)|Label(EN)"
RELAYS=(
  "SG|20007|新加坡|Singapore"
  "KR|20003|韩国 首尔|Korea Seoul"
  "JP|20002|日本 东京|Japan Tokyo"
  "US|20008|美国 洛杉矶|US Los Angeles"
  "FR|20001|法国 巴黎|France Paris"
  "DE|20005|德国 法兰克福|Germany Frankfurt"
  "NL|20004|荷兰 阿姆斯特丹|Netherlands Amsterdam"
  "CA|20006|加拿大 蒙特利尔|Canada Montreal"
)
# ====================================================================

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
BODY="$TMPD/proxies.yaml"
: > "$BODY"

NAMES=()
RELAY_NAMES=()

add_name() { NAMES+=("$1"); }
add_relay_name() { NAMES+=("$1"); RELAY_NAMES+=("$1"); }

if [ "$ENABLE_HY2" = "1" ]; then
  cat >> "$BODY" <<EOT
  - name: "HK-Hy2 香港直连 最快"
    type: hysteria2
    server: $VPS_IP
    port: $HY2_PORT
    password: $HY2_PASSWORD
    sni: $HY2_SNI
    skip-cert-verify: true
    udp: true
EOT
  add_name "HK-Hy2 香港直连 最快"
fi

if [ "$ENABLE_REALITY" = "1" ]; then
  cat >> "$BODY" <<EOT
  - name: "HK-Reality 香港Vision 抗探测"
    type: vless
    server: $VPS_IP
    port: $REALITY_PORT
    uuid: $UUID
    tls: true
    servername: $REALITY_SNI
    flow: xtls-rprx-vision
    client-fingerprint: chrome
    reality-opts:
      public-key: $REALITY_PUBKEY
      short-id: $REALITY_SHORTID
    udp: true
EOT
  add_name "HK-Reality 香港Vision 抗探测"
fi

if [ "$ENABLE_WS" = "1" ]; then
  cat >> "$BODY" <<EOT
  - name: "HK-WS 香港WS直连 通用"
    type: vless
    server: $VPS_IP
    port: $WS_PORT
    uuid: $UUID
    tls: true
    servername: $WS_SNI
    skip-cert-verify: true
    network: ws
    ws-opts:
      path: $WS_PATH
      headers:
        Host: $WS_SNI
    udp: true
EOT
  add_name "HK-WS 香港WS直连 通用"
fi

if [ "$ENABLE_ANYTLS" = "1" ]; then
  cat >> "$BODY" <<EOT
  - name: "HK-AnyTLS 香港AnyTLS 抗封锁"
    type: anytls
    server: $VPS_IP
    port: $ANYTLS_PORT
    password: $ANYTLS_PASSWORD
    sni: $ANYTLS_SNI
    skip-cert-verify: true
    udp: true
EOT
  add_name "HK-AnyTLS 香港AnyTLS 抗封锁"
fi

if [ -n "$CF_TUNNEL_DOMAIN" ]; then
  cat >> "$BODY" <<EOT
  - name: "HK-CF 香港CF隧道 保命"
    type: vless
    server: $CF_TUNNEL_DOMAIN
    port: 443
    uuid: $UUID
    tls: true
    servername: $CF_TUNNEL_DOMAIN
    network: ws
    ws-opts:
      path: /ray
      headers:
        Host: $CF_TUNNEL_DOMAIN
    udp: true
EOT
  add_name "HK-CF 香港CF隧道 保命"
fi

for r in "${RELAYS[@]}"; do
  IFS='|' read -r cc port zh en <<< "$r"
  name="CFRelay-$cc $zh 中转"
  cat >> "$BODY" <<EOT
  - name: "$name"
    type: vless
    server: $VPS_IP
    port: $port
    uuid: $UUID
    tls: true
    servername: hk.local
    skip-cert-verify: true
    udp: true
EOT
  add_relay_name "$name"
done

# Build quoted, comma-separated lists.
quote_join() {
  local out="" x
  for x in "$@"; do
    [ -n "$out" ] && out="$out, "
    out="$out\"$x\""
  done
  printf '%s' "$out"
}

ALL_Q="$(quote_join "${NAMES[@]}")"
GW_Q="$(quote_join "${RELAY_NAMES[@]}")"

{
  echo "proxies:"
  cat "$BODY"
  cat <<YAML
proxy-groups:
  - name: "手动选择"
    type: select
    proxies: [$ALL_Q]
  - name: "自动选择"
    type: url-test
    proxies: [$ALL_Q]
    url: http://www.gstatic.com/generate_204
    interval: 300
  - name: "GPT 专用"
    type: fallback
    proxies: [$GW_Q]
    url: https://chatgpt.com/
    interval: 300
rules:
  - MATCH,手动选择
YAML
} > "$OUT"

echo "wrote $OUT"
echo "nodes: ${#NAMES[@]}   relays: ${#RELAY_NAMES[@]}"
