# oci 主機:未被 nix 管理的狀態

`oci.nix` 只管得到系統設定本身。這份文件記錄**重新部署(全新安裝/災難復原)時需要手動處理**的東西——secrets 的實際值、Cloudflare/OCI 主控台裡的設定、Stalwart 存在資料庫裡的物件。日常 `nh os switch` 不需要看這份文件,只有重建/搬家才用得到。

## 1. Secrets(`flake/modules/features/secrets/oci.yaml`;`warp_mdm` 在同目錄的 `secrets.yaml`)

`sops oci.yaml` 補值。大部分隨便生一組強密碼/random string 就行(`openssl rand -base64 24`),下面只列**需要額外步驟才拿得到值**的:

| Secret                                                                    | 從哪拿                                                                                                                                                          |
| ------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cf_oracle`                                                               | Cloudflare API Token,DNS 編輯權限,`hydroakri.cc` 這個 zone                                                                                                      |
| `r2_access_key_id` / `r2_secret_access_key` / `r2_endpoint` / `r2_bucket` | Cloudflare R2 → Manage API Tokens,**all-buckets** scope(webdav 備份 + 所有 restic 備份都靠這組)                                                                |
| `r2_bucket_attic`                                                         | R2 裡另一個獨立 bucket 的名稱(atticd 專用,見下方遷移步驟)                                                                                                       |
| `r2_bucket_ente`                                                          | R2 裡另一個獨立 bucket 的名稱(ente 的照片/影片/縮圖 blob 專用)                                                                                                  |
| `ente_key_encryption` / `ente_key_hash`                                   | 本機生成,32/64 bytes random,standard base64(`openssl rand -base64 32`,hash 用 64):**建第一個帳號後就不能換**                                                    |
| `ente_jwt_secret`                                                         | 本機生成,32 bytes random,但要 **URL-safe base64**(不是 standard!見下方第 7 節):`openssl rand -base64 32 \| tr '+/' '-_'`:**建第一個帳號後就不能換**             |
| `cloudflared_tunnel_credentials`                                          | `cloudflared tunnel create` 在本機產生的 `credentials.json` 原文(classic tunnel,tunnel ID:`901e5935-3f36-4609-9bb3-9a204bf7f79a`)                               |
| `oci_email_delivery_username` / `oci_email_delivery_password`             | OCI Console → Identity & Security → Users → 你的使用者 → Resources → SMTP credentials → Generate(同一組憑證 stalwart outbound relay 和 ente 登入驗證碼信都在用) |
| `miniflux_admin_password`                                                 | 本機生成,>= 6 位;`admin` 帳號首次建庫時讀它,之後改密碼走 Miniflux 網頁,改 sops 不會生效                                                                           |
| `pds_plc_rotation_key`                                                    | Bluesky PDS 官方文件的 keygen 流程                                                                                                                              |
| `warp_mdm`                                                                | Cloudflare Zero Trust WARP 的 MDM policy XML                                                                                                                    |
| `webdav_htpasswd`                                                         | `htpasswd -nb user pass` 產生(`apacheHttpd` 已在 `environment.systemPackages` 裡)                                                                               |

## 2. Cloudflare DNS

**走 cloudflared tunnel(CNAME → `901e5935-3f36-4609-9bb3-9a204bf7f79a.cfargotunnel.com`,橘雲代理)**:
`rss` `dav` `cache` `vault` `tools` `ente-photos` `ente-accounts` `ente-cast` `ente-albums` `ente-api` `stalwart` `mta-sts` `ntfy` `matrix` `element`,以及 `bsky`(+ `*.bsky` 手動保留,見 `oci.nix` 註解)

**直連真實 IP(A 記錄,灰雲/DNS-only,沒法走 tunnel)**:

- `mail.hydroakri.cc` → oci 公網 IP(`curl ifconfig.me` 現查)——SMTP/IMAP 不是 HTTP(S),tunnel 天生不支援
- `headscale.hydroakri.cc` → 同一個 oci 公網 IP——Cloudflare 會剝掉 POST 請求的 `Upgrade` 頭,TS2021 握手就是靠這個,搬去 tunnel 會導致節點全部掉線(headscale#3287,官方確認無解)。別手滑搬回 tunnel
- `fed.hydroakri.cc` → 同一個 oci 公網 IP——Matrix 聯邦(8448)是裸 TLS,Cloudflare/tunnel 都代理不了;客戶端 API(`matrix.hydroakri.cc`)不受影響,繼續走 tunnel

**其他**:

- `hydroakri.cc` MX → `mail.hydroakri.cc`,優先度任意正整數
- `hydroakri.cc` TXT (SPF):`v=spf1 include:ap.rp.oracleemaildelivery.com -all`(硬失敗;唯一授權的寄信路徑就是這個 relay,沒有其他來源要顧慮)
- `stalwart._domainkey.hydroakri.cc` CNAME → OCI Email Domain 的 DKIM 設定產生的值(見下方 Stalwart 章節)
- `_mta-sts.hydroakri.cc` TXT:`v=STSv1; id=<改 oci.nix 里那份 policy 内容时要换新值,否则缓存旧 policy 的发信方不会重新抓取>`(目前 `oci.nix` 里的 policy `mode` 是 `enforce`)
- `_smtp._tls.hydroakri.cc` TXT:`v=TLSRPTv1; rua=mailto:tls-reports@hydroakri.cc`
- `_dmarc.hydroakri.cc` TXT:`p=quarantine`(舊 Cloudflare Email Routing 年代留下的,現在繼續沿用,不用動)
- **DNSSEC**:Cloudflare Dashboard → 這個 zone → DNS → 開關,domain 是在 CF 買的所以不用跨註冊商處理 DS 記錄,開了才能發布下面的 TLSA
- `_25._tcp.mail.hydroakri.cc` **TLSA**(DANE,usage 3 / selector 1 / matching-type 1):值是目前這張憑證公鑰的 SHA-256 hash,算法見下方指令。因為 `security.acme.certs."hydroakri.cc"` 設了 `extraLegoRenewFlags = [ "--reuse-key" ]`,續期只換憑證不換金鑰,**續期不會使這條記錄失效**。證書目錄哈希的輸入(`keyType`、`extraLego*Flags`、`dnsProvider`、ACME server、email)任一變動都會換目錄並生成新金鑰,`--reuse-key` 無舊金鑰可用。`keyType` 已在 `oci.nix` 顯式固定,避免跟隨 nixpkgs 預設值;改動上述選項後必須重算 TLSA:
  ```bash
  openssl x509 -in /var/lib/acme/hydroakri.cc/cert.pem -noout -pubkey \
    | openssl pkey -pubin -outform DER \
    | openssl dgst -sha256 -binary \
    | xxd -p -c 32
  ```

## 3. OCI Email Delivery 主控台

Developer Services → Email Delivery:

1. **Email Domains** → 建 `hydroakri.cc` → DKIM 分頁 → Add DKIM(selector `stalwart`)→ 拿到 CNAME 值填進 DNS → 用 SPF/DKIM verification 確認狀態變 **Active**
2. **Approved Senders** → 建 `me@hydroakri.cc`(或實際用的寄件地址)
3. Identity & Security → Users → SMTP credentials → 生成憑證(見上方 secrets 表格)
4. Configuration 分頁確認實際 region SMTP endpoint(目前是 `smtp.email.ap-singapore-2.oci.oraclecloud.com:587`,不同 region 不一樣,別照抄)

## 4. Stalwart `/admin`(`https://stalwart.hydroakri.cc`,fallback-admin 登入)

**這些是資料庫物件,不受 nix 管,寫在 TOML 裡也不會生效**(實測過:`mta.route` 寫在 nix 裡會被資料庫同名 key 覆蓋,報 `Gateway not found`):

1. **Domain**:建 `hydroakri.cc`
2. **Account**:建主信箱(例如 `me@hydroakri.cc`)+ 密碼
3. **Catch-all**:domain 設定裡指向主信箱(讓舊的 `隨機字符@hydroakri.cc` 轉發地址繼續有效)
4. **Outbound → Routes**:建一條 relay route,名稱 `oci-email-delivery`,address/port/帳密用上方 OCI Email Delivery 那組
5. **Outbound → Strategy → Routing**:預設值(else,沒有條件框的那個)從 `'mx'` 改成 `'oci-email-delivery'`,讓非本機網域一律走 relay,不然會直接撞 OCI 封鎖的 outbound port 25
6. **2FA/TOTP**:主信箱帳號(`me@hydroakri.cc`)跟 `admin`(fallback-admin)都各自在自己的帳號設定裡開,兩個要分開開,不共用

## 5. Ente 帳號(`https://ente-photos.hydroakri.cc`)

5 個子域名統一用 `ente-*` 前綴(`ente-photos`/`ente-accounts`/`ente-cast`/`ente-albums`/`ente-api`),不是裸的 `photos`/`accounts`/...。

沒有 PhotoPrism 那種部署時就設好的 admin 密碼——第一個真實帳號是上網頁走 email OTP 註冊出來的(驗證碼信走上面的 OCI Email Delivery SMTP)。想把某個帳號設成 instance admin,拿到該帳號的 user ID 後手動加 `services.ente.api.settings.internal.admin` 再重新部署。

**單人自架的收尾三步**(`internal.disable-registration = true` 已經寫進 `oci.nix` 了,⚠️ **部署前要先確認自己已經註冊完帳號**,不然會把自己也鎖在門外,要解封只能先改回 `false` 重新部署):

1. 查自己的數字 user id(不是 email,欄位叫 `user_id` 不是 `id`):`doas -u postgres psql ente -c "SELECT user_id, email FROM users;"`
2. 把這個數字加進 `oci.nix` 的 `services.ente.api.settings.internal.admin`,重新部署
3. 拉滿儲存空間走 `ente-cli`,不是 nix 配置:
   ```yaml
   # ~/.ente/config.yaml
   endpoint:
     api: https://ente-api.hydroakri.cc
   ```
   ```bash
   ente account add     # 登入剛註冊的帳號
   ente admin update-subscription -a <你的email> -u <你的email> --no-limit
   ```
   `--no-limit` 給到 100TB + 有效期 +100 年;這步依賴第 2 步的 admin 白名單先生效

**存儲走 Cloudflare R2**,不是本機磁碟——museum 只認 S3 協議,原本試過用 `rclone serve s3` 在本機起一個 S3-compatible endpoint 存本機磁碟,但 Ente 的上傳是客戶端(瀏覽器/手機)直接對著這個 endpoint 發 presigned URL 傳檔案、不經過 museum,綁 `127.0.0.1` 的話手機/瀏覽器根本連不到,等於得再開一個公開子域名 + nginx + tunnel 才能用,權衡下來不如直接用本來就全球可連的 R2(見上方 `r2_bucket_ente`)。

**`ente` 這個 postgres 資料庫有 restic 備份(`restic-backups-ente-db.timer`,05:30)**,存的是 E2EE 主密鑰/單檔案密鑰這類加密後的金鑰材料——不是密碼/recovery key 算得出來的,資料庫丟了 R2 裡的照片就永久解不開,跟 atticd 那種可重建 cache 完全不是一回事,還原步驟見下方第 6 節。

## 6. R2 資料復原(災難復原情境用,平時不用管)

- **atticd**:全新 bucket 用 Cloudflare R2 的 **Data Migration** 功能從舊資料搬,或直接讓它冷啟動重建(binary cache 本來就是可重建的衍生資料,不算真正的資料遺失)
- **webdav 本地資料**(`/var/lib/dav-storage`):`rclone copy r2:$R2_BUCKET_NAME/webdav-backup /var/lib/dav-storage -P`。被覆蓋或刪掉的檔案在 `webdav-trash/<日期>/` 裡留 30 天,誤刪從那裡 `rclone copy` 回來
- **vaultwarden**:`sudo restic-vaultwarden restore latest --target /var/lib/vaultwarden-restore`,restic 密碼是 `restic_vaultwarden_password`,丟了就真的救不回來
- **headscale / ntfy / Uptime Kuma / Miniflux**(`state-backup.nix`):restic 密碼與 synapse 共用,是 `restic_synapse_password`。先 `nh os switch` 讓服務跑起來一次(建好使用者、目錄和空的 Miniflux 資料庫),再用 root shell(`doas -s`)執行:

  ```bash
  systemctl stop headscale ntfy-sh uptime-kuma miniflux
  restic-state restore latest --target /var/lib/state-restore
  r=/var/lib/state-restore/var/lib
  put() { rm -f "$2" "$2"-wal "$2"-shm; install -m 600 "$1" "$2"; chown --reference="$(dirname "$2")/." "$2"; }
  put $r/sqlite-state-backup/headscale.db /var/lib/headscale/db.sqlite
  put $r/headscale/noise_private.key /var/lib/headscale/noise_private.key
  put $r/sqlite-state-backup/ntfy.db /var/lib/ntfy-sh/user.db
  put $r/sqlite-state-backup/uptime-kuma.db /var/lib/uptime-kuma/kuma.db
  runuser -u postgres -- dropdb miniflux
  runuser -u postgres -- createdb -O miniflux miniflux
  runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q miniflux < $r/miniflux-db-backup/miniflux.sql
  systemctl start headscale ntfy-sh uptime-kuma miniflux
  ```

  `put` 會連舊的 `-wal`/`-shm` 一起刪掉:留著的話 SQLite 會把舊 WAL 重放到還原的資料庫上。少了 `noise_private.key`,所有 tailscale 節點都得重新登入。某一個資料庫匯出失敗時,備份照常上傳它的上一份快照,失敗的 unit 留在 `systemctl --failed`
- **Stalwart 邮件**:`sudo restic-stalwart-mail restore latest --target /var/lib/stalwart-mail-restore`,restic 密碼是 `restic_stalwart_password`
- **Bluesky PDS**:`sudo restic-bluesky-pds restore latest --target /var/lib/pds-restore`,restic 密碼是 `restic_pds_password`,連同帳號金鑰(PLC rotation key)一起在裡面,丟了等於丟了 handle 的控制權
- **ente 資料庫**(全新機器/災難復原情境,順序很重要):
  1. `nh os switch` 部署完後**先 `doas systemctl stop ente`**——`enableLocalDB` 會在全新部署時自動建一個空 `ente` db,museum 一啟動就會在裡面跑 migration 建表,之後灌真實資料會撞 "relation already exists"
  2. `doas -u postgres dropdb ente && doas -u postgres createdb ente`(確保是真正空的)
  3. `doas restic-ente-db restore latest --target /var/lib/ente-db-restore`,restic 密碼是 `restic_ente_password`
  4. `doas -u postgres psql ente < /var/lib/ente-db-restore/var/lib/ente-db-backup/ente.sql` 灌回去
  5. 確認灌回去沒報錯,才 `doas systemctl start ente`
  - ⚠️ **`ente_key_encryption`/`ente_key_hash`/`ente_jwt_secret` 絕對不能重新生成**——用 sops 裡原本那份原封不動的值重新部署,這三個「建號後就不能換」,換了資料庫裡靠這幾把 key 保護的資料全部對不上
  - 這份資料庫存的是 E2EE 加密金鑰材料,丟了 R2 裡的照片全部解不開,比 R2 blob 本身更關鍵,見上方第 5 節
  - R2 blob(`r2_bucket_ente`)本身不用搬,新機器用 sops 裡同一組 R2 憑證/bucket 名稱接上去就是同一批檔案;cloudflared tunnel 同理,`cloudflared_tunnel_credentials` 從 sops 帶過去,DNS(CNAME 指向 tunnel ID,不是機器 IP)完全不用動

## 7. 已知的坑,重新部署時會再踩一次

- `services.stalwart` 之類模組的預設使用者名/資料目錄名字跟 `stateVersion` 掛鉤(見 `oci.nix` 裡對應註解),第一次部署遇到 assertion 失敗多半是這個
- `services.stalwart` 的 26.11 構建鏈接無前綴 jemalloc(接管 `malloc`/`free`),跟 `security.nix` 的全局 `graphene-hardened-light` 預加載衝突,啟動即 SEGV(無日誌、無 coredump,`core_pattern` 已丟棄)——`oci.nix` 對該服務加 `BindReadOnlyPaths=/dev/null:/etc/ld-nix.so.preload` 清空預加載(只影響此 unit,包不重編、走 cache;代價:stalwart 內 C 庫的 `malloc` 失去 hardened_malloc)。驗證以 `systemctl start stalwart` 實測為準;0.16 的 `stalwart.nix` 沿用同一招,切換步驟見第 12 節
- crowdsec 的 `data_dir` 在 26.11 預設從 `/var/lib/crowdsec/state` 改成 `.../data`,但 `/etc/crowdsec/*_credentials.yaml` 會保留——舊憑證配空庫,crowdsec 啟動即 `machine not found` 並 fatal。`oci.nix` 已把 `data_dir` 釘回 `state`;若要換回預設,先刪 `local_api_credentials.yaml` 讓 `crowdsec-setup` 重新註冊
- crowdsec 的 `data_dir` 搬家時若第一次激活就失敗,`crowdsec-firewall-bouncer-register` 可能已對空庫重新註冊並覆寫 `/var/lib/crowdsec-firewall-bouncer-register/api-key.cred`;`data_dir` 釘回後 bouncer 會 `API error: access forbidden`,退出時還會清空 `CROWDSEC_CHAIN`(防火牆封禁失效)。修法:刪掉 `api-key.cred` 再 `systemctl restart crowdsec-firewall-bouncer`,register 會刪舊登記並重新註冊
- ente 的 `_secret` 是 museum preStart 自己讀檔案(非 root),不是走 systemd LoadCredential——所有餵給 `services.ente.api.settings.*._secret` 的 sops secret 都要設 `owner = "ente"`,不然 `/run/secrets/<name>` 預設 root:root 0400 讀不到,`ente.service` 起不來
- `services.ente.api.nginx.enable` 那個模組自帶的 nginx 集成把 upstream 寫死在 `localhost:8080`,跟 `services.stalwart` 的 JMAP/webadmin(`127.0.0.1:8080`)撞——已經關掉這個集成,museum 自己改監聽 `settings.http.port = 8082`,nginx vhost 手動寫
- `jwt.secret` 這個 key museum 要求 **URL-safe base64**(`base64.URLEncoding`,`-`/`_` 不是 `+`/`/`),`key.encryption`/`key.hash` 才是一般 standard base64——`openssl rand -base64` 產出的是 standard,直接餵給 `jwt.secret` 有機率(產出的隨機值剛好含 `+`或`/`)炸出 `Could not decode jwt-secret: illegal base64 data`。生成 `jwt.secret` 要用:
  ```bash
  openssl rand -base64 32 | tr '+/' '-_'
  ```
- `services.ente.api.settings.smtp.encryption = "tls"`(或 `"ssl"`)在 museum 裡是**隱式 TLS**(`tls.Dial` 直接握手),只適合 465 這種端口;OCI Email Delivery 的 587 是 **STARTTLS**(先明文再升級),`encryption` 要留空(museum 沒設就走 `net/smtp.SendMail`,自動談 STARTTLS)——設成 `"tls"` 配 587 會炸 `tls: first record does not look like a TLS handshake`
- sops-nix 的 secrets 渲染路徑是 `/run/secrets/<name>`,template 是 `/run/secrets/rendered/<name>`,兩個不一樣,不要搞混
- `s3.b2-eu-cen` 這個 key 名字是 museum 寫死要找的(跟實際接的是不是 Backblaze B2 無關,改別的名字它認不到),我們接的其實是 R2,別被名字誤導去改
- Ente 的上傳是客戶端(瀏覽器/手機)直接對著 `s3.b2-eu-cen.endpoint` 發 presigned URL 傳檔案,museum 只負責發 URL、不經手內容——這個地址**必須是客戶端連得到的**,不能是只有伺服器自己連得到的內部地址(這也是這裡直接用 R2、不用本機 S3 endpoint 的原因,見上方)
- atticd 的簽名金鑰換過之後,`general.nix`、`omen15.nix`、`rpi4-switch.nix`、`rpi4-side-gateway.nix` 裡寫死的 `cachix:` 公鑰要一起換成 `attic cache info cachix` 的 `Public Key`;不換的話 nix 會靜默忽略 Attic 的 substitute(日誌裡是 `ignoring substitute … not signed by any of the keys`),表現為每次都從源碼編譯。CI 的公鑰是 `attic use` 動態取的,不用改
- `cache.hydroakri.cc` 的 nginx 不做 `proxy_cache`(atticd 存儲是本機磁碟,見上面 `type = "local"`);從舊版本升級後,`/var/cache/nginx/attic` 可以手動刪掉

## 8. Matrix / Element(`https://matrix.hydroakri.cc` / `https://element.hydroakri.cc`)

`server_name` 已經寫死 `matrix.hydroakri.cc`,建號後不可更改。

**建第一個帳號**(`enable_registration = false`,沒有開放註冊):

```bash
nix-shell -p matrix-synapse
register_new_matrix_user -k <registration_shared_secret 的實際值> http://127.0.0.1:8008
```

跟著提示輸入 username/password,`Make admin [no]:` 選 `yes` 建管理員帳號。`registration_shared_secret` 就是 sops 裡隨便生成的那個強隨機值(見上方第 1 節),不依賴外部服務。

**`/_synapse/admin` 故意不對外開放**(`oci.nix` 的 nginx vhost 只代理 `/_matrix/client` 跟 `/_synapse/client`),管理操作要在 oci 本機執行:

```bash
curl http://127.0.0.1:8008/_synapse/admin/v1/... -H "Authorization: Bearer <admin 帳號的 access_token>"
```

**聯邦委派**:`matrix.hydroakri.cc` 的 `/.well-known/matrix/server` 回應 `fed.hydroakri.cc:8448`,實際聯邦流量直連真實 IP(見上方 DNS 章節),不經過 cloudflared tunnel。

**假設**(低風險,之後想改隨時改,不用重新部署其他東西):`element.hydroakri.cc` 的 `config.json`(`oci.nix` 檔案頂部 `elementWebConf`)目前 `disable_custom_urls = true`(鎖死单一 homeserver,登入頁不能手動換);`default_federate = true`(新建房間預設可聯邦,跟 homeserver 聯邦開關一致)。voice/video(Element Call)、ntfy 的 Matrix Push Gateway 支援都還沒接,見任務書原始 brief 的「已知未驗證清單」。

## 9. Minecraft

Minecraft 伺服器(loader 決策、mod/資料包清單、客戶端建議清單、集中度風險、已知的坑、滾動更新流程)全部記在 `flake/hosts/oci/minecraft.md`,不在這份文件裡——那是持續維護的內容,跟這份文件「只記重新部署時要手動處理的東西」的用途不一樣。

## 10. ovo.st 組的 Atom 轉換(`ovo-club-feeds`)

`ovo.st/club/*` 的組沒有 RSS。`oci.nix` 裡的 `ovo-club-feeds` 每 20 分鐘抓一次頁面,轉成 Atom 放在 `/var/lib/ovo-feeds/<組>.xml`,由 `https://rss.hydroakri.cc/ovo/<組>.xml` 對外提供(腳本:`flake/hosts/oci/ovo-club-feeds.py`)。

部署後在 Miniflux 手動訂閱(這部分不受 nix 管理):

```
https://rss.hydroakri.cc/ovo/poll.xml
https://rss.hydroakri.cc/ovo/runrunrun.xml
https://rss.hydroakri.cc/ovo/worldboard.xml
https://rss.hydroakri.cc/ovo/board.xml
https://rss.hydroakri.cc/ovo/savemoney.xml
```

- 每個組只有頁面上最近約 20 條,純文字,沒有圖片
- 抓取失敗或頁面結構變了(找不到 `近期活动` 區塊)時,腳本保留上一版檔案並讓服務失敗;原因看 `journalctl -u ovo-club-feeds`
- 組列表寫在 `oci.nix` 的 `ExecStart` 裡,加組時要同時加 Miniflux 訂閱
- 部署後不想等 2 分鐘的首次定時,執行 `systemctl start ovo-club-feeds`

## 11. GitHub issues 的 Atom 轉換(`github-issues-feeds`)

GitHub 已沒有倉庫 issues 的 Atom,公共 RSSHub 實例又有機器人檢測。`oci.nix` 裡的 `github-issues-feeds` 每 30 分鐘輪詢 issues API,轉成 Atom 放在 `/var/lib/gh-feeds/<owner>-<repo>.xml`,由 `https://rss.hydroakri.cc/gh/<owner>-<repo>.xml` 對外提供(腳本:`flake/hosts/oci/github-issues-feed.py`)。

部署後在 Miniflux 把原訂閱的 URL 改成(這部分不受 nix 管理):

```
https://rss.hydroakri.cc/gh/net4people-bbs.xml
```

- 每個倉庫最近 30 條 issue(含已關閉),不含留言;PR 被濾掉
- 未認證 API 限 60 次/小時,按 oci 出口 IP 計;每加一個倉庫就多一次請求
- 抓取失敗時保留上一版檔案並讓服務失敗;原因看 `journalctl -u github-issues-feeds`
- 倉庫列表寫在 `oci.nix` 的 `ExecStart` 裡,加倉庫時要同時在 Miniflux 訂閱
- 部署後不想等 2 分鐘的首次定時,執行 `systemctl start github-issues-feeds`

## 12. Stalwart 0.16 切換(`stalwart.nix`)

`services.stalwart` 只會渲染 0.15 的 TOML。0.16 只讀存儲用的 `config.json`,域名、帳號、監聽器、證書、路由都在資料庫,用 `stalwart-cli apply` 的計劃檔設定。`stalwart.nix` 自帶 `stalwart.service`(單元名不變,restic 的停啟和 acme 的重載鉤子照舊)。

- `autostart`:只對資料已遷到 0.16 的主機設 `true`。0.16 在 0.15 的資料上正常啟動不算遷移,所以全新安裝或災難恢復時,先設 `false` 部署,走完下面的步驟再改成 `true`。
- `/etc/stalwart/plan.ndjson`:5 個監聽器(25/587 STARTTLS、465/993 隱式 TLS、`127.0.0.1:8080` HTTP)、域名的 catch-all `@hydroakri.cc` → `me@hydroakri.cc`(官方遷移腳本不帶,漏了會讓 `me@` 以外的收件人全部 550)、證書(`File` 引用 acme 目錄)、`oci-email-delivery` relay(不含帳密)、出站路由。字段寫法在 0.16.27 上對還原副本實際應用過。不含任何密鑰。
- 不在計劃檔裡、切換時一次性導入:帳號、域名、DKIM(官方遷移腳本生成的 `export.json`)、relay 帳密、admin 帳號。

切換步驟(oci 上,root;每步失敗的處理見表):

1. 切換前重做只讀導出:`migrate_v016.py dump` 再 `convert`,腳本固定在 commit `47df4c0`(sha256 `a7cf82b91f60d70aa6d03ef0fb0c53396cabd7b4248c0976e4aab23550a2f06d`)。
2. `systemctl stop stalwart`。
3. 最終備份:`restic-stalwart-mail backup /var/lib/stalwart-mail --tag pre-0.16`、`restic-stalwart-mail check --read-data`、`cp -a /var/lib/stalwart-mail /var/lib/stalwart-mail.v015-backup`、打包拉到別機並核對 sha256。不要用 `restic-backups-stalwart-mail.service`,它的 cleanup 會再把 stalwart 啟動。另外 `find /var/lib/stalwart-mail ! -user stalwart-mail` 必須為空(不然先 `chown -R`),恢復模式和正常單元都以 `stalwart-mail` 運行,讀不了別人名下 0600 的檔。
4. 部署(此時單元不自啟)。
5. 恢復模式啟動 0.16(**清庫,不可逆**):`STALWART_RECOVERY_MODE=1`、`STALWART_RECOVERY_ADMIN=admin:<臨時密碼>`,`systemd-run` 以 `User=stalwart-mail` 並帶 `stalwart.nix` 裡同一組加固選項(用 root 跑會留下 root 所有的資料檔,之後正常單元讀不了),加 `IPAddressDeny=any` / `IPAddressAllow=localhost`。
6. `stalwart-cli apply --file export.json`,再 `--file /etc/stalwart/plan.ndjson`,再 `stalwart-cutover-secrets ~/migration-v016/settings.json | stalwart-cli apply --stdin`(relay 帳密取自 0.15 的 `settings.json`,admin 密碼取自 `/run/secrets/stalwart_admin_password`;其中 admin 帳號是 `create`,只能跑一次)。
7. 停恢復模式,`autostart = true` 部署,正常啟動。
8. 驗證:四個埠和證書、IMAP 各資料夾數量與切換前一致、`me` 與 `me@hydroakri.cc` 兩種登入名、`stalwart.hydroakri.cc` 的 JMAP、真實外發一封、外部發進一封、夜間 restic 正常停啟、acme 續期後重載。

| 失敗點 | 判據 | 處理 |
|---|---|---|
| 步驟 3 備份核對 | 哈希不一致、`check` 報錯、數量對不上 | `systemctl start stalwart`(仍是 0.15),中止 |
| 步驟 5 啟動 | 單元失敗或無監聽 | 停 0.16;`/var/lib/stalwart-mail` 改名保留;從 `.v015-backup` 複製回來;Nix 回到上一代;啟動 0.15;核對數量 |
| 步驟 6 應用 | `apply` 報錯 | `export.json` 與計劃檔裡的 upsert 可重跑(證書那條 `create` 不能);仍不行則同上回退 |
| 步驟 8 驗證 | 數量不一致、監聽器缺、證書不對 | 同上回退,前提是還沒收到外部郵件 |
| 已收到外部郵件之後 | | 回退會丟這些郵件,不再屬於無損回退 |

已知的取捨與未驗證項:

- 0.16 啟動時從 GitHub 下載 WebUI(`Application.resourceUrl` 可改成本地檔,nixpkgs 有 `stalwart_0_16.webui`,但目前不在公共 cache,沒接上)。
- 真實外發(經 OCI relay)、入站收信、證書續期後是否自動重讀,演練環境禁了外網,沒測過。
- `MemoryDenyWriteExecute` 等沿用 0.15 module 的加固,0.16 下沒有單獨驗證。

## 13. 加密 DNS(`oci.nix` 的 `services.unbound`)

| 項目 | 設定 |
|---|---|
| 協議 | DoT tcp/853、DoQ udp/853、DoH tcp/8443(`/dns-query`,HTTP/2) |
| 暴露範圍 | 公網開放;`access-control` 允許所有來源,明文 53 不在防火牆放行清單 |
| 濫用防護 | `ip-ratelimit = 200`(按來源 IP,先於快取,超限丟棄)、`incoming-num-tcp = 200` |
| 憑證 | 複用 `*.hydroakri.cc`(`/var/lib/acme/hydroakri.cc/`),`unbound` 加入 `acme` 組,續期後 reload |
| 攔截 | 兩個 RPZ 區按來源分流:本機(`127.0.0.0/8`、`::1`)用 `blocklist-mini`,其餘客戶端用 `blocklist`(big,約 94 萬條);`access-control-tag` + RPZ `tags` 實現。`for-downstream` 與是否攔截下游無關,保持 `false` |
| 套件 | `pkgs.unbound.override { withDoH; withDoQ; }`;`core.nix` 的 libressl 不滿足 DoQ 的 openssl>=3.5 |
| 上游 | 沿用 `core.nix`:轉發到本機 dnscrypt-proxy(127.0.0.1:5300) |
| 快取 | `msg-cache-size 256m`、`rrset-cache-size 512m`(官方比例 rrset≈2×msg);`prefetch`、`serve-expired`(`ttl 86400`、`client-timeout 0`) |
| ECS | 不啟用 |

取捨:
- DoT/DoQ 沒有認證手段,公網開放等於任何人可用;`ip-ratelimit` 在 unbound 文件裡標為 experimental,只限速不認證。
- unbound 沒有 dnsdist 那種按規則細分的限速。
- 不啟用 ECS:全局啟用要對所有權威服務器發客戶端 /24 且改為明文遞歸;可轉發的 ECS 上游實測只有 Google(Quad9 `9.9.9.11` 響應不回帶 ECS,unbound 判為不支持;1.1.1.1 不發 ECS);單個 unbound 無法按客戶端選轉發;ECS 與 prefetch/serve-expired 不交互。實測 ECS 只改變部分 CDN 的答案(Microsoft、Bing、Amazon、Tesla 變,Apple、Cloudflare 不變),沒有延遲數據。
- 沒有 HTTP/3 DoH:unbound DoH 為 HTTP/2,nixpkgs 的 dnsdist 無 DoH3,nginx 前置會讓 unbound 看不到客戶端 IP。
- big 列表使 unbound 常駐記憶體約 +400 MiB(本機實測:mini 173 MiB,mini+big 單載 big 578 MiB;兩區同載會更高,未實測)。

首次部署要做:
1. OCI 安全列表(Security List)放行 tcp/853、udp/853、tcp/8443;NixOS 防火牆已在 `oci.nix` 放行。
2. 建 DNS-only(灰雲)記錄,例如 `dns.hydroakri.cc` A/AAAA 指向 oci 的公網 IP,客戶端用這個主機名連線,否則憑證不匹配。
3. 用 `kdig @<主機名> +tls / +https / +quic` 各測一次。
