# rpi4 主機:未被 nix 管理的狀態

## miniflux-push-blocked(`rpi4-switch`)

oci 的 Miniflux 抓不到的訂閱(站點對數據中心 IP 做機器人檢測),改由 `rpi4-switch` 用家裡 WAN 出口抓,再用 Miniflux 的 `Import Entry` API(`POST /feeds/{id}/entries/import`)逐條推進 Miniflux 裡已有的同一個訂閱。腳本:`flake/hosts/rpi4/miniflux-push-blocked.py`,定時任務在 `rpi4-switch.nix`(每 30 分鐘)。

**首次設定,順序不能亂:**

1. Miniflux「設定 → API 金鑰」建一個金鑰
2. `sops flake/modules/features/secrets/rpi4.yaml`,加入 `miniflux_api_key: <金鑰>`(`.sops.yaml` 已有這個檔案的規則,收件人:`rpi4`、`hydroakri-new`、`nitrokey`)
3. `git add flake/modules/features/secrets/rpi4.yaml`。flake 只看得到 git 追蹤的檔案,缺這個檔案時 `rpi4-switch` 求值會失敗,CI 也會失敗,所以它要跟 nix 改動一起提交
4. `nh os switch -H rpi4-switch ./flake`
5. `systemctl start miniflux-push-blocked`,看 `journalctl -u miniflux-push-blocked`

**行為:**

- 腳本先試 `/v1/feeds/{id}/entries/import`,404 時退回不帶 `/v1` 的路徑(官方文檔寫的是不帶前綴),成功的前綴記在狀態檔裡
- 第一次運行時,發佈超過 7 天的文章以已讀匯入,其餘以未讀匯入;之後新文章都是未讀
- 狀態檔:`/var/lib/private/miniflux-push-blocked/state.json`(`DynamicUser` 的實際路徑),刪掉會重新匯入,Miniflux 對已存在的條目回 200,不會重複
- API 金鑰是整個 Miniflux 帳號的權限,不能縮小範圍;洩漏時在 Miniflux 設定裡撤銷

**加訂閱 / 維護:**

- `rpi4-switch.nix` 的 `ExecStart` 裡每個 `FEED_ID=URL` 對應一個 Miniflux 訂閱,`FEED_ID` 是 Miniflux 資料庫裡的 id(現在:14 = The Quietus,20 = iFixit News,31 = Solidot,66 = 酒神少女)。重建訂閱後要同步改
- 66 酒神少女:RSS 代理 `feed.xyzfm.space` 有 IP 白名單(家裡 403,oci 報無法解析格式),腳本改為直接解析小宇宙節目頁內嵌的資料,只有最近 15 集;網址是 `https://www.xiaoyuzhoufm.com/podcast/<id>`,不是 RSS
- 被推進來的訂閱本身在 Miniflux 裡仍會嘗試自己抓取並報錯;報錯不影響推送進來的條目是否可見這一點尚未驗證

## nz-egress-socks(`rpi4-switch`)

oci 上 xray 的出口可選家裡 NZ 寬帶:`rpi4-switch` 上的 microsocks 只綁 `100.64.0.5:1080`(tailnet),oci 的 xray 以 SOCKS outbound 連過來。

| 項目 | 設定 |
|---|---|
| 來源限制 | 防火牆只放行 `tailscale0` 上 `100.64.0.1`(oci)到 TCP 1080 |
| 目的限制 | unit 的 `IPAddressDeny` 擋 RFC1918、鏈路本地、`100.64.0.0/16`(tailnet 節點),只放行 oci、`127.0.0.1`(本機解析器) |
| 已知缺口 | `127.0.0.1` 為了本機 DNS 必須放行,持有 xray 的人理論上能經 SOCKS 連到 rpi4 的本機端口;oci 側 xray 路由已擋 `127.0.0.0/8` |
| 不支援 | UDP(microsocks 無 UDP ASSOCIATE);QUIC 沿用 oci 的 `direct` UDP/443 規則 |
| 切換 | oci 上 `EGRESS=nz doas bash update.sh ...`;回滾把 `EGRESS=warp` 同樣重跑 |
| 失效行為 | xray 每 20 秒經 NZ 探測;NZ 不可用時 balancer 回落到 WARP,兩者都斷則連線失敗 |
| 驗證(2026-12-29) | 本機以 oci 同版 xray 26.3.27 + 兩個 microsocks 模擬:健康→nz,nz 斷→warp,恢復→nz,全斷→失敗;rpi4 側僅 `nix eval` 與 `nix flake check` 通過,未在機器上跑過 |
