# 样例 / Examples

两个文件是同一套 8 国配置的两端产物，可以直接对照着看结构。

These two files are the two ends of the same 8-country setup — read them side by side.

| 文件 / File | 是什么 / What it is |
| --- | --- |
| `relay-8countries.json` | VPS 上的 sing-box 配置：8 个 vless inbound + 8 个指向同一 Worker 的 outbound |
| `sub-clash.yaml` | 客户端订阅：4 条基础线路 + 8 条 relay，含三个策略组 |

端口是一一对应的：`20001` 永远是法国，`20007` 永远是新加坡，两边一致。

Ports map one-to-one: `20001` is always France, `20007` is always Singapore, on both sides.

---

## 脱敏说明 / What was redacted

- VPS 真实 IP → `1.2.3.4`
- VLESS UUID → `00000000-0000-0000-0000-000000000000`
- Worker 域名 → `myapp.example.workers.dev`
- 各协议密码 → `change-me`

**ProxyIP 保留真实值**，因为它们是公开列表里的资源，保留才有参考意义。但——

**ProxyIP 保留真实值** because they come from public lists and keep the example meaningful. However —

---

## 重要：这些 IP 会失效 / These IPs will expire

下面 8 个是某一时刻实测可用的快照，**不保证现在还能用**：

```
SG  8.219.185.66     FR  109.199.122.5
KR  131.186.26.94    DE  45.38.190.39
JP  43.174.195.1     NL  217.179.48.74
US  45.63.62.4       CA  35.182.59.30
```

ProxyIP 池是耗材。用之前务必重测：

```bash
WORKER=<your-worker> UUID=<your-uuid> \
  ../scripts/probe-proxyip.sh 8.219.185.66 45.63.62.4
```

只有 `gpt=200` 且复测 2–3 次稳定在目标国家，才值得写进配置。

Always re-probe before use. Only `gpt=200` with 2–3 stable re-tests is worth committing.

---

## 怎么从样例改成自己的 / Adapt to your own setup

```bash
# 1. 测出你自己的可用 IP
WORKER=... UUID=... ../scripts/probe-proxyip.sh <ip1> <ip2> ...

# 2. 用测好的 IP 生成 relay 配置
WORKER=... UUID=... \
NODES="fr:<ip> jp:<ip> kr:<ip> ..." \
INSTALL=1 ../scripts/setup-relay.sh

# 3. 改 ../scripts/gen-sub.sh 顶部的 RELAYS 和端口，保持一致
VPS_IP=... UUID=... OUT=./sub.yaml ../scripts/gen-sub.sh
```

**注意**：`RELAYS` 里的端口必须和 `NODES` 生成的端口一致，否则客户端连到的是别的国家。上面的核对脚本可以复用。

**Note**: the ports in `RELAYS` must match those produced by `NODES`, or the client will hit the wrong country.
