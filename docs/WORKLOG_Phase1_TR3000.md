# 工作日志：随身翻路由器项目（Phase 1 — Cudy TR3000 256MB）

- **日期**：2026-11-18 ~ 2026-11-19
- **阶段目标**：完成 Cudy TR3000 256MB 的 OpenWrt/ImmortalWrt 刷机、透明代理（Clash 订阅）、防冷启动校时及家庭/5G 双网零偷跑自动切换架构，使其在家庭网络下达到“开机即用、连上即可访问 Google”的完全体状态，并为 Phase 2 接入中兴 F50 做好全部驱动与守护脚本预置。
- **阶段状态**：✅ **Phase 1 全部完成并通过验收**

---

## 一、对话概要与核心需求演进

1. **初始目标**：
   - 手头拥有一台 **Cudy TR3000**（AX3000 双频便携 Wi-Fi 6，2.5G WAN + 1G LAN + USB 3.0，5V 3A）与一台 **中兴 F50**（初代标准版，型号核准码 `%%%%%%%`，5V 2A）。
   - 希望打造开机即联网、连上即可无感访问外网的随身透明代理路由器；支持双网络源（在家接家庭宽带，外出用中兴 F50 USB 共享）。
2. **关键决策确认**：
   - **硬件核验**：确认 TR3000 为 **256MB NAND 闪存版**（SN：`%%%%%%%`，原厂固件 `2.4.21-20251009-115734`）；中兴 F50 为初代标准版（`%%%%%%%`）。
   - **分阶段实施**：Phase 1 先完整搞定 TR3000 并在家庭网络下稳定跑通随身翻；Phase 2 再刷机改造中兴 F50（倾向 **路线 A：`B09 + Root + UFI-TOOLS`** 稳健版，关闭 F50 自身 Wi-Fi 并与 TR3000 联调 USB 切换）。
   - **双网切换策略**：家庭宽带廉价、F50 按流量计费——在家宽带正常时 **0 字节使用 F50 流量**；当拔掉网线或家庭宽带断网时，自动切换至 F50 救急；宽带恢复后立刻切回并关闭 F50 接口。
   - **代理生态**：使用现成机场 **Clash/Mihomo 订阅链接**。
   - **执行模式**：用户协助完成硬件接线与必要信息提供，下载、校验、刷机、配置、脚本部署与连通性验证全部由自动化脚本与 SSH 执行完成。

---

## 二、本次最终落地方案（Phase 1 详细实录）

### 1. 网络与系统拓扑

```text
                      ┌── [2.5G WAN口: eth0 / wan, metric=10] ──▶ 家庭主路由 (%%%%%%%) -> 光猫 (192.168.1.1)
                      │
手机/电脑 ──Wi-Fi 6──▶│  Cudy TR3000 256MB (ImmortalWrt 24.10.6)
 (5GHz优先)  (LAN口)  │  LAN: %%%%%%%/24  |  透明代理: OpenWrt-nikki (Mihomo Meta v1.19.32)
                      │  守护: wan-failover-watchdog (零 mwan3 冲突 / 在家 0 流量)
                      └── [USB 3.0口: usbwan, metric=20, auto=0] ─▶ 中兴 F50 (192.168.0.1, Phase 2 接入)
```

### 2. 硬件批次防变砖核验（关键里程碑）
- **序列号解析**：Cudy 新标签 `S000` 格式中，第 9–12 位为生产年周（`YYWW`）。本机 SN `%%%%%%%` 对应批次 **`%%%%%%%`**。
- **新闪存风险排查**：2025 年 11 月（`2543`）起 Cudy 部分 128MB AX3000 机型更换了 ESMT `F50L1G41LC`（1Gb = 128MB）闪存，刷旧版过渡固件会不开机。经查阅 Cudy 官方 FAQ（官方对同系列 `TR3000-256MB V1.0` 机主回复）并解包二进制确认：
  - 256MB 版不受 `F50L1G41LC` 128MB 芯片坑影响；
  - Cudy 官方 Google Drive 中 `TR3000 256MB Flash V1 (not for TR3000 V1)` 目录下的 `cudy_tr3000-256mb-v1-sysupgrade.bin`（12.63 MB，MD5 `93615f1c40cdd64179753aee5a32aa06`，内含设备标识 `cudy,tr3000-256mb-v1` / `%%%%%%%`）即为正确官方过渡固件。

### 3. 串联无失联接线与两步无损刷机
- **接线方案**：由于台式机仅有单有线网口（无 Wi-Fi 网卡），采用 **串联接法**（`家庭主路由网线 → TR3000 2.5G WAN 口`，`TR3000 1G LAN 口 → 电脑网口`），避免直接接主路由 LAN 引发 DHCP 抢发冲突，也避免接主路由 WAN 被防火墙屏蔽后台。每次刷机重启约 60 秒后 WAN DHCP 自动通网。
- **Step 1：原厂 Cudy 2.4.21 → 官方 OpenWrt 过渡固件**
  - 解析 Cudy 前端 `sysauth.js` 认证逻辑：`sha256(sha256(password + salt) + token)`。
  - 通过 `/cgi-bin/luci/admin/system/upgrade` 上传官方过渡固件，通过原厂 RSA 签名和 MD5 校验。
  - **踩坑与解决**：发现原厂点击 `Proceed` 按钮仅返回确认弹窗 HTML，真正触发写入闪存和重启的是弹窗 JS 发出的二段请求 **`GET /cgi-bin/luci/admin/system/reboot/apply?upgrade=true`**。补齐该调用后，路由器 64 秒顺利重启进入 OpenWrt 23.05 过渡环境并开启 `dropbear` SSH（详见 `logs/phase1-tr3000/cudy_flash_step1.log`）。
- **底层硬件安全备份**：在过渡 OpenWrt 下第一时间通过 `dd` 完整备份了全部 5 个底层关键 MTD 分区至 `backup/`：
  - `mtd0 (BL2)`、`mtd1 (u-boot-env)`、`mtd2 (Factory 无线校准)`、`mtd3 (bdinfo)`、`mtd4 (FIP)`，并生成 `SHA256SUMS.txt`。
- **Step 2：过渡 OpenWrt → 官方云定制 ImmortalWrt `24.10.6`**
  - 调用 ImmortalWrt 官方 Attended Sysupgrade (ASU) API（`https://sysupgrade.immortalwrt.org/api/v1/build`），基于 `24.10.6` / `mediatek/filogic` / `cudy_tr3000-256mb-v1` 云编译纯净官方镜像（共 65 个包，17.7 MB，SHA256 校验通过）：
    - **中兴 F50 全套 USB 驱动**：`kmod-usb-net-rndis`、`kmod-usb-net-cdc-ether`、`kmod-usb-net-cdc-ncm`、`kmod-usb-net-qmi-wwan`、`kmod-usb-net-cdc-mbim`、`usbutils`
    - **Nikki/Mihomo 全套内核依赖**：`ca-bundle`、`curl`、`yq`、`ip-full`、`kmod-inet-diag`、`kmod-nft-socket`、`kmod-nft-tproxy`、`kmod-tun`、`kmod-dummy`
    - **中文界面与运维工具**：`luci`、`luci-i18n-base-zh-cn`、`luci-i18n-firewall-zh-cn`、`openssh-sftp-server`
  - 经 `sysupgrade -T` 完整性预检通过后执行 `sysupgrade -n`，52 秒成功启动进入 `ImmortalWrt 24.10.6 r33869-cf234f8de6d5`（详见 `logs/phase1-tr3000/cudy_flash_step2.log`）。

### 4. 透明代理（OpenWrt-nikki）与冷启动优化
- **离线部署**：提前下载 `OpenWrt-nikki v1.26.2`（`aarch64_cortex-a53-openwrt-24.10`）离线包（`mihomo-meta 1.19.32`、`nikki`、`luci-app-nikki`、`luci-i18n-nikki-zh-cn`）并预置 `geoip.metadb`、`geosite.dat`、`geoip.dat`、`ASN.mmdb` 及 `Zashboard` 面板至 `/etc/nikki/run/`，彻底避免首次启动在裸网直连下载 GitHub 资源卡死。
- **开机即翻关键调优**：
  - 将 `nikki.subscription.prefer` 设为 **`local`**（本地已缓存订阅配置），保证户外无预存外网通道冷启动时 10 秒内直接拉起代理。
  - 配置 `scripts/router/99-ntp-sync.hotplug`（部署于 `/etc/hotplug.d/iface/99-ntp-sync`）+ 国内高速 NTP（`ntp.aliyun.com` / `ntp.tencent.com`），并将 NTP 域名加入 `fake_ip_filters`，解决 TR3000 无主板时钟电池导致冷启动 TLS 证书时间校验失败的顽疾。
  - 开启 `selection_cache='1'`，切换节点后断电重启自动保留选择。

### 5. 家庭优先 + F50 零偷跑双网自动切换架构
- **为什么弃用 `mwan3`**：
  1. `mwan3` 的策略路由打标（mangle/nftables）容易与 `OpenWrt-nikki` 的透明代理规则冲突；
  2. `mwan3` 对备用接口持续发心跳 ping 会导致在家期间持续偷跑 F50 流量。
- **自研轻量方案**：`scripts/router/wan-failover-watchdog.sh` + `scripts/router/wan-failover.init`（procd 托管）
  - `wan` 设 `metric 10`；`usbwan` 设 `metric 20` 且 **`auto='0'`**（确保在家冷启动期间也不会主动拨号 F50）；已将 `usbwan` 加入防火墙 `wan` 区域。
  - **家庭宽带健康时**：强制保持 `usbwan` 为 DOWN（严格 0 字节 F50 流量），每 10 秒仅通过有线 `wan` 网卡向专用探测 IP（`119.29.29.29` / `114.114.115.115`，刻意避开 Nikki 默认 DNS `223.5.5.5` / `223.6.6.6`）发起 ICMP 探测。
  - **拔网线或家庭宽带连续 3 次探测失败（~30s）**：仅在检测到 USB 网卡实际插入时拉起 `usbwan`，同时将失效 `wan` 默认路由降权至 `metric 100` 并为两个探测 IP 保留有线主机路由，实现无缝切至 F50 且持续监测家庭宽带是否恢复。
  - **家庭宽带连续 2 次探测恢复**：立即恢复 `wan` 默认路由 `metric 10`、清除探测主机路由，并 `ifdown usbwan` 立刻切断 F50 流量。

### 6. 无线、安全与持久化收尾
- **无线规划**：5GHz 设为满血 `HE160`（信道 36，WPA2/WPA3 Mixed，SSID `%%%%%%%`），作为主力推荐频段以避开 USB 3.0 电磁干扰；2.4GHz 设为 `HE20`（信道 1，SSID `%%%%%%%`）兼顾老旧设备。
- **网段隔离**：将 LAN IP 从 `192.168.1.1` 迁移至独立网段 **`%%%%%%%/24`**（详见 `logs/phase1-tr3000/lan_switch_88.log`），彻底避开光猫 `192.168.1.1`、家庭主路由 `%%%%%%%`、酒店常见 `192.168.0/1.x` 以及中兴 F50 `192.168.0.1`。
- **升级持久化**：已将自定义脚本与订阅/节点缓存写入 `/etc/sysupgrade.conf`，并拉取完整配置包 `backup/tr3000_immortalwrt_24.10.6_final_backup.tar.gz`（含 47 个配置文件/脚本）。

### 7. 最终验收实测指标
| 验证项 | 实测结果 |
| :--- | :--- |
| 系统版本 | `ImmortalWrt 24.10.6 r33869-cf234f8de6d5` (`cudy,tr3000-256mb-v1`) |
| Google 连通性 (`generate_204`) | `HTTP 204`，`314 ms`（透明代理生效，无需客户端开梯子） |
| YouTube 连通性 (`generate_204`) | `HTTP 204`，`516 ms` |
| 百度国内直连 | `HTTP 200`，`281 ms`（分流规则：`GEOIP,CN,DIRECT` + `MATCH,Proxy`） |
| Nikki 下双网探针兼容性 | `ping -I eth0 119.29.29.29`：`10.8 ms`，`0% loss`（零冲突） |
| Zashboard & LuCI 面板 | `http://%%%%%%%` 与 `http://%%%%%%%:9090/ui/` 均返回 `HTTP 200` |
| 资源余量 | `/overlay` 可用 `114.7 MB / 182.6 MB`（65% 空闲）；内存可用 `263 MB / 490 MB` |

---

## 三、参考与备选方案汇总

### 1. Cudy TR3000 相关参考项目（备选与进阶）
| 方向 | 项目 / 来源 | 特点与适用场景 |
| :--- | :--- | :--- |
| **主线/官方基线** | [OpenWrt TR3000 Techdata](https://openwrt.org/toh/cudy/tr3000) / [ImmortalWrt](https://github.com/immortalwrt/immortalwrt) | 本次采用方案；纯净安全、支持 ASU 云定制，256MB 版免改 U-Boot |
| **新闪存/自动编译** | [weekdaycare/immortalwrt-mt7981-cudy-tr3000](https://github.com/weekdaycare/immortalwrt-mt7981-cudy-tr3000) | GitHub Actions 自动构建，跟进新闪存（SN 2544+）与 U-Boot |
| **128MB 版大分区** | [regacc2020/cudy-tr3000-112m-uboot-share](https://github.com/regacc2020/cudy-tr3000-112m-uboot-share) | 仅 128MB 机型需要扩充 112M 大分区时参考（256MB 版无需使用） |
| **256MB 第三方固件** | [Leamon-Lee/cudy-tr3000-256mb-kwrt-openwrt](https://github.com/Leamon-Lee/cudy-tr3000-256mb-kwrt-openwrt) / [supacode-org/supacudy](https://github.com/supacode-org/supacudy) | Kwrt 资料库 / 集成现代 UI + AdGuard Home + Tailscale 的社区定制版 |
| **闭源无线驱动构建** | [bnaand/immortalwrt-mt798x-cudy-tr3000-6.6](https://github.com/bnaand/immortalwrt-mt798x-cudy-tr3000-6.6) / [hanwckf/immortalwrt-mt798x](https://github.com/hanwckf/immortalwrt-mt798x) | 追求 MTK 闭源硬件转发/无线极致性能时参考 |
| **其他透明代理插件** | [immortalwrt/homeproxy](https://github.com/immortalwrt/homeproxy)（sing-box）、[vernesong/OpenClash](https://github.com/vernesong/OpenClash)、[Openwrt-Passwall/openwrt-passwall](https://github.com/Openwrt-Passwall/openwrt-passwall) | 若未来改用 sing-box 订阅可选 HomeProxy；若需深度自定义规则可选 OpenClash |

### 2. Phase 2 预备方案：中兴 F50（初代标准版 `%%%%%%%`）刷机与联调

| 对比维度 | **路线 A（已选定推荐）：`B09 + Root + UFI-TOOLS`** | **路线 B（极客备选）：`mu300-linux` 双系统** |
| :--- | :--- | :--- |
| **核心仓库** | [kanoqwq/UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS) / [kandazh/ZTE-f50-ufi-tools](https://github.com/kandazh/ZTE-f50-ufi-tools) / [dikeckaan/zte-f50-toolkit](https://github.com/dikeckaan/zte-f50-toolkit) / [Daniel-Hwang/U20-F50](https://github.com/Daniel-Hwang/U20-F50) | [dikeckaan/mu300-linux](https://github.com/dikeckaan/mu300-linux) |
| **形态与优势** | 保留原厂 Android 13 + 5G 基带高稳定性；通过 `192.168.0.1:2333` 高级后台**永久关闭 F50 自身 Wi-Fi 与指示灯**、免重启锁 5G 频段/小区、看 RSRP/SINR、禁用 OTA 更新、监控温度与短信转发 | 通过备用 **TF 卡**（或内置空间）双系统运行原生 OpenWrt/Ubuntu；支持切换更高效的 **CDC-NCM** USB 网卡协议；F50 脱离 TR3000 单独出门也可自建代理；拔卡即可退回原厂 Android |
| **安全铁律** | 降级或 Root 前必须先完整备份原机分区与 `prodnv` / IMEI 串号，完成后关闭官方 OTA | 同左（前提为已 Root + 已备份 `prodnv`） |

#### Phase 2 待办清单（下次继续时直接从这里开始）
1. 将中兴 F50 通过 USB 接上电脑（无需插 SIM 卡即可），读取当前固件版本（判断是否需先降级至兼容性最佳的 `B09`）。
2. 全分区与 `prodnv` / IMEI 备份至本地 `backup/f50/`（已加入 `.gitignore`，切勿公开上传）。
3. 开启 ADB、Root 并部署 `UFI-TOOLS`，关闭 F50 自身 Wi-Fi、指示灯与官方 OTA 自动更新。
4. 将 F50 插到 TR3000 的 USB 3.0 口，核对 OpenWrt 识别出的实际网卡名（`usb0` 或 `eth2`），按需微调 `network.usbwan.device` 并**实机演练「拔家庭网线 → 自动切 F50 → 插回网线 → 自动切回并关闭 F50」全链路测试**。
5. 供电与散热实测：由于 TR3000（5V 3A）+ F50（5V 2A）高负载峰值可能超 15W，若单线直连大流量出现掉线，采用短粗带屏蔽 USB 3.0 线或 Y 型独立供电分离线 + F50 散热片解决。
