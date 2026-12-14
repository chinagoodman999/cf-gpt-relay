---
name: vpn-egress-skill
description: 搭建「本地 → 自有 VPS → Cloudflare Worker → ProxyIP」的多国出口代理链路，绕开按地区封锁的站点（如 chatgpt.com 对香港 IP 返回 403）。适用于自建代理已能连通但目标站点 403、需要在不增加 VPS 的情况下切换多个国家出口、或本地 DNS 被污染导致 Workers 域名直连超时的场景。Build a local→VPS→Cloudflare Worker→ProxyIP proxy chain for multi-country egress, to bypass region-blocked sites (e.g. chatgpt.com returning 403 on Hong Kong IPs).
---

# VPN Egress Skill · 多国出口中转 / Multi-Country Egress

## 0. 这个技能解决什么问题 / What this skill solves

**中文**

一条代理链路要同时满足两件相互独立的事：

1. **传输层**：从受限网络能稳定连出去 —— 由代理协议（Reality / Hysteria2 / WS+TLS / AnyTLS）负责。
2. **出口层**：落地 IP 不在目标服务封锁的地区 —— 由出口节点负责。

绝大多数「连上了但用不了」的故障，都是第二层坏了。典型症状：香港 VPS 的 Reality 秒连、YouTube 流畅，但 `chatgpt.com` 稳定 403。这不是线路问题，是 OpenAI 封香港 IP 段。

本技能的核心是把这两层解耦：传输仍走你自己的 VPS，出口借 Cloudflare 的全球网络落到别的国家。

**English**

A proxy chain must satisfy two independent layers:

1. **Transport** — you can connect out of a restricted network. Handled by the protocol (Reality / Hysteria2 / WS+TLS / AnyTLS).
2. **Egress** — the exit IP is not in a region blocked by the target service. Handled by the exit node.

Most "it connects but doesn't work" failures are layer 2. Classic symptom: a Hong Kong VPS reaches YouTube instantly over Reality, yet `chatgpt.com` returns a hard 403 — OpenAI blocks HK IP ranges.

This skill decouples the two: transport stays on your own VPS, egress rides Cloudflare's global network into another country.

---

## 1. 核心机制 / Core mechanism

**中文**

三句话讲完：

1. **Worker 是跑在 CF 边缘节点上的 JS**，它自己发请求时出口是 Cloudflare 的 IP，目标站点一眼认出是数据中心段。
2. **ProxyIP 机制**：Worker 不直接访问目标，而是用 WebSocket 连到一个「ProxyIP」，让那台机器代它转发。所以 **出口国家 = ProxyIP 所在国家**。
3. **path 覆盖出口**：节点 WS path 里写成 `/proxyip=1.2.3.4:443?ed=2560`，这一条连接就用指定的 ProxyIP。**一个 Worker 因此可以出多个国家，不必开多个 Worker。**

**English**

Three sentences:

1. **A Worker is JS running on a Cloudflare edge node.** Its own outbound requests carry Cloudflare IPs, which targets recognize as datacenter ranges.
2. **The ProxyIP trick**: instead of fetching the target directly, the Worker opens a WebSocket to a "ProxyIP" and lets that host relay for it. **Exit country = ProxyIP country.**
3. **Path overrides egress**: setting the node's WS path to `/proxyip=1.2.3.4:443?ed=2560` pins that connection to the given ProxyIP. **One Worker can therefore serve many countries — no need for multiple Workers.**

链路 / The chain:

```
client → VPS (reality/hy2) → Worker (CF edge) → WS → ProxyIP (country X) → target
```

---

## 2. 为什么必须有中转层 / Why the relay layer is mandatory

**中文**

如果客户端直接连 `<worker>.<subdomain>.workers.dev`，在 DNS 被污染的网络里会解析到假 IP（实测可解析出 `50.117.117.42` 这类地址），结果全部超时（`000`）。同一时刻用 `--resolve` 强制指向真实 CF IP，立刻返回 200。

所以必须让**一台 DNS 干净的机器**去连 Worker。这就是 VPS 上的 relay 层：**本地 → VPS（IP 直连，不走域名解析）→ Worker → ProxyIP**。

判定方法：对同一 URL 分别测「走域名」和「走 `--resolve` 强制真 IP」。前者失败后者成功，即可确认是 DNS 污染而非线路问题。

**English**

Connecting the client straight to `<worker>.<subdomain>.workers.dev` fails on a poisoned resolver — it resolves to a fake IP (e.g. `50.117.117.42`) and every request times out (`000`). Forcing the real CF IP with `--resolve` returns 200 instantly.

So a **machine with clean DNS** must be the one reaching the Worker. That is the relay layer on your VPS: **client → VPS (raw IP, no domain resolution) → Worker → ProxyIP**.

Diagnostic: test the same URL twice — once via hostname, once via `--resolve` to the real IP. Hostname fails, `--resolve` succeeds ⇒ DNS poisoning, not a broken line.

---

## 3. 执行步骤 / Procedure

### 3.1 前置条件 / Prerequisites

**中文**
- 一台海外 VPS（本技能假设已有可用协议，如 Reality 或 Hysteria2）
- 一个 Cloudflare 账号 + 已启用的 `workers.dev` 子域
- Cloudflare API Token，权限 **Workers Scripts: Edit**

**English**
- An overseas VPS with a working protocol (Reality / Hysteria2)
- A Cloudflare account with `workers.dev` subdomain enabled
- A Cloudflare API token scoped to **Workers Scripts: Edit**

### 3.2 部署 Worker / Deploy the Worker

**中文**

用 edgetunnel 类脚本（`cmliu/edgetunnel`）上传为 Worker，记下生成的域名，形如 `<name>.<subdomain>.workers.dev`。

**English**

Upload an edgetunnel-style script (`cmliu/edgetunnel`) as a Worker; note the resulting `<name>.<subdomain>.workers.dev`.

### 3.3 写入 UUID 和 PROXYIP / Set UUID and PROXYIP

**中文**

这是最容易卡住的一步。**JSON body 会返回 10405 "Method not allowed for this authentication scheme"**，必须用 `PATCH` + `multipart/form-data`，表单字段名 `settings`，值是完整的 bindings JSON 字符串。

```bash
curl -X PATCH \
  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$WORKER/settings" \
  -H "Authorization: Bearer $CF_TOKEN" \
  -F 'settings={"bindings":[
        {"type":"plain_text","name":"UUID","text":"'"$UUID"'"},
        {"type":"plain_text","name":"PROXYIP","text":"'"$PROXYIP_LIST"'"}
      ]}'
```

- `PROXYIP` 支持多值，分隔符是**逗号、空格、换行、引号**均可。
- **一旦设置了 PROXYIP，内置的默认反代池就不再兜底。**
- 漏写 `UUID` 会被一起冲掉，必须两个 binding 都带上。

**English**

This is the step that trips everyone up. **A JSON body returns 10405 "Method not allowed for this authentication scheme".** Use `PATCH` with `multipart/form-data`, form field name `settings`, value being the full bindings JSON string (see the curl above).

- `PROXYIP` accepts multiple values, separated by comma / space / newline / quotes.
- **Once PROXYIP is set, the built-in fallback pool is disabled.**
- Omitting `UUID` wipes it — always send both bindings.

### 3.4 探测 ProxyIP（最关键的一步）/ Probe ProxyIPs (the critical step)

**中文**

列表上标注的国家**不可信**，出口会漂移。实测过的两个例子：

- 某 IP 标注 SG，首测确为 SIN，数小时后**稳定漂到 HKG**，全部 403。
- 某 IP 标注 CA，单独测在 EWR（美国），接入 relay 后变成 YUL（加拿大），与另一个节点重复。

原因：这类 IP 往往是 Anycast 或后端出口不固定，CF 回源时会落到不同机房。

因此每个候选必须实测三个值：**`loc`（出口国家）、`colo`（落地机房）、`chatgpt` 状态码**。只有 `gpt=200` 才算可用，并且**必须复测 2–3 次确认不漂移**。

用 `scripts/probe-proxyip.sh` 批量测。

**English**

Country labels in public lists are **not trustworthy** — egress drifts. Two observed cases:

- An IP labeled SG tested SIN at first, then **drifted to HKG** hours later and returned 403 for everything.
- An IP labeled CA tested EWR (US) standalone, but became YUL (Canada) once inside the relay, duplicating another node.

Cause: such IPs are often Anycast or have unstable backend egress, so CF's WS return path may land in different facilities.

Every candidate must be measured on three values: **`loc` (exit country), `colo` (facility), `chatgpt` status**. Only `gpt=200` counts, and **re-test 2–3 times to rule out drift**.

Use `scripts/probe-proxyip.sh` for batch testing.

### 3.5 部署 relay 层 / Deploy the relay layer

**中文**

VPS 上用 sing-box 起 N 个 vless inbound（每个绑一个端口），每个 inbound 路由到一个独立 outbound，outbound 都指向同一个 Worker，区别只在 path 里的 `proxyip=`。

要点：
- inbound 用 TLS，证书可自签，客户端开 `skip-cert-verify`
- **不要用一个 inbound + 多个 outbound 靠分流规则切换** —— 客户端无法控制选哪条；必须做到「一个端口 = 一个国家」，让客户端用端口选国家
- 内存紧张的小机器（1–2 GB）批量测试时**串行或分批**，并发十几个 sing-box 实例会 OOM

用 `scripts/setup-relay.sh` 生成配置。

**English**

On the VPS, run N vless inbounds (one port each) with sing-box; each inbound routes to its own outbound, all pointing at the same Worker, differing only in the `proxyip=` inside the path.

Key points:
- Inbound uses TLS; a self-signed cert is fine, client sets `skip-cert-verify`.
- **Do not use one inbound with several outbounds and routing rules** — the client cannot choose. Enforce **"one port = one country"** so the client selects by port.
- On small machines (1–2 GB), **batch or serialize** probes; a dozen concurrent sing-box instances will OOM.

### 3.6 生成订阅 / Generate the subscription

**中文**

`scripts/gen-sub.sh` 把「基础线路 + relay 线路」合并成一份 Clash/sing-box 通用 YAML，带三个策略组：

- `手动选择`（select）—— 固定走某条
- `自动选择`（url-test）—— 按延迟自动挑
- `GPT 专用`（fallback）—— 探测 URL 直接用 `https://chatgpt.com/`，**用目标站点本身做健康检查**，连不上就自动跳下一条

**English**

`scripts/gen-sub.sh` merges base lines and relay lines into one Clash/sing-box compatible YAML with three groups:

- `手动选择` / Manual select — pin a specific node
- `自动选择` / Auto (url-test) — pick the fastest
- `GPT 专用` / GPT-only (fallback) — probe URL is `https://chatgpt.com/` itself, so **the target site doubles as the health check**

---

## 4. 校验点 / Checkpoints

**中文**

| 阶段 | 通过标准 |
| --- | --- |
| 基础线路 | 客户端能连上，`curl ipinfo.io` 显示 VPS 的 IP |
| Worker 可达 | VPS 上 `curl -o /dev/null -w '%{http_code}' https://<worker>.workers.dev/` 返回 200 |
| ProxyIP 可用 | `loc` 为目标国家，`chatgpt` 返回 200，且复测 3 次一致 |
| relay 生效 | 每个端口都能出**不同**的 `loc`，且 `chatgpt` 全 200 |
| 订阅 | 节点数 = 基础 + relay，三个组都非空 |

**English**

| Stage | Pass criterion |
| --- | --- |
| Base line | Client connects; `curl ipinfo.io` shows the VPS IP |
| Worker reachable | From the VPS, `curl -o /dev/null -w '%{http_code}' https://<worker>.workers.dev/` returns 200 |
| ProxyIP usable | `loc` is the target country, `chatgpt` returns 200, and 3 consecutive re-tests agree |
| Relay working | Every port yields a **distinct** `loc`, all `chatgpt` 200 |
| Subscription | Node count = base + relay; all three groups non-empty |

---

## 5. 故障对照表 / Failure table

**中文**

| 现象 | 最可能原因 | 处理 |
| --- | --- | --- |
| 所有节点 `000` 超时 | 本地 DNS 污染 | 改走 VPS relay，不要直连 Worker 域名 |
| 能连但 `chatgpt` 403 | 出口在该封锁地区（常见 HK/SG 漂移） | 换 ProxyIP，实测 `loc` 后再采纳 |
| 改 Worker 绑定报 10405 | 用了 JSON body | 改 `PATCH` + `multipart/form-data`，字段名 `settings` |
| 某条 relay 出口和另一条重复 | ProxyIP 漂移 | 复测 `loc`，换 IP |
| 订阅改完 5 分钟被还原 | 有 timer 在跑生成脚本 | 改**生成脚本**，不要改产物 |
| 本机测速全部异常 | TUN 全劫持，`--interface` 无效 | 到 VPS 侧测，或临时断开客户端 |
| 测 ProxyIP 时 SSH 断开 | 并发实例过多导致 OOM | 分批测，每批 ≤4 |

**English**

| Symptom | Most likely cause | Action |
| --- | --- | --- |
| All nodes time out (`000`) | Local DNS poisoning | Route through the VPS relay; never hit the Worker domain directly |
| Connects but `chatgpt` 403 | Egress in a blocked region (HK/SG drift) | Swap ProxyIP after verifying `loc` |
| Binding update returns 10405 | JSON body used | Use `PATCH` + `multipart/form-data`, field `settings` |
| Two relays show the same country | ProxyIP drift | Re-verify `loc`, replace the IP |
| Subscription reverts after ~5 min | A timer regenerates it | Edit the **generator script**, not the output |
| Local speed tests are nonsense | TUN hijacks everything; `--interface` is useless | Test from the VPS, or disconnect the client |
| SSH drops during ProxyIP probes | Too many concurrent instances → OOM | Probe in batches of ≤4 |

---

## 6. 环境与兼容性坑 / Environment pitfalls

**中文**

- **CentOS 7 的 python3 是 3.6**，不支持 `subprocess.run(capture_output=True)`，会抛 `TypeError`。改用 `stdout=PIPE, stderr=PIPE`。
- **macOS 没有 `timeout` 命令**，脚本里不要用。
- **客户端处于 TUN 全局模式时，`curl --interface en0` 的结果全部失真**，因为流量仍被劫持到 utun。
- 单 Worker 免费额度为 10 万请求/天，个人用量足够；**不必为「多出口」开多个 Worker**。
- `proxyip.<country>.cmliussss.net` 解析出的是该国真实 IP（可用作 ProxyIP）；而 `<country>.proxyip.cmliussss.net` 解析出的全是 Cloudflare 自身 IP（**不能**用作 ProxyIP）。

**English**

- **Python 3.6 on CentOS 7** does not support `subprocess.run(capture_output=True)`; it raises `TypeError`. Use `stdout=PIPE, stderr=PIPE`.
- **macOS has no `timeout` command** — don't use it in scripts.
- **With the client in TUN/global mode, `curl --interface en0` is meaningless** — traffic is still hijacked into the utun.
- A free Worker allows 100k requests/day, enough for personal use; **there is no need for multiple Workers to get multiple egress countries**.
- `proxyip.<country>.cmliussss.net` resolves to real hosts in that country (usable as ProxyIP); `<country>.proxyip.cmliussss.net` resolves to Cloudflare's own IPs (**not** usable as ProxyIP).

---

## 7. 安全与运维 / Security and operations

**中文**

- Cloudflare API Token 用完即删，或至少限定为 Workers Scripts: Edit 且设置过期时间。
- 不要把 UUID、密码、真实 IP 提交进仓库。本仓库所有脚本均通过参数或环境变量注入。
- ProxyIP 池会持续失效，**把它当作耗材**：定期重跑探测脚本，失败的就换掉。
- 若把订阅服务暴露在公网，路径里放一段随机串，避免被扫描。

**English**

- Delete the Cloudflare API token after use, or at minimum scope it to Workers Scripts: Edit with an expiry.
- Never commit UUIDs, passwords, or real IPs. All scripts here take them via arguments or environment variables.
- The ProxyIP pool decays continuously — **treat it as consumable**: re-run the probe script periodically and replace failures.
- If you expose the subscription endpoint publicly, put a random string in the path to avoid scanning.
