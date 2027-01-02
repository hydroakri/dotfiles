# 恢复 MetaSearch 的 OCI 中继

## OCI

从本仓库构建并应用 `nixosConfigurations.oci`。`oci.nix` 管理 `metasearch-relay.service` 和 `relay.hydroakri.cc` 的 Tunnel ingress。旧的 `metasearch.service` 和 `search.hydroakri.cc` 的 OCI ingress 已从配置移除；应用此配置前保留旧应用的 `/var/lib/metasearch` 以备恢复。生产搜索域名由 Cloudflare Worker 路由处理。

- 中继监听 `127.0.0.1:8788`。`/ddg` 与 `/sp` 共用服务和密钥。
- 中继脚本的唯一源码在 MetaSearch 仓库的 `relay/ddg-relay.mjs`。更新脚本后，先推送 MetaSearch 提交，再更新 `oci.nix` 中的提交 ID 和文件 SHA-256；Nix 会在构建时校验文件。
- 改名后保留原状态目录：密钥仍在 `/var/lib/private/ddg-relay/secret`。迁移到新机器时，从加密备份恢复该文件；如果首次启动生成了新密钥，必须同步更新 Worker 的绑定。不要把密钥提交到 Git。
- 在 Cloudflare DNS 保留橙云代理的 CNAME：`relay.hydroakri.cc` → `901e5935-3f36-4609-9bb3-9a204bf7f79a.cfargotunnel.com`。DNS 记录由 Cloudflare 管理，不随 Nix 构建恢复。

## Worker

使用 MetaSearch 仓库的 `wrangler.cloud.toml` 和 `wrangler deploy --secrets-file`。构建需要在 `PATH` 中提供 Bun。部署时保留已有的 `JWT_SECRET`，并从安全存储提供：

| 绑定 | 值 |
| --- | --- |
| `DDG_RELAY_URL` | `https://relay.hydroakri.cc/ddg` |
| `DDG_RELAY_SECRET` | 与 OCI 状态目录里的密钥一致 |

不要保留 `STARTPAGE_DIRECT=true`，否则 Startpage 会直连。

## 验证

1. 确认 `systemctl is-active metasearch-relay.service` 返回 `active`。
2. 向公网 `/ddg` 和 `/sp` 发送不带密钥的 `POST`。两者应返回 `401`，这验证路由和鉴权，不验证上游结果。
3. 用 Wrangler 复核生产 Worker 当前版本的绑定，并分别验证两家引擎。单独选择 Startpage 时，响应中的 `startpage_transport: "relay"` 才表示结果经中继返回；`"direct"` 表示直连。
