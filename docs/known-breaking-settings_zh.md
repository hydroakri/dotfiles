# 已知会造成问题的设置清单（Known Breaking Settings）

本清单记录从上游移植/实验这些内核参数、sysctl、udev 规则时**踩过的坑**——
症状、根因、最终处置和验证方法。它的两个用途：

1. 未来自己踩到类似问题时的速查表
2. 每次从上游搬新设置前的 **check-list**：先对照这张表，别把已知会炸的东西再搬进来

状态图例：`回滚`（试过，否掉了）｜`保留`（带着 workaround 留着）｜`停用`（没启用，等上游修复）｜`未实测`（理论风险）

## A. 启动/系统级风险（最严重）

| 设置 | 症状 | 根因 | 处置 | 来源 | 验证方法 |
|---|---|---|---|---|---|
| `oops=panic` + `kernel.panic=-1` | 任何内核 oops 直接重启；若启动早期 oops 会无限重启循环 | KSPP 标准组合，但配合新内核/新配置有循环风险；`-1` 即"立刻重启" | 保留（KSPP 标配）| `security.nix` / hardened.nix | 上机前必过 CI 构建矩阵；在 oci 先滚一版观察重启稳定性 |
| LKRG（lkrg-1.0.0） | 模块加载失败/不兼容 | lkrg-1.0.0 不兼容 kernel 7.x（`sockaddr_unsized` API 变更） | 停用，等上游支持 | Kicksecure | 每次内核大版本更新后重新验证 |
| tirdad | 无法加载 | 需要 `CONFIG_LIVEPATCH=y`，且依赖上游修复 | 停用 | Kicksecure | 同上 |
| `pcie_aspm=force` + `pcie_port_pm=force` | 潜在的 idle 挂起/设备唤醒异常 | 强制 ASPM 与部分设备电源管理不兼容 | 保留但代码注释标记"出问题先关这两个" | CachyOS | 挂起/唤醒循环测试（`systemctl suspend`→唤醒） |
| amdgpu PSR（`amdgpu.dcfeaturemask=0x8`） | 显示冻结 | Cezanne 上 amdgpu DMCUB 固件在 PSR 开启时崩溃 | 回滚（注释留档） | CachyOS | 显示空闲一段时间后是否冻结 |
| `kernel.kexec_load_disabled=1` | `systemctl kexec` 快速重启、kdump 失效 | 设计如此（防未过 BIOS 自检加载新内核） | 保留（已知代价） | Kicksecure | 无 |
| `amd_iommu=force_isolation` | 开机内核 panic（omen15，第 106 代）；journal 完全没记录——panic 发生在 `systemd-journald` 启动之前 | 强制每设备独立 IOMMU 组；这块主板的 PCIe 拓扑很可能不是每一跳都干净支持 ACS。加之前就注意到内核 6.13 上有过卡启动的报告，但没实测就想当然认为这仓库的 7.1.6 内核大概率已修复 | 已回滚，从 `boot.kernelParams` 删除 | nix-mineral / Kicksecure | 确认是唯一元凶：第 107 代（105 + 仅 `iommu.strict=1` + `lockdown=integrity`，不含 `amd_iommu`）正常开机 |
| `random.trust_cpu=0` + `random.trust_bootloader=0` | 启动阶段熵不足时明显变慢 | 不信 CPU RDRAND/固件熵，等真实熵源 | 保留 | Kicksecure | 对比启动时间 |

## B. 功能损坏级（不影响启动，但会废掉某些软件）

| 设置 | 症状 | 根因 | 处置 | 来源 | 验证方法 |
|---|---|---|---|---|---|
| `kernel.yama.ptrace_scope=3` | Steam 部分游戏停止工作 | 完全禁 ptrace，游戏反作弊/调试器依赖 | 回滚到 1（仅禁非特权用户间 ptrace） | Kicksecure/nix-mineral | 代码注释已记录 |
| `kernel.io_uring_disabled` 桌面设 2 | 一批用户态程序（含部分游戏/并发库）报 io_uring 错误 | io_uring 是主流异步 IO 接口，完全禁掉兼容性差 | 桌面保留 1，服务器块才设 2 | Kicksecure | 桌面跑一轮日常应用 |
| `kernel.perf_event_paranoid=3` | perf/采样工具完全不可用 | 设计如此 | 桌面 2（root 可用），服务器 3 | Kicksecure | 需要 profiling 时发现 |
| `fs.binfmt_misc.status=0`（服务器块） | Wine / binfmt-runner 失效 | 禁 binfmt_misc 是服务器收严项 | 桌面主机不受影响，保留 | Kicksecure | 桌面不动它 |
| `vm.unprivileged_userfaultfd=0` | 极少数高性能虚拟机特性失效 | 禁非特权 userfaultfd | 保留（桌面一般无影响，注释留档） | Kicksecure | 无 |
| `net.ipv4.icmp_echo_ignore_all=1` | ping 不通（对外表现"主机下线"） | 设计如此（防指纹/放大），用 TCP ping 代替 | 保留 | Kicksecure | `tcping`/ssh 连通性 |
| `net.ipv4.conf.all.rp_filter=1`（严格模式） | 透明代理（sing-box TUN）流量被丢弃 | 反向路径过滤太严，代理场景必须松散 | 保留——`proxy.nix` 检测到代理时自动覆盖为 2 | Kicksecure | 开代理后出口流量测试 |
| `net.ipv4.tcp_timestamps=0` | 性能下降（高带宽长连接） | 禁时间戳是安全项，性能上吃亏 | 保留——`performance.nix` 有意覆盖回 1（优先级 900 < 基线 950） | Kicksecure | 带宽测试对比 |
| iwd WiFi 后端 | omen15 无线不稳定/断连 | Realtek 网卡驱动与 iwd 兼容问题 | omen15 覆盖回 `wpa_supplicant`（模块默认仍是 iwd） | 实测 | 长时间挂机测试 |
| `services.openssh.settings` 里的 `DebianBanner=false` | 重建失败，sshd 配置校验拒绝一个不认识的指令 | `DebianBanner` 是 Debian/Ubuntu 专属的 sshd_config 补丁，nixpkgs 原生上游 OpenSSH 没有 | 回滚（手动删除）；`PrintMotd=false` 保留，覆盖同样的横幅抑制意图 | Kicksecure | `nixos-rebuild build` 配置校验失败 |
| `iommu=strict` 内核参数 | 不会导致启动失败，但一直没起到看起来该起的作用 | 不是真实内核参数——通用 IOMMU 层真正的开关是带点号命名空间的 `iommu.strict=1`；`iommu=strict` 被静默当作无法识别的值接受，没有任何效果 | 已修复——换成 `iommu.strict=1` | nix-mineral（`strict-iommu.nix` 里写的就是正确形式） | 第 107 代：`journalctl -k` 显示 "strict mode (set via kernel command line)" |
| `lockdown=confidentiality` 内核参数 | 不会导致启动失败，但压根什么都没做 | 跟 `iommu=strict` 是不同类型的失败——参数名和取值都合法，但这颗仓库自己编的 cachyos-bore-lto 内核从一开始就没编 `CONFIG_SECURITY_LOCKDOWN_LSM`（`/proc/config.gz` 确认：`# CONFIG_SECURITY_LOCKDOWN_LSM is not set`），这个参数配置的整个 LSM 在跑着的内核里根本不存在。另外 NixOS 自己的 `security.lsm`/`security.apparmor` 模块也会显式声明 `lsm=` 启动参数（`landlock,yama,apparmor,bpf`），从来没把 lockdown 列进去——就算真编进内核了，不加进这个列表也不会激活。`/sys/kernel/security/lockdown` 不存在，确认这个 LSM 从没加载过 | 保留，值改正为 `lockdown=integrity`（原来是 `confidentiality`）——现阶段仍然完全无效，但等哪天真的给 `CONFIG_SECURITY_LOCKDOWN_LSM` 打上 Kconfig 补丁，就是对的值不用再改。现在不追——跟 2026-08-11 对内核加固整体定下的"不值这个 Kconfig 维护成本"是同一个判断。`security.nix` 里其他单项设置（`kexec_load_disabled=1`、`debugfs=off`、`nohibernate`）已经覆盖了 lockdown 本该提供的部分保护；它独有的那部分（原始 `/dev/mem`/`/proc/kcore`、MSR 写入、ACPI 表覆盖）目前没有替代 | KSPP / 本仓库自己的 `security.nix` | `cat /sys/kernel/security/lockdown`——这个文件存在才说明 LSM 真的激活了；`/proc/config.gz` 查 Kconfig 符号 |
| `cfi=kcfi` 内核参数 | 不会导致启动失败，静默无效 | `/proc/config.gz` 里 `# CONFIG_CFI is not set`——控制流完整性本身没编进去，即使内核是 clang 编译的（`CONFIG_CC_IS_CLANG=y`，这只是必要条件不是充分条件） | 保留原样，无害死代码——不追（同样是 Kconfig 维护成本的判断） | Kicksecure / KSPP | `zgrep CONFIG_CFI /proc/config.gz` |
| `extra_latent_entropy` 内核参数 | 不会导致启动失败，静默无效 | `/proc/config.gz` 全文搜不到 `CONFIG_LATENT_ENTROPY`/`CONFIG_GCC_PLUGIN_LATENT_ENTROPY` 任何符号。双重不适用：latent_entropy 传统上是 GCC 插件功能，这颗内核是 clang 编译的（`CONFIG_CC_IS_CLANG=y`）——GCC 插件 ABI 跟 clang 工具链压根不兼容 | 保留原样，无害死代码——不追 | KSPP / madaidans-insecurities | `zgrep -i LATENT_ENTROPY /proc/config.gz` |
| `proc_mem.force_override=ptrace` 内核参数 | 不是死代码——是真实生效的覆盖，但方向是变宽松 | `CONFIG_PROC_MEM_ALWAYS_FORCE=y` 是这颗内核编译期的默认值（`/proc/pid/mem` 访问最严格档）；这个启动参数在运行时主动把它降级成 `ptrace` 档。确认是真实生效的运行时覆盖（这类特性的启动参数本来就优先于 Kconfig 默认值），不是 Kconfig 缺口 | 刻意保留在 `ptrace` 档——已知的兼容性考量（某些工具需要在非 ptrace 关系下访问 `/proc/pid/mem`，`always` 档会挡住） | Kicksecure / KSPP | 不适用——这是设计如此，不是 bug；哪天要收紧到 `always` 前先确认那个兼容性需求是否还在 |
| hardened malloc（graphene-hardened-light） | 部分游戏/性能敏感应用掉帧 | 硬化分配器有开销 | 保留；注释留档 scudo（均衡）/mimalloc（性能）备选 | hardened.nix | 游戏帧率对比 |
| `cfi=kcfi` | 整体性能损耗 | 内核 CFI 是复杂度换安全 | 保留（已注明 slightly performance loss） | KSPP | 无 |
| `slub_debug=FZP` | 10-20% 性能开销 | 分配调试（完整性+红区+填毒） | 停用，仅开发排查期临时开 | 实测（注释留档） | 无 |
| earlyoom 误杀 | 游戏/Wine 进程被 OOM 杀掉 | earlyoom 阈值太激进 | 保留——`--avoid (exe|steam|wine|gamescope|mangohud|proton)` | 实测 | 大内存负载下开游戏 |
| kloak 常驻 | niri 全局快捷键、fcitx5 输入法失效 | kloak 独占抓取真实键盘（设计如此） | 保留——不设 wantedBy，手动 `doas systemctl start/stop kloak` | Whonix | 手动启停验证 |
| `vm.swappiness` 高值（180/150） | 无 zram 的机器会过度使用磁盘 swap | 高 swappiness 是为 zram 压缩内存设计的 | 保留——与 `zram-generator` 绑定，禁 zram 必须同时改回 | CachyOS | 看 `zramctl` 是否在跑 |
| zswap 与 zram 共存 | 内存压力表现怪异 | 两个压缩交换栈打架 | 已处理——`zswap.enabled=0` + zram0 初始化后禁 zswap | CachyOS | `zramctl`/`/sys/module/zswap/parameters/enabled` |
| sing-box `tun-in.exclude_uid_range`里两个 UID 相邻 | `sing-box.service` 崩溃循环:`FATAL start service: post-start inbound/tun[tun-in]: auto-redirect: setup nftables: flush nftables: conn.Receive: netlink receive: file exists`。就算把 `endpointsFile`/`outboundsFile` 都临时清空(零 endpoint、零 outbound)照样必现,以此排除了是它们的问题 | `sing-tun` 的 `redirect_nftables_rules.go` 在 `len(ExcludeUID) > 1` 时,把每段 UID 区间编码成两个 set element(`Start` 和标了 `IntervalEnd` 的 `End+1`)。两段首尾相接(前一段的 `End+1` 正好等于后一段的 `Start`)就会产生两个 key 相同的 element,nftables 拒绝重复(EEXIST)。排除 unbound(uid 977)和 dnscrypt-proxy(uid 976,当初特意选的挨着)正好撞上。跟"区间碰地址空间顶端"那个已知 bug(这仓库现在 pin 的 `sing-tun` 版本已经通过 [SagerNet/sing-tun#83](https://github.com/SagerNet/sing-tun/pull/83) 修过)是同一类区间编码问题,但是另一条没被那次补丁覆盖到的代码路径 | 已修复——dnscrypt-proxy 的 uid 从 976 改成 970,不再挨着 unbound 的 977 | 本仓库自己选 uid 时踩上了 `sing-tun` 地址集构建逻辑的坑 | `journalctl -u sing-box`:"started at tun0" 之后跟着同样的 FATAL;把 `exclude_uid_range` 里两个 uid 设成相邻、`auto_redirect=true` 即可复现 |
| chrony `-F 1`（SCFILTER） | `chronyd` 每次启动都崩溃循环：日志里 "Loaded seccomp filter (level 1)" 刚打出来就 `Main process exited, code=killed, status=31/SYS`，很快撞上 systemd 的 start-limit 放弃重启。2026-08-11 加进去的，2026-08-13 下一次季度复查刚好隔天就发现了 | chrony 的 `-F` seccomp 过滤器是针对标准 glibc + glibc malloc 编译出来的 `chronyd` 生成的系统调用白名单。本仓库 `services.chrony.package = pkgs.pkgsMusl.chrony` 同时链接了 musl libc *和* `libhardened_malloc-light.so`（`ldd` 确认）——两者都会改变正常操作实际发出的底层系统调用，导致某个本来合法的调用落在编译期白名单之外，被内核直接杀掉 | 已回滚——从 `extraFlags` 删掉 `-F 1`，保留不受影响的 `-r`（复用历史测量数据） | chrony 自身特性，2026-08-11 复查引入 | `journalctl -u chronyd`：SIGSYS 紧跟在 seccomp filter 加载日志后面就是特征；想复现的话在继续用 `pkgsMusl.chrony` 的前提下把 `-F 1` 加回去 |
| `preservation.preserveAt` 目录条目没显式写 `user`/`group`/`mode` | 线上 `/var/lib/chrony` 实际是 `0755 root:root`（`stat` 确认），而不是 NixOS chrony 模块自己在 `00-nixos.conf` 里设的 `0750 chrony:chrony`——chrony（只在 `chrony` 组，不在 `root` 组）落进这权限的 "other" 档：只有读+执行，没有写，导致它在自己的状态目录里建不了新文件（已有的、chrony 自己拥有的文件还能正常写）。是排查上面那条 `-F 1` 崩溃时顺带发现的 | `preservation` flake 模块（`nix-community/preservation`）默认每条 `directories` 都是 `user=root group=root mode="0755"`，除非单独覆盖。`/etc/tmpfiles.d/` 里 `preservation.conf` 按字母序排在 `00-nixos.conf` 后面（`p` > `0`），它的 `d` 行后跑、后写，把模块自己的加固默认值悄悄覆盖掉了。`unbound.service` 没这问题，因为它声明了 `StateDirectory=unbound`，systemd 每次启动服务都会重新校正——chrony 没有这个声明，tmpfiles 跑完之后没人再修 | 已修复——在 `preservation.nix` 里给 `/var/lib/chrony` 这条显式加上 `user = "chrony"; group = "chrony"; mode = "0750";`，对齐回 NixOS 模块自己的默认值。把列表里其它条目也挨个查了一遍同类问题：`bluetooth`/`power-profiles-daemon`/`upower`/`cloudflare-warp`/`fwupd-refresh` 都靠自己的 `StateDirectory=` 自我校正；`NetworkManager`/`nbfc_service` 本来就是以 root 身份跑的，`0755 root:root` 默认值正好对得上。chrony 是唯一真正踩坑的 | 本仓库自己的 `preservation.nix` vs. `nix-community/preservation` 的默认值 | 上线后 `stat -c "%a %U:%G" /var/lib/chrony` 应该是 `750 chrony:chrony`；别默认假设列表里其它没有 `StateDirectory=` 的服务就没事，得挨个查 |
| `init_on_free=1` 内核参数 | 没在这台机器上实测——凭社区文档里记录的分配器开销(不只清零分配出去的页，连释放的页也清零)对高频分配/释放场景(游戏引擎、GC 密集运行时)的冲击比只开 `init_on_alloc=1` 更大而按下不加 | KSPP 标准搭档,配 `init_on_alloc=1`(已保留)——free 侧清零历来是这对参数里更贵的那一半 | 未采纳——只保留 `init_on_alloc=1`；除非在 omen15 上真的跑一次前后帧率对比,否则不重新考虑 | nix-mineral / tails（2026-09-25 上游审查） | 未实测——需要一次可控的、分配密集场景的帧率基准测试 |
| `hardened_usercopy=1` 内核参数 | 没实测——凭每次 `copy_to_user`/`copy_from_user` 系统调用边界多一次边界检查的开销而按下不加 | KSPP 推荐的加固项，这颗 cachyos-bore-lto 内核没有默认编译开启 | 未采纳；除非有真实的系统调用密集型基准测试，否则不重新考虑 | nix-mineral（2026-09-25 上游审查） | 未实测 |
| `pti=on` 内核参数 | 没实测——按下不加是因为会覆盖掉这颗 AMD CPU 本来就有的自动豁免。`mitigations=auto` 本来就正确地不开 PTI（AMD 不受 Meltdown 影响）；强制 `pti=on` 图个"多一层保险"等于主动放弃这个真实的性能优势换取边际安全收益，而 PTI 的开销历来恰恰在系统调用/上下文切换密集的场景（比如游戏）最大 | nix-mineral 无条件应用 `pti=on`，哪怕在不受影响的 CPU 上也一样 | 未采纳——保留 AMD 的 `mitigations=auto` 豁免不动 | nix-mineral（2026-09-25 上游审查） | 未实测 |
| `security.doas.extraRules` wheel 规则的 `persist = true` | 不适用——不是 bug，是刻意的便利性/安全性取舍。OpenBSD 自己的 `doas.conf` 示例是 `permit keepenv :wheel`，不带 `persist`，也就是每次调用都重新要密码，哪怕同一个 shell 里隔几秒钟连续用 | `persist = true` 会把成功验证的结果缓存一段宽限期（类似 sudo 的 timestamp 行为）——比 OpenBSD 自己的默认更方便，但也更弱；在个人可信硬件的机队上，OpenBSD 那种威胁模型不明显适用 | 保留现状，图方便——写在这里是为了下次审查这份文档时看出这是权衡过的选择，不是漏改 | OpenBSD（2026-09-25 上游审查） | 不适用 |

| `networking.networkmanager.settings.connection."dhcp-send-hostname"` | 不会崩溃，不会导致 build 失败——就是静默被忽略。NetworkManager 只认带协议前缀的 key 名，裸的 `connection.dhcp-send-hostname` 根本不是 NM 认识的设置，这行代码加上去之后大概率就一直是空操作——意味着这条隐私设置表面上在，实际主机名可能一直在通过 DHCP 广播出去 | 查 NM 的 `nmcli`/keyfile 文档确认：真正的 key 是 `connection.ipv4.dhcp-send-hostname` 和 `connection.ipv6.dhcp-send-hostname`（按协议分开，前缀必须带）——`[connection]` 下裸的 `dhcp-send-hostname` 不是 NM 会解析的东西 | 已修复——拆成两个带正确前缀的 key（`privacy.nix`） | secureblue（2026-09-25 上游审查）——secureblue 自己的脚本是把 `ipv4.` 和 `ipv6.` 两个变体一起设的，正是这一点带出了这里漏前缀的问题 | 上线后 `nmcli -f 802-3-ethernet,ipv4,ipv6 connection show <profile> \| grep dhcp-send-hostname` 应该能看到两个带前缀的 key 都是 `no`；真正的证据是抓包看 DHCP 续租请求（Option 12 / 请求里没有主机名） |
| `passwd.rules.password.unix.settings.rounds = 65536` | 这次季度复查前一直没测过——`passwd`/`doas passwd` 改密码这条路径本该是坏的。已经实测复现(不是只凭文档推断)：`mkpasswd -m yescrypt -R 65536 -- x` → `crypt_gensalt: Invalid argument`，退出码 2。`-R 8`、`-R 11` 都能成功；`-R 5000` 同样报错 | `ENCRYPT_METHOD` 默认是 `YESCRYPT`（nixpkgs `shadow.nix`），pam_unix 的 `rounds=` 参数对 yescrypt 也生效（`pam_unix(8)` 确认）——但对 yescrypt 来说这不是轮数，是 cost factor，硬性范围 `1-11`（`login.defs(5)` 的 `YESCRYPT_COST_FACTOR` 一节确认）。`65536` 是 SHA-crypt 量级的值，对 yescrypt 从来就不合法；libxcrypt 的 `crypt_gensalt()` 直接拒绝，不会静默截断 | 已修复——改成 `8`，跟新加的 `security.loginDefs.settings.YESCRYPT_COST_FACTOR = 8` 保持一致 | 本仓库自己的 `security.nix`（这个值的来源不清楚——大概率是从 SHA-crypt 时代的加固参考里照抄，没针对 yescrypt 调整） | `mkpasswd -m yescrypt -R <n> -- x`——n 在 1-11 内退出码 0 并产出 `$y$...` 哈希，超出范围报 `crypt_gensalt: Invalid argument` 退出码 2；上线后记得真的跑一次 `passwd`/`doas passwd` 确认改密码成功，不能只看 build 过了 |

| `pam_faillock` 账号锁定 + `pwquality` 密码强度检查 | 不适用——没试过，是权衡后主动否掉的决定，不是踩坑 | 这个机队 SSH 已经全走 key（`PasswordAuthentication=false`），两个机制要防的爆破/弱密码面在远程这条路上本来就接近零；`faillock` 真正的风险是单人管理的机器打错密码把自己锁外面——oci 尤其糟，是无头远程机，锁死了只能靠 Oracle Cloud 的 VNC 控制台，没法快速重试 | 未采纳 | kicksecure / secureblue（2026-09-25 上游审查） | 不适用 |
| oci：nftables `synproxy` + 按源 IP `connlimit`（SYN flood / 连接数上限加固） | 不适用——没试过，权衡后选择维持现状 | `net.ipv4.tcp_syncookies=1`（`security.nix:95`）已经零成本覆盖了这条要加的核心威胁——SYN flood 打爆 backlog 队列；`crowdsec-firewall-bouncer` 也已经在做 IP 级别封禁。上 nftables 版本意味着把 oci 的防火墙后端整个从 `networking.firewall`（iptables）迁走，有真实风险打断 `crowdsec-firewall-bouncer` 插规则（大概率是照着 iptables 写的），`connlimit` 也可能误伤真实 Ente 客户端的多并发连接——已有覆盖的基础上不值这个成本 | 未采纳——保持 `networking.firewall`（iptables），NixOS 自带的临时防火墙操作命令继续能用 | grapheneos-infra（2026-09-25 上游审查） | 不适用 |

| `iw-set-regdomain`（按时区自动设 WiFi 监管域） | 目前在所有主机上都是永久空操作——实测确认：跑一下编译出来的脚本，`journalctl -t iw-set-regdomain` 显示 `Timezone is UTC, with no associated country. Not setting wireless regulatory domain.` | `core.nix:104` 全队默认 `time.timeZone = lib.mkDefault "UTC"`，没有主机覆盖它。脚本（照 Pop!_OS 原版搬的，只改了 tzdata 的 nix store 路径而不是原版假设的 `/usr/share/zoneinfo/`）从 `/etc/localtime` 反查国家，遇到 UTC/GMT 等本来就设计成"无对应国家"——这是设计如此,不是 bug | 保留——`systemd.paths` 盯着 `/etc/localtime`，一旦有人跑 `timedatectl set-timezone <Zone>`（比如出国时）就会正常触发；只是在那之前一直不干活 | pop-default-settings（2026-09-25 上游审查） | `/etc/localtime` 变化后或开机时看 `journalctl -t iw-set-regdomain` |

## C. 上游模块与内核版本打架

| 现象 | 根因 | 处置 |
|---|---|---|
| 模块 meta.broken：跟不上锁定内核版本 | 上游模块（如 LKRG、tirdad）对新内核 API 支持滞后 | 升级内核前先查对应上游是否支持（见 `hosts/isolive/isolive.nix` 注释）；CI 会挡掉 build 失败 |
| omen15：独显一直不休眠，空闲 18–22 W 而不是 9–10 W。`/proc/driver/nvidia/gpus/0000:01:00.0/power` 显示 `Runtime D3 status: Not supported`，`runtime_status` 一直是 `active` | `nvidia-open` 620.73.04（nixpkgs 26.11 的 `stable`）在这台笔记本（RTX 3060 + Ryzen，xanmod 7.3.x；cachyos 7.3.6 同样）上，探测阶段就把 fine-grained RTD3 关掉了。xanmod 上的 `595.112.07` 能开启。正式版驱动不打印原因。`595.45.04`（`nvidiaPackages.beta`）在内核 7.3.10 上编译失败（缺 `linux/of_gpio.h`）。**不是原因**：niri、lactd、nvidia-powerd 占着设备；`nvidia-off` 启动项只是绕开问题 | 驱动在 `flake/hosts/omen15/omen15.nix` 固定为 595.112.07。状态行为 `Not supported` 时，`gpu-power off` 不重启拔掉独显，`gpu-power on` 恢复（`dot_local/bin/executable_gpu-power`；有进程占着独显时拒绝执行）。Flatpak 程序需要与主机驱动版本一致的 `org.freedesktop.Platform.GL.nvidia-<版本>` 扩展。每次升级内核或 nixpkgs 后重测状态行 | 开机后 `head -1 /proc/driver/nvidia/gpus/0000:01:00.0/power` = `Enabled (fine-grained)`，`power/runtime_status` = `suspended`，亮度 50% 时 `power_now` 约 9–10 W；`nvidia-smi` 能唤醒，25 秒内又回到 suspended |
| omen15：写在 `boot.extraModprobeConfig` 里的 `NVreg_PreserveVideoMemoryAllocations=0` 不生效（`/proc/driver/nvidia/params` 显示 1） | `hardware.nvidia.powerManagement.enable` 让 nixpkgs 在它后面追加 `NVreg_PreserveVideoMemoryAllocations=1`，modprobe 取最后一行 | 改用 `hardware.nvidia.moduleParams.nvidia.NVreg_PreserveVideoMemoryAllocations = lib.mkForce 0` | 开机后 `grep Preserve /proc/driver/nvidia/params` |

## 实验纪律（怎么避免"机器起不来"）

1. 默认滚动顺序：**oci → rpi → omen15**（服务器炸了损失最小，主力笔记本最后上）
2. 直连机器上：NixOS 有 generation 回滚兜底（`nixos-rebuild list-generations` + 开机引导菜单选旧 generation），但**只有换掉崩溃参数的那一代才能救回来**——所以一次只改一个设置组
3. 远程机器（oci/rpi）：先 `nixos-rebuild build`（不 activate），确认 build 通过再 switch；换内核参数这类启动期设置时，准备好 rescue 手段（Oracle Cloud 的 VNC/console、rpi 的串口）
4. 新设置上机前先在 `nix flake check` + CI 构建矩阵过一遍（它们不启动系统，但能挡掉拼写/类型错误）