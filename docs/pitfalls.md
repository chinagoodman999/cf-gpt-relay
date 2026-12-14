# 踩过的坑 / Observed pitfalls

按「现象 → 原因 → 处理」记录，中英对照。

---

## 1. 改 Worker 绑定返回 10405

**现象**：`PUT .../workers/scripts/<name>/settings` 用 JSON body，返回 `10405 Method not allowed for this authentication scheme`。换成 `PUT .../bindings` 同样报错。

**原因**：该接口的认证方案不接受 JSON body。

**处理**：用 `PATCH` + `multipart/form-data`，表单字段名 `settings`，值是完整的 bindings JSON 字符串。

```bash
curl -X PATCH \
  "https://api.cloudflare.com/client/v4/accounts/$ACC/workers/scripts/$WORKER/settings" \
  -H "Authorization: Bearer $CF_TOKEN" \
  -F 'settings={"bindings":[
        {"type":"plain_text","name":"UUID","text":"'"$UUID"'"},
        {"type":"plain_text","name":"PROXYIP","text":"'"$IPS"'"}
      ]}'
```

注意：漏写 `UUID` 会被一起冲掉，两个 binding 必须都带上。

**EN** — JSON body returns 10405. Use `PATCH` with `multipart/form-data`, field `settings`, value = full bindings JSON string. Always include both `UUID` and `PROXYIP`, or the omitted one is wiped.

---

## 2. ProxyIP 标注的国家会漂

**现象**：某个标注 SG 的 IP，首测确实解析到 `colo=SIN` 且 `gpt=200`，几小时后再测变成 `HKG`，全部 `403`。

另一个标注 CA 的 IP，单独测在 `EWR`（美国），接进 relay 后变成 `YUL`（加拿大），和已有的 CA 节点重复。

**原因**：这类 IP 多为 Anycast 或后端出口不固定，Cloudflare 回源时可能落到不同机房。

**处理**：任何候选都必须实测 `loc` + `colo` + `chatgpt` 三值，**并复测 2–3 次**。只信 `gpt=200`，不信标注。

**EN** — ProxyIP exit countries drift (Anycast / unstable backends). Always measure `loc` + `colo` + `chatgpt` and re-test 2–3 times. Trust `gpt=200`, never the label.

---

## 3. 本地直连 Worker 域名全部超时

**现象**：客户端里所有 CF 节点都是 `000` 超时。

**原因**：本地 DNS 被污染。Worker 域名可能解析到 `50.117.117.42` 这类假 IP。

**处理**：不要直连 Worker 域名。走 VPS relay（VPS 的 DNS 干净）。

判定方法：同一 URL 分别测「走域名」与「`--resolve` 强制真实 CF IP」。后者 200、前者 000，即可确认是 DNS 污染。

```bash
curl -s -o /dev/null -w '%{http_code}\n' --resolve "$WORKER:443:104.21.3.31" "https://$WORKER/"
```

**EN** — Direct connections to the Worker domain time out due to DNS poisoning. Route through a VPS relay instead. Confirm by comparing hostname lookup vs `--resolve` to a real CF IP.

---

## 4. 客户端处于 TUN 模式时本机测速全部失真

**现象**：在 Mac 上 `curl --interface en0` 测出来的结果和实际完全不符，甚至国内 IP 也走代理。

**原因**：客户端开启 TUN 全局劫持（如 Hiddify 的 `utun8`），所有流量（含 `--interface en0` 的）都被路由进隧道。

**处理**：要么到 VPS 侧测，要么临时断开客户端。**不要相信 TUN 模式下的本机测速。**

**EN** — With a TUN/global-mode client, `curl --interface en0` is meaningless — traffic is still hijacked into the utun. Test from the VPS side, or disconnect the client.

---

## 5. CentOS 7 的 Python 3.6 不支持 capture_output

**现象**：`subprocess.run(..., capture_output=True)` 抛 `TypeError: __init__() got an unexpected keyword argument 'capture_output'`。

**原因**：`capture_output` 是 Python 3.7 才加的。

**处理**：改用 `stdout=subprocess.PIPE, stderr=subprocess.PIPE`。

**EN** — Python 3.6 (CentOS 7) lacks `capture_output` (added in 3.7). Use `stdout=PIPE, stderr=PIPE`.

---

## 6. 订阅改完几分钟后被还原

**现象**：手动编辑订阅文件，跑得好好的，过几分钟又变回旧内容。

**原因**：有 systemd timer 定时重跑生成脚本，覆盖产物。

**处理**：**永远改生成脚本，不改产物。** 改完手动跑一次生成脚本验证。

**EN** — A systemd timer regenerates the subscription, overwriting manual edits. Always edit the generator script, never the output.

---

## 7. 并发测 ProxyIP 把 SSH 打挂

**现象**：一次并发十几个 sing-box 实例做探测，SSH 会话被远端关闭（`Connection to ... closed by remote host`）。

**原因**：小内存 VPS（1–2 GB）被实例撑爆，触发 OOM。

**处理**：分批测，每批 ≤4。或用「一个 sing-box 实例 + 多 inbound 多 outbound」的写法，进程数降到 1。

**EN** — Too many concurrent sing-box instances OOM a small VPS and kill the SSH session. Probe in batches of ≤4, or use a single instance with many inbounds/outbounds.

---

## 8. 两种 proxyip 子域只有一种能用

**现象**：拿 `<country>.proxyip.cmliussss.net` 当 ProxyIP 用，全部失败。

**原因**：`proxyip.<country>.cmliussss.net` 解析出的是该国**真实服务器 IP**（可用作 ProxyIP）；而 `<country>.proxyip.cmliussss.net` 解析出的全是 **Cloudflare 自身 IP**（`104.22.x` / `172.69.x` / `162.158.x`），不能用。

**处理**：只用 `proxyip.<country>.*` 这种。

**EN** — Only `proxyip.<country>.cmliussss.net` yields usable real hosts; `<country>.proxyip.*` resolves to Cloudflare's own IPs and does not work as a ProxyIP.

---

## 9. 设置 PROXYIP 后内置兜底失效

**现象**：配置了 PROXYIP 后，原本随机池的轮换行为消失了。

**原因**：源码逻辑是「一旦设置了 PROXYIP，默认反代兜底就关闭」。

**处理**：这是预期行为。如果需要多个出口，就在 `PROXYIP` 里放多个值（逗号/空格/换行分隔），代码会随机选一个。

**EN** — Once `PROXYIP` is set, the built-in fallback pool is disabled by design. Put multiple values in `PROXYIP` if you want rotation.

---

## 10. macOS 没有 timeout 命令

**现象**：脚本里写 `timeout 10 curl ...`，在 macOS 上报 command not found。

**原因**：`timeout` 属于 GNU coreutils，macOS 默认不带。

**处理**：用 `curl --max-time`，或 `brew install coreutils` 后用 `gtimeout`。

**EN** — macOS has no `timeout`. Use `curl --max-time`, or install coreutils and use `gtimeout`.
