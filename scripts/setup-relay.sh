#!/usr/bin/env bash
#
# setup-relay.sh — generate a sing-box relay config that maps N local ports to N ProxyIP egress countries
#                  生成「一个端口 = 一个国家」的 sing-box 中转配置
#
# Usage / 用法:
#   WORKER=myapp.example.workers.dev UUID=xxxxxxxx-... \
#   NODES="us:45.63.62.4 sg:8.219.185.66 de:45.38.190.39" \
#     ./setup-relay.sh
#
# Environment / 环境变量:
#   WORKER     required  Worker hostname                                        Worker 域名
#   UUID       required  VLESS UUID                                             UUID
#   NODES      required  space-separated "cc:proxyip" pairs                     国家:ProxyIP 列表
#   CF_HOST    optional  Cloudflare edge IP, default 104.21.3.31                CF 入口 IP
#   PORT_BASE  optional  first listen port, default 20001                       起始端口
#   OUT_DIR    optional  output dir, default /root/cfrelay                      输出目录
#   CERT_DIR   optional  cert dir, default /root/certs                          证书目录
#   INSTALL    optional  "1" to write and enable the systemd unit               是否写入并启用服务
#
# Notes / 说明:
#   - One inbound per port, each routed to its own outbound. Never share one inbound
#     across countries — the client must be able to pick a country by port.
#     一个端口对应一个出站；不要多个国家共用一个入口，客户端需要靠端口选国家。
#   - Self-signed cert is fine; clients should set skip-cert-verify.
#     自签证书即可，客户端开启 skip-cert-verify。

set -eu

WORKER="${WORKER:-}"
UUID="${UUID:-}"
NODES="${NODES:-}"
CF_HOST="${CF_HOST:-104.21.3.31}"
PORT_BASE="${PORT_BASE:-20001}"
OUT_DIR="${OUT_DIR:-/root/cfrelay}"
CERT_DIR="${CERT_DIR:-/root/certs}"
INSTALL="${INSTALL:-0}"
SB="${SB:-/usr/local/bin/sing-box}"

[ -n "$WORKER" ] || { echo "ERROR: WORKER is required" >&2; exit 1; }
[ -n "$UUID" ]   || { echo "ERROR: UUID is required" >&2; exit 1; }
[ -n "$NODES" ]  || { echo "ERROR: NODES is required (e.g. \"us:1.2.3.4 sg:5.6.7.8\")" >&2; exit 1; }

PY="$(command -v python3 || true)"
[ -n "$PY" ] || { echo "ERROR: python3 not found" >&2; exit 1; }

mkdir -p "$OUT_DIR"

WORKER="$WORKER" UUID="$UUID" NODES="$NODES" CF_HOST="$CF_HOST" \
PORT_BASE="$PORT_BASE" CERT_DIR="$CERT_DIR" OUT_DIR="$OUT_DIR" \
"$PY" <<'PY'
import json, os, sys

worker  = os.environ["WORKER"]
uuid    = os.environ["UUID"]
nodes   = os.environ["NODES"].split()
cf_host = os.environ["CF_HOST"]
base    = int(os.environ["PORT_BASE"])
cert    = os.environ["CERT_DIR"]
out_dir = os.environ["OUT_DIR"]

inbounds, outbounds, rules = [], [], []
for i, item in enumerate(nodes):
    if ":" not in item:
        sys.exit(f"bad NODES entry: {item} (want cc:ip)")
    cc, ip = item.split(":", 1)
    cc = cc.lower()
    port = base + i

    inbounds.append({
        "type": "vless", "tag": f"in-{cc}", "listen": "0.0.0.0", "listen_port": port,
        "users": [{"uuid": uuid}],
        "tls": {"enabled": True,
                "certificate_path": f"{cert}/cert.pem",
                "key_path": f"{cert}/key.pem"},
    })
    outbounds.append({
        "type": "vless", "tag": f"out-{cc}", "server": cf_host, "server_port": 443,
        "uuid": uuid,
        "tls": {"enabled": True, "server_name": worker, "insecure": True},
        "transport": {"type": "ws",
                      "path": f"/proxyip={ip}:443?ed=2560",
                      "headers": {"Host": worker}},
    })
    rules.append({"inbound": [f"in-{cc}"], "outbound": f"out-{cc}"})

cfg = {"log": {"level": "warn", "timestamp": True},
       "inbounds": inbounds, "outbounds": outbounds,
       "route": {"rules": rules}}

path = os.path.join(out_dir, "config.json")
with open(path, "w") as f:
    json.dump(cfg, f, indent=1, ensure_ascii=False)
print(f"wrote {path}  ({len(nodes)} inbounds, ports {base}-{base+len(nodes)-1})")
PY

echo "--- validate ---"
"$SB" check -c "$OUT_DIR/config.json" && echo "CHECK_OK"

if [ "$INSTALL" = "1" ]; then
  cat > /etc/systemd/system/cf-relay.service <<UNIT
[Unit]
Description=Cloudflare relay (multi-country egress)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$SB run -c $OUT_DIR/config.json
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable cf-relay.service
  systemctl restart cf-relay.service
  sleep 2
  echo "service: $(systemctl is-active cf-relay.service)"
  ss -lntp 2>/dev/null | grep -oE ":$PORT_BASE|:$((PORT_BASE+1))" | sort -u | tr '\n' ' ' || true
  echo
fi
