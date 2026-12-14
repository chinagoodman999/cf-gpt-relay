# VPN Egress Skill

**用 Cloudflare Workers 给你的自建代理加一个「多国出口」层，解决「连得上但目标站点按地区封锁」的问题。**

Add a multi-country egress layer to your self-hosted proxy via Cloudflare Workers — for the case where the tunnel works but the target site blocks your region.

---

## 它解决什么 / What it solves

自建代理通常只解决「能不能连出去」。但当目标站点（如 ChatGPT）按地区封锁 IP 时，香港/新加坡的落地 IP 会直接吃 403，线路本身完全正常。

本项目把两层拆开：

- **传输层**：仍然走你自己的 VPS（Reality / Hysteria2 / WS+TLS / AnyTLS）
- **出口层**：借 Cloudflare 的全球网络落到别的国家

A self-hosted proxy usually only solves "can I connect". When the target site blocks regions, a Hong Kong or Singapore exit gets a hard 403 even though the tunnel is healthy.

This project separates the two:

- **Transport** — stays on your own VPS (Reality / Hysteria2 / WS+TLS / AnyTLS)
- **Egress** — rides Cloudflare's global network into another country

```
client → VPS (reality/hy2) → Worker (CF edge) → WS → ProxyIP (country X) → target
```

---

## 仓库结构 / Layout

```
.
├── SKILL.md                    # 完整方法论，中英双语 / full methodology, bilingual
├── README.md
├── scripts/
│   ├── probe-proxyip.sh        # 批量测 ProxyIP 的出口国家与可达性
│   ├── setup-relay.sh          # 生成「一个端口 = 一个国家」的 relay 配置
│   └── gen-sub.sh              # 生成 Clash/sing-box 订阅
└── docs/
    └── pitfalls.md             # 踩过的坑，逐条对照 / observed pitfalls
```

---

## 快速开始 / Quick start

### 1. 探测 ProxyIP / Probe ProxyIPs

```bash
WORKER=myapp.example.workers.dev \
UUID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
  ./scripts/probe-proxyip.sh 45.63.62.4 8.219.185.66 45.38.190.39
```

输出形如：

```
45.63.62.4|loc=US|colo=LAX|gpt=200
8.219.185.66|loc=SG|colo=SIN|gpt=200
```

**只有 `gpt=200` 的才能用，且要复测 2–3 次确认出口不漂移。**
Only `gpt=200` is usable, and re-test 2–3 times to rule out drift.

### 2. 部署 relay / Deploy the relay

```bash
WORKER=myapp.example.workers.dev \
UUID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
NODES="us:45.63.62.4 sg:8.219.185.66 de:45.38.190.39" \
INSTALL=1 \
  ./scripts/setup-relay.sh
```

每个国家占用一个端口，客户端靠端口选国家。
One port per country; the client picks a country by port.

### 3. 生成订阅 / Generate the subscription

编辑 `scripts/gen-sub.sh` 顶部的 CONFIG 区，然后：

```bash
VPS_IP=1.2.3.4 UUID=xxxxxxxx-... OUT=./sub.yaml ./scripts/gen-sub.sh
```

Edit the CONFIG block at the top of `scripts/gen-sub.sh`, then run as above.

---

## 前置条件 / Prerequisites

- 一台海外 VPS，已有可用协议 / An overseas VPS with a working protocol
- Cloudflare 账号 + 已启用的 `workers.dev` 子域 / CF account with `workers.dev` enabled
- Cloudflare API Token，权限 **Workers Scripts: Edit**
- Worker 侧使用 [edgetunnel](https://github.com/cmliu/edgetunnel) 一类脚本

---

## 为什么不用多个 Worker / Why not multiple Workers

节点 path 里可以直接带 `proxyip=1.2.3.4:443` 按连接覆盖出口，所以**一个 Worker 就能出多个国家**。多开 Worker 只会增加维护面。

A node's WS path can carry `proxyip=1.2.3.4:443` to override egress per connection, so **one Worker serves many countries**. Multiple Workers only add maintenance surface.

---

## 安全提示 / Security

- 本仓库所有脚本通过参数或环境变量接收凭据，**不含任何真实 IP、UUID 或密码**
- Cloudflare API Token 用完即删，或限定权限 + 过期时间
- ProxyIP 池是耗材，会持续失效，定期重跑探测脚本
- 订阅端点若暴露公网，路径里放随机串

---

## License

MIT
