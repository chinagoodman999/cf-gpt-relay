#!/usr/bin/env bash
#
# probe-proxyip.sh — test a batch of ProxyIPs for exit country and ChatGPT reachability
#                    批量测试 ProxyIP 的出口国家与 ChatGPT 可达性
#
# Usage / 用法:
#   WORKER=myapp.example.workers.dev UUID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
#     ./probe-proxyip.sh 1.2.3.4 5.6.7.8 9.10.11.12
#
# Environment / 环境变量:
#   WORKER     required  Worker hostname (path/Host header)         Worker 域名
#   UUID       required  VLESS UUID configured on the Worker         Worker 上的 UUID
#   CF_HOST    optional  Cloudflare edge IP, default 104.21.3.31     直连用的 CF IP
#   BATCH      optional  concurrency, default 4                      并发数
#   PORT_BASE  optional  first local socks port, default 19800       起始本地端口
#   SB         optional  sing-box binary, default /usr/local/bin/sing-box
#
# Output / 输出:
#   <ip>|loc=<CC>|colo=<FACILITY>|gpt=<HTTP_STATUS>
#
# A ProxyIP is only usable when gpt=200. Re-run 2-3 times to rule out drift.
# 只有 gpt=200 才算可用；务必复测 2–3 次以排除出口漂移。

set -u

WORKER="${WORKER:-}"
UUID="${UUID:-}"
CF_HOST="${CF_HOST:-104.21.3.31}"
BATCH="${BATCH:-4}"
PORT_BASE="${PORT_BASE:-19800}"
SB="${SB:-/usr/local/bin/sing-box}"
TAG="probe"

[ -n "$WORKER" ] || { echo "ERROR: WORKER is required" >&2; exit 1; }
[ -n "$UUID" ]   || { echo "ERROR: UUID is required" >&2; exit 1; }
[ -x "$SB" ] || SB="$(command -v sing-box 2>/dev/null || true)"
[ -n "$SB" ] && [ -x "$SB" ] || { echo "ERROR: sing-box not found; set SB=" >&2; exit 1; }
[ "$#" -ge 1 ] || { echo "ERROR: pass at least one IP" >&2; exit 1; }

TMPD="$(mktemp -d)"
cleanup() {
  pkill -f "$SB run -c $TMPD/" 2>/dev/null
  rm -rf "$TMPD"
}
trap cleanup EXIT INT TERM

# probe <local_socks_port> <proxyip>
probe() {
  local port="$1" ip="$2"
  local loc colo code
  loc=$(curl -s -x "socks5h://127.0.0.1:$port" --max-time 12 \
        https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
        | awk -F= '/^loc=/{printf "%s",$2}')
  colo=$(curl -s -x "socks5h://127.0.0.1:$port" --max-time 12 \
        https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
        | awk -F= '/^colo=/{printf "%s",$2}')
  code=$(curl -s -o /dev/null -x "socks5h://127.0.0.1:$port" --max-time 18 \
        -w '%{http_code}' https://chatgpt.com/ 2>/dev/null)
  echo "$ip|loc=${loc:-?}|colo=${colo:-?}|gpt=${code:-000}"
}

run_batch() {
  local -a ips=("$@")
  local i=0 port

  for i in "${!ips[@]}"; do
    port=$((PORT_BASE + i))
    cat > "$TMPD/c$port.json" <<JSON
{"log":{"level":"error"},
 "inbounds":[{"type":"socks","listen":"127.0.0.1","listen_port":$port}],
 "outbounds":[{"type":"vless","server":"$CF_HOST","server_port":443,
  "uuid":"$UUID",
  "tls":{"enabled":true,"server_name":"$WORKER","insecure":true},
  "transport":{"type":"ws","path":"/proxyip=${ips[$i]}:443?ed=2560","headers":{"Host":"$WORKER"}}}]}
JSON
    setsid "$SB" run -c "$TMPD/c$port.json" </dev/null >/dev/null 2>&1 &
  done

  sleep 5

  for i in "${!ips[@]}"; do
    port=$((PORT_BASE + i))
    probe "$port" "${ips[$i]}" &
  done
  wait

  for i in "${!ips[@]}"; do
    port=$((PORT_BASE + i))
    pkill -f "$SB run -c $TMPD/c$port.json" 2>/dev/null
    rm -f "$TMPD/c$port.json"
  done
}

total=$#
idx=0
args=("$@")
echo "# WORKER=$WORKER  CF_HOST=$CF_HOST  BATCH=$BATCH  total=$total" >&2

while [ "$idx" -lt "$total" ]; do
  chunk=("${args[@]:$idx:$BATCH}")
  run_batch "${chunk[@]}"
  idx=$((idx + BATCH))
  # brief pause so sockets are fully released / 稍作停顿，等端口释放
  [ "$idx" -lt "$total" ] && sleep 2
done
