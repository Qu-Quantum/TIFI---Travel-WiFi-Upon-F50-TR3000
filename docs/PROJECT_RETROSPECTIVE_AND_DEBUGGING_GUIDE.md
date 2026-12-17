# Cudy TR3000 (256MB) + 中兴 F50 便携双网随身翻路由器：完整方案回顾、代码架构与实战排障指南

> 本文档完整记录了将 **Cudy TR3000 256MB（ImmortalWrt 24.10.6 + OpenWrt-nikki）** 与 **中兴 F50（初代标准版 B09 + Magisk + UFI-TOOLS）** 打造成「开机有网、在家优先家庭宽带且零偷跑移动流量、拔线/外出自动无缝切 F50、侧面物理拨盘一键启停全局随身翻、2×2 四态 LED 一眼判网、节点全自动测速择优与防污染纠偏」随身路由器的全过程，重点沉淀了我们在真实硬件联调中踩过的 **12 个典型深坑**、排查证据链与最终落地方案。

---

## 一、最终系统架构与核心特性

### 1.1 硬件清单（BOM）
| 组件 | 型号 / 规格 | 说明 |
| :--- | :--- | :--- |
| **主路由器** | **Cudy TR3000 256MB v1**（MT7981BA / 512MB RAM / 256MB NAND / 2.5G WAN + 1G LAN + USB 3.0） | 批次 `%%%%%%%`，刷入云定制 **ImmortalWrt 24.10.6**（内核 `6.6.133`） |
| **便携移动基带** | **中兴 F50 初代标准版**（硬件版本 `%%%%%%%`，型号核准码 `%%%%%%%`） | 降级并 Root 至 **B09** + **Magisk** + **UFI-TOOLS V4.1.5** |
| **供电与连接** | TR3000 原装 **5V/3A** 电源 + 普通 USB A-to-C 线（USB 2.0 `480M` CDC-ECM） | 单线供电 + 数据直连，无需拆机改焊、无需 6V 危险升压 |

### 1.2 系统拓扑与控制闭环

```mermaid
flowchart LR
    Client["手机 / 电脑<br/>Wi-Fi 6 (5GHz 160MHz) / 1G LAN"] --> TR3000

    subgraph TR3000["Cudy TR3000 (ImmortalWrt 24.10.6 | LAN: %%%%%%%)"]
        Switch["侧面物理拨盘 (gpio-512 / BTN_0)<br/>左: 纯直连 | 右: 全局随身翻"] --> Sync["nikki-switch-sync.sh<br/>1s 防抖 + 开机同步 (S95)"]
        Sync --> Nikki["OpenWrt-nikki / Mihomo v1.19.32<br/>GLOBAL + 全 TUN (MTU 1400)<br/>分层自动择优 + TLS/QUIC Sniffer"]
        Watchdog["wan-failover-watchdog.sh (S96)<br/>10s 探测 + MAC 去重 + 切网清连接/重测"] --> LED["tr3000-led-sync.sh<br/>2x2 四态硬件 LED (白/红 × 常亮/慢闪)"]
        Sync --> LED
    end

    TR3000 -- "2.5G WAN (eth0, metric 10)" --> HomeWAN["家庭主路由 / 宽带<br/>正常时优先走宽带"]
    TR3000 -- "USB CDC-ECM (eth2, metric 20, auto=0)<br/>独立 LAA MAC %%%%%%%" --> F50["中兴 F50 (192.168.0.1)<br/>关闭自带 Wi-Fi/FOTA | 仅宽带断线时拉起"]
```

### 1.3 最终交互体验一览
- **在家零偷跑**：宽带健康时强制保持 `usbwan (eth2)` 处于 `DOWN` 状态，经多次跨时段计数器验证严格 **0 字节** 移动流量偷跑。
- **断网秒级无缝切 F50**：拔掉宽带网线（约 4 秒）或宽带故障（3 次探测约 30 秒）自动拉起 F50，同时自动清空 Mihomo 残留连接并立即触发新运营商下的节点测速；插回宽带连续 2 次探测恢复后立刻切回并关闭 `eth2`。
- **物理拨盘开关（正放、正视侧面拨盘）**：
  - **向右拨**：启动 Nikki 透明代理（`GLOBAL` 全局 + 全 `TUN` + 分层全自动测速择优）；
  - **向左拨**：完全停止 Nikki 并卸载 `nftables` 劫持表（纯线速直连路由，彻底避免与电脑端代理软件重叠）；
  - **断电记忆**：开机 `S95nikki-switch` 早于 `S99nikki` 读取 `gpio-512` 实时电平，开机即与物理拨盘位置严格一致。
- **2×2 四态 LED 矩阵**：
  - ⚪ **白灯常亮**：左拨直连 + 底层网络正常
  - ⚪ **白灯慢闪**（亮 1s / 灭 1s）：右拨随身翻 + 底层网络与代理出口 `generate_204` 均正常
  - 🔴 **红灯常亮**：左拨直连 + 宽带与 F50 均不可用
  - 🔴 **红灯慢闪**（亮 1s / 灭 1s）：右拨随身翻 + 底层断网 **或** 代理出口连续 2 次连不上外网 `204`（或 Mihomo 异常退出）

---

## 二、开源基础、原创边界与社区参考声明

> **版权与归属声明**：本项目本质上是一套建立在多个成熟开源项目之上的**系统集成、工程修补与自动化胶水方案**。底层的路由器系统、透明代理内核、Web 面板、Android Root 框架及 F50 工具箱均归属于各自上游开发者；本仓库**仅包含**我们在联调中编写的 Shell/Python 集成脚本、配置模板、硬件联动状态机与排障记录，不重新分发任何上游固件或二进制文件。

### 2.1 边界划分：上游基础 vs 本项目核心改进
| 层面 | 上游开源基础（非本项目原创） | 本项目做的关键改进与解决的问题 |
| :--- | :--- | :--- |
| **路由器底座** | [ImmortalWrt 24.10.6](https://github.com/immortalwrt/immortalwrt) + Cudy 官方过渡固件（[OpenWrt TR3000 Techdata](https://openwrt.org/toh/cudy/tr3000)） | 编写主机端两步刷机辅助脚本（补齐 Cudy 原厂二段 `reboot/apply?upgrade=true` 触发逻辑）、无 RTC 电池冷启动即刻国内 NTP 校时热插拔、内核级永久禁 USB 自动休眠 |
| **双网切换与 USB 驱动** | Linux 内核 `cdc_ether`/`rndis_host` 驱动 + OpenWrt `netifd` / `ubus` | 弃用与透明代理打架且偷跑流量的 `mwan3`，自研 `wan-failover-watchdog.sh`：宽带正常时物理关闭 `eth2`（0 字节偷跑）；**自动修正 ZTE F50 CDC-ECM 同 MAC 冲突（消除 2,168 次内核网桥报错）**；切网自动清空 Mihomo 旧连接并即时重测节点；改用实测 100% 回 ICMP 的专用探针 IP |
| **物理开关与四态指示灯** | Linux `gpio-keys` / `kmod-gpio-button-hotplug` / `kmod-leds-gpio` 内核驱动 | 接管 TR3000 侧面拨盘 `gpio-512 (BTN_0)` 与白/红双 LED，实现 1 秒机械消抖 + 原子锁电平收敛状态机 + `S95` 开机抢先同步 + 2×2 四态（直连/随身翻 × 正常/异常，含外网 204 代理探测）幂等灯控 |
| **透明代理与自动择优** | [OpenWrt-nikki](https://github.com/nikkinikki-org/OpenWrt-nikki) + [Mihomo Meta](https://github.com/MetaCubeX/mihomo) + [Zashboard](https://github.com/Zephyruso/zashboard) | 基于 Nikki 原生 `mixin.yaml` 设计双层 `fallback + url-test`（屏蔽高倍率 `x10` 与 AI 受限地区节点且更新订阅不丢失）；定位并修补 4G 移动网下的三大隐蔽坑：`dns.respect-rules` 修海外 DoH 解析死锁、`tun_mtu=1400 / tun_gso=0 / 关 IPv6` 修后量子 TLS 1.3 大包黑洞、`HTTP/TLS/QUIC Sniffer` 纠偏 App 缓存污染假 IP |
| **中兴 F50 侧优化** | [Magisk](https://github.com/topjohnwu/Magisk) + [UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS) + [spreadtrum_flash](https://github.com/ilyakurdyukov/spreadtrum_flash) 社区工具链 | 编写 `scripts/f50/99-ufi-tools-root.sh`：在 UFI-TOOLS 基础上修补 IPv6 loopback 拦截 `::1:5555` 导致的 `adbd` 无限重启/USB 断连循环，通过 PATH 拦截器阻止 `setprop ctl.restart adbd`，永久禁用 FOTA/自带 Wi-Fi 并守护 UFI-TOOLS/`ttyd`/`kano_root_shell.sock` |

### 2.2 直接采用的上游开源项目与致谢
| 类别 | 项目 / 来源 | 采用版本 | 在本项目中的角色 |
| :--- | :--- | :--- | :--- |
| **路由器系统** | [immortalwrt/immortalwrt](https://github.com/immortalwrt/immortalwrt) & [Attended Sysupgrade (ASU)](https://firmware-selector.immortalwrt.org/) | `24.10.6` (`mediatek/filogic`, 内核 `6.6.133`) | 通过官方 ASU API 云定制集成全套 USB 网卡驱动（`cdc-ether`/`rndis`/`ncm`/`qmi`/`mbim`）与 Nikki 内核依赖的纯净镜像 |
| **官方过渡指南** | [OpenWrt TR3000 Techdata](https://openwrt.org/toh/cudy/tr3000) & Cudy 官方过渡固件 | `cudy_tr3000-256mb-v1-sysupgrade.bin` | 原厂固件无损过渡至 OpenWrt（256MB 版免拆机、免改 U-Boot） |
| **透明代理框架** | [nikkinikki-org/OpenWrt-nikki](https://github.com/nikkinikki-org/OpenWrt-nikki) | `v1.26.2` (`nikki 2026.10.10-r1`) | OpenWrt 原生 nftables 透明代理封装，提供 `mixin.yaml` 持久化注入与 TUN/Fake-IP 集成 |
| **代理内核** | [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) | `v1.19.32` (`arm64`, `with_gvisor`) | 执行 `GLOBAL` 全局代理、TUN 虚拟网卡、`url-test`/`fallback` 自动择优及 HTTP/TLS/QUIC 域名嗅探 |
| **Web 管理面板** | [Zephyruso/zashboard](https://github.com/Zephyruso/zashboard) | 离线预置版 | 路由器 `:9090/ui/` 可视化面板，查看实时节点延迟、流量与连接 |
| **F50 刷机与 Root 生态** | [dikeckaan/zte-f50-toolkit](https://github.com/dikeckaan/zte-f50-toolkit)、[ilyakurdyukov/spreadtrum_flash](https://github.com/ilyakurdyukov/spreadtrum_flash)（定制 `spd_dump`）、[topjohnwu/Magisk](https://github.com/topjohnwu/Magisk) | B09 ROM + Magisk Canary `28103` | 全分区与 `prodnv` 备份、降级至 B09 并注入 Magisk Root |
| **F50 后台与工具链** | [kanoqwq/UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS)（并参考 [kandazh/ZTE-f50-ufi-tools](https://github.com/kandazh/ZTE-f50-ufi-tools) / [Daniel-Hwang/U20-F50](https://github.com/Daniel-Hwang/U20-F50)） | `V4.1.5` | 提供 `:2333` 管理后台、AT 指令接口及内置 `ttyd`/`socat`/`sendat`；远程调试时依据其 APK 内公开的 `ufi_req.go`/`zreq.go` 签名协议调用接口，未修改其核心代码 |

### 2.3 排障与选型期间参考、对比或证伪的论坛资料与 GitHub Issues
| 主题 | 参考来源（论坛 / 仓库 / Issue） | 我们从中参考、对比或证伪了什么 |
| :--- | :--- | :--- |
| **TR3000 USB 供电限流与改焊讨论** | 恩山无线论坛：[TR3000 供电/USB 讨论帖 #8411822](https://www.right.com.cn/forum/thread-8411822-1-1.html)、[讨论帖 #8470403](https://www.right.com.cn/forum/thread-8470403-1-1.html)；硬件分析文章：[liux.pro/av106](https://liux.pro/av106) | 参考了 TR3000 USB 限流芯片 `U22 (TMI6263BH)`（限流电阻公式与微秒级响应特性）的电路拆解，对比了社区的改阻容方案与“6V 诱骗头升压”方案；对照 `TMI6263BH`（推荐输入 `2.5–5.5V`）与 F50 `SGM41513`（VBUS OVP `5.5V/6.5V`）规格后，**明确排除了存在烧机风险的 6V 升压做法**。 |
| **F50 假过压重启 & Linux 双系统对比** | [dikeckaan/mu300-linux](https://github.com/dikeckaan/mu300-linux) 及 [Issue #225](https://github.com/dikeckaan/mu300-linux/issues/225) | 一方面作为 F50 TF 卡原生 Linux/OpenWrt 双系统备选方案对比（本次优先保留原厂 Android 基带稳定性）；另一方面排查“供电电压超限”假说时核实 `#225` 的 `POWER_SUPPLY_HEALTH=Over voltage` 仅发生在主线 Linux 内核，**证伪了“F50 在 Android B09 下因过压重启”的误判**。 |
| **TR3000 稳定性与新批次闪存排查** | [immortalwrt/immortalwrt#1764](https://github.com/immortalwrt/immortalwrt/issues/1764)、[#1770](https://github.com/immortalwrt/immortalwrt/issues/1770)、[hyqhyq3/openwrt-cudy-tr3600#1](https://github.com/hyqhyq3/openwrt-cudy-tr3600/issues/1)、[weekdaycare/immortalwrt-mt7981-cudy-tr3000](https://github.com/weekdaycare/immortalwrt-mt7981-cudy-tr3000) | 核实 Cudy `2543+` 128MB 批次 ESMT `F50L1G41LC` 闪存风险（确认 256MB 版免疫），以及便携路由 USB/无线长期稳定性经验。 |
| **UFI-TOOLS 稳定性与 ADB 问题排查** | [kanoqwq/UFI-TOOLS#152](https://github.com/kanoqwq/UFI-TOOLS/issues/152)、[#64](https://github.com/kanoqwq/UFI-TOOLS/issues/64) | 对照社区反馈的 UFI-TOOLS 后台保活、ADB/USB 断开问题，沉淀出 `99-ufi-tools-root.sh` 中的 IPv6 loopback 放行与 `setprop` 拦截方案。 |
| **同类固件与代理插件选型对比** | 固件：[Leamon-Lee/cudy-tr3000-256mb-kwrt-openwrt](https://github.com/Leamon-Lee/cudy-tr3000-256mb-kwrt-openwrt)、[supacode-org/supacudy](https://github.com/supacode-org/supacudy)、[regacc2020/cudy-tr3000-112m-uboot-share](https://github.com/regacc2020/cudy-tr3000-112m-uboot-share)、[bnaand/immortalwrt-mt798x-cudy-tr3000-6.6](https://github.com/bnaand/immortalwrt-mt798x-cudy-tr3000-6.6)、[hanwckf/immortalwrt-mt798x](https://github.com/hanwckf/immortalwrt-mt798x)；代理：[immortalwrt/homeproxy](https://github.com/immortalwrt/homeproxy)、[vernesong/OpenClash](https://github.com/vernesong/OpenClash)、[Openwrt-Passwall/openwrt-passwall](https://github.com/Openwrt-Passwall/openwrt-passwall)；多拨：OpenWrt `mwan3` | 最终选择官方云定制 ImmortalWrt + OpenWrt-nikki（原生 nftables + 轻量低内存）+ 自研零偷跑守护脚本，放弃 `mwan3`（避免 fwmark 冲突与备用流量偷跑）。 |

---

## 三、仓库代码结构与模块说明

本仓库已做完整整理与脱敏（全部密钥、密码、订阅链接、备份包与大型二进制均通过 `.gitignore` 严格隔离）：

```text
├── README.md                                        # 项目总览、快速上手与日常速查
├── docs/
│   ├── WORKLOG_Phase1_TR3000.md                     # Phase 1：TR3000 防变砖核验、两步刷机与基础部署实录
│   └── PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md # 本文档：全项目架构、参考方案与 12 大踩坑复盘
├── scripts/
│   ├── router/                                      # 部署于 Cudy TR3000 (ImmortalWrt) 的全部脚本
│   │   ├── install-all.sh                           # 一键幂等部署脚本（安装全部文件、UCI 调优与持久化）
│   │   ├── setup-base.sh                            # 基础系统/时区/NTP/双网防火墙/Nikki 预配置
│   │   ├── finalize-wifi-pw.sh                      # 参数化设置 root 密码与 AX3000 双频 Wi-Fi 模板
│   │   ├── wan-failover-watchdog.sh                 # 双网零偷跑切换 + MAC 去重 + 清连接/即时重测 + LED 健康探针
│   │   ├── wan-failover.init                        # procd 托管服务 (/etc/init.d/wan-failover, START=96)
│   │   ├── tr3000-led-sync.sh                       # 2×2 四态硬件 LED 幂等控制器 (/usr/bin/tr3000-led-sync.sh)
│   │   ├── nikki-switch-sync.sh                     # 侧面物理拨盘防抖状态机 + 开机同步 (/usr/bin/nikki-switch-sync.sh)
│   │   ├── nikki-switch.init                        # 开机早于 Nikki 同步物理拨盘 (/etc/init.d/nikki-switch, START=95)
│   │   ├── BTN_0.button                             # 侧面拨盘热插拔事件入口 (/etc/rc.button/BTN_0)
│   │   ├── nikki-mixin.yaml                         # Nikki 分层自动测速择优策略组 (/etc/nikki/mixin.yaml)
│   │   ├── 10-disable-usb-autosuspend.hotplug       # 永久禁用 USB 运行期自动休眠 (/etc/hotplug.d/usb/)
│   │   ├── 20-usb-core.module                       # 内核模块级禁用 usbcore autosuspend (/etc/modules.d/)
│   │   └── 99-ntp-sync.hotplug                      # 无 RTC 电池冷启动联网即刻校时 (/etc/hotplug.d/iface/)
│   ├── f50/                                         # 部署于中兴 F50 (/data/adb/service.d/) 的 Magisk 启动脚本
│   │   └── 99-ufi-tools-root.sh                     # 修补 IPv6 loopback 拦截、防 adbd 重启循环、禁 FOTA/Wi-Fi、守护 UFI-TOOLS
│   └── host/                                        # Windows 主机端刷机与辅助工具（已改为相对路径可移植）
│       ├── flash_step1_proceed.py                   # Cudy 原厂二段请求触发刷入过渡固件与监控
│       ├── flash_step2_immortalwrt.py               # SSH sysupgrade 刷入定制 ImmortalWrt 与验证
│       ├── switch_lan_to_88.py                      # LAN 网段迁移至独立内网段 (%%%%%%%) 并自动验收
│       └── fast_download.py                         # 多线程 Range 分块高速下载器
└── logs/phase1-tr3000/                              # Phase 1 刷机与网段切换脱敏日志
```

---

## 四、全流程 12 大真实踩坑实录（现象 · 排查 · 根因 · 解法）

下面按实际遇到的顺序，完整还原我们在硬件、驱动、无线射频、Linux 网络栈与透明代理上踩过的 12 个坑。

### 坑 1：Cudy 原厂刷机点击 `Proceed` 毫无反应（假刷机）
- **现象**：通过脚本向原厂 `/cgi-bin/luci/admin/system/upgrade` 上传过渡固件且签名校验通过后，模拟点击 `Proceed`，路由器既不写入也不重启。
- **如何发现**：抓包检查原厂返回体，发现 `Proceed` 接口只返回一段确认弹窗 HTML；真正触发刷写的是弹窗里 JS 发出的第二段 XHR 请求。
- **解决办法**：在 `scripts/host/flash_step1_proceed.py` 中补发 `GET /cgi-bin/luci/admin/system/reboot/apply?upgrade=true`（携带 `sysauth` Cookie 与 `Referer`），64 秒后顺利进入 OpenWrt 过渡固件并开启 SSH。

### 坑 2：无主板时钟电池导致冷启动代理全挂 & `mwan3` 偷跑流量
- **现象**：TR3000 硬件无 RTC 纽扣电池，断电再通电时系统时间回退到固件编译日期，导致所有 TLS 握手、DoH 和机场连接全部因证书时间错误失败；此外传统 `mwan3` 会不断向备用 5G 接口发心跳包。
- **解决办法**：
  1. 部署 `scripts/router/99-ntp-sync.hotplug`，在 `wan`/`usbwan` `ifup` 的瞬间立即同步阿里云/腾讯云 NTP，并将 NTP 域名加入 Nikki `fake_ip_filters`，同时把 `nikki.subscription.prefer` 设为 `local`（读本地缓存，户外冷启动秒起）；
  2. 彻底弃用 `mwan3`，自研 `wan-failover-watchdog.sh` + `network.usbwan.auto='0'`，宽带正常时物理关闭 `eth2`，实现真·0 字节偷跑。

### 坑 3：并行接线误将主路由插进 TR3000 LAN 口导致全网断联
- **现象**：调试早期为了避免主机断网，把主路由同时接到电脑和 TR3000 的 LAN 口，结果电脑与手机连 `TR3000` 后全部拿不到 IP，访问路由器管理地址 `%%%%%%%` 卡死。
- **如何发现**：恢复串联接法并手动配静态 IP 登进 SSH 检查，确认 `dnsmasq` 侦测到同一广播域存在主路由的冲突 DHCP 服务后触发了安全拒发。
- **解决办法**：严格遵守串联接法（`主路由 → TR3000 2.5G WAN`，`TR3000 1G LAN → 电脑`），重启 `dnsmasq` 确认 `UDP 67` 恢复监听，并把 TR3000 LAN 固定在独立网段 `%%%%%%%` 以彻底避开主路由（`%%%%%%%`）、光猫（`192.168.1.1`）和 F50（`192.168.0.1`）。

### 坑 4：F50 插 TR3000 连续重启循环——推翻“过压”误判与系统控制变量排查
- **现象**：F50 不插 SIM 卡接 TR3000 可稳定运行 >10 分钟；插上中国联通 5G SIM 卡后，连续 7 轮在通电 `+16.5s`（USB 高速枚举后 `2.15–2.88s`）反复熄灯重启。此前曾有草率结论认为是“供电电压超限”并建议拆机合板。
- **如何排查与证伪**：
  1. **电压电流计实测**：TR3000 单机启动最大/稳态仅 `0.6A / 2.5W`；接入 F50 重启循环全程整机最大输入仅 `1.0A / 5.0W`；F50 独立充电头开机最大仅 `0.6A`、稳态 `0.2A`，远低于原装 `5V/3A (15W)` 上限，彻底推翻“过压”及“总功率不够”假说；
  2. **交叉控制变量实验**：更换高功率充电头仍重启，而同一根 A-to-C 线插电脑前面板 USB 却一次稳定启动（推翻“USB 2.0 500mA 限流”假说）；
  3. **社区检索避坑**：核实了 `mu300-linux#225` 仅限主线 Linux，也拆穿了恩山论坛流传的“6V 诱骗头升压”和“买 0.1m PD 短线（A-to-C 线根本不走 PD 协议）”伪方案；
  4. **禁用 USB 自动休眠 + A-B-A 复原验证**：配置 `usbcore.autosuspend=-1` 后 F50 在 TR3000 上连续稳定运行并经受了多次热插拔与联合冷启动考验（即便回退 `autosuspend=2` 仍能过关，推测最初多轮连续重启叠加了早期基带搜网瞬态电流脉冲与供电协商状态）。
- **解决办法**：为保长期稳定，仍将禁休眠固化在 `/etc/modules.d/20-usb-core`（`20-usb-core.module`）与 `/etc/hotplug.d/usb/10-disable-usb-autosuspend`，并保持 F50 自带 Wi-Fi 永久关闭，实测原装 5V/3A 电源下热插拔与联合冷启动 **100% 一次通过**。

### 坑 5：ZTE F50 CDC-ECM 模式下 `eth2` 与 `usb0` MAC 完全冲突（内核狂报 2,168 次错）
- **现象**：USB 稳定不重启后，首次拔宽带跑 14 分钟 5G 实测时带宽极低、重传严重（`TX 109,533 包` vs `RX 48,194 包`）。
- **如何发现**：通过 UFI-TOOLS 接口直接进入 F50 内部查看 `ip -br addr` 与 `dmesg`，赫然发现 **TR3000 的 `eth2`** 与 **F50 内部网桥 `br0` 的从接口 `usb0`** 竟然被分配了完全相同的 MAC 地址 `%%%%%%%`！F50 内核 `dmesg` 累计狂刷了 **2,168 条**：
  ```text
  br0: received packet on usb0 with own address as source address (addr:%%%%%%%, vlan:0)
  ```
  这会直接破坏 Linux 网桥 FDB 地址学习以及 Android 的 `clsact` eBPF 共享转发卸载。
- **解决办法**：在 TR3000 的 UCI（`network.usbwan_dev`）及 `wan-failover-watchdog.sh` 的 `sync_usbwan_device()` 中，在 `ifup usbwan` 前自动将主机端网卡 MAC 首字节置位 LAA 本地管理位（`%%%%%%%` → `%%%%%%%`）。实测生效后 F50 内核该报错立刻归零（`0` 次）。

### 坑 6：室内 5G SA 极度卡顿（40%–70% 丢包、4.4 秒尖峰）——30 秒 5G vs 4G 对照实测一锤定音
- **现象**：修完 MAC 冲突且确认 USB 纯链路 20/20 包 **0% 丢包、0.51ms** 后，网络依然卡顿、多次断联。
- **如何发现**：完全绕开 TR3000、USB、Nikki 与电脑端代理，直接在 F50 本机内部执行 `ping 223.5.5.5` 与 `curl generate_204`，发现连 F50 自己都出现 **8 秒 TCP 超时**、**40%–70% 丢包**、最高 **4,462 ms** 抖动和 `DUP!` 乱序重传！
  - 先查 `AT+CGEQOSRDP`：`500000 / 100000 kbps (QCI 9)`，排除联通卡限速；
  - 再查 `AT+SPENGMD=0,14,1` / `0,14,2` 与 `AT+CESQ`：室内搜不到 3.5GHz 的 5G n78，仅有的 3 个 2100MHz 5G Band n1 同频小区（`PCI %%%%%%%`，同占 `ARFCN %%%%%%%`）激烈互打，信噪比跌至 **`SINR = -1.20 dB`**（负信噪比）；
  - 紧接着通过中兴官方接口做 30 秒 **5G SA vs 4G LTE 同地同卡 A/B 对照**：

  | 实测指标 | 5G SA（Band n1, 2114MHz） | 4G LTE（Band 5, 850MHz） |
  | :--- | :--- | :--- |
  | RSRP / RSRQ | `-98 ~ -100 dBm` / `-15.6 dB` | **`-81.96 dBm`**（强 50 倍） / **`-7.27 dB`** |
  | HTTP 204 建连 (×3) | `8.00s 超时` / `8.00s 超时` / `0.099s` | **`0.124s` / `0.081s` / `0.088s`** |
  | `ping 223.5.5.5` (10 包) | **10%–70% 丢包**，峰值 `4,462 ms` | **0% 丢包**，均延迟 **`26.3 ms`**（抖动 `3.4 ms`） |

- **解决办法**：在室内 5G n1 同频干扰严重的环境下将 F50 切至「仅 4G LTE（`Only_LTE`）」，外出到 5G n78 覆盖良好的区域时可在 `192.168.0.1` 或 `:2333` 一键切回「5G/4G 自动」。

### 坑 7：F50 Magisk `service.d` 目录留 `.bak` 导致锁频“死灰复燃”与原厂温控揭秘
- **现象**：曾为测试功耗在 `99-ufi-tools-root.sh` 里把 F50 锁成 4 小核 1.105GHz；解锁注释掉并重启后复查，发现 CPU 竟然又回到了 `0-3 / 1.105GHz`。
- **如何发现**：检查 `ls -la /data/adb/service.d`，发现修改前随手备份在同目录下的 `99-ufi-tools-root.sh.bak` 仍带有 `+x` 可执行权限——**Magisk 启动会无差别执行 `service.d/` 下所有可执行文件！** 移出 `.bak` 后再次重启复查，又确认中兴 B09 原厂 `thermald`（`/vendor/etc/thermal.conf`）默认就会保持 4 小核 `1.404 GHz`，且 42°C 低温下 4G 转发已达 0% 丢包/26ms，无需对抗原厂温控。
- **教训**：**严禁在 `service.d/`、`hotplug.d/` 等自动扫描目录保留任何 `.bak` 备份文件，且所有启动脚本改动必须冷重启复验。**

### 坑 8：切网僵尸连接、114DNS 丢 ICMP、Fake-IP 撞车与“假警报”排雷
- **现象**：拔宽带切换后大量长连接假死；实测 `114.114.115.115` / `114.114.114.114` 探针 100% 丢 ICMP；路由器 Nikki 与电脑端代理软件同时占用 `198.18.0.0/16`；另在 TR3000 `dmesg` 看到 307 条 `icmp: detected local route ... src %%%%%%%`。
- **如何发现与解决**：
  1. 在 `wan-failover-watchdog.sh` 每次切网后自动调用 Mihomo `DELETE /connections` 清空僵尸连接，并异步调用 `/group/.../delay` 立刻在新运营商下重测节点；
  2. 将探针 IP 换为逐个实测 100% 回 ICMP 且不与 DNS 冲突的 `180.76.76.76` 和 `119.28.28.28`；
  3. 将 TR3000 Nikki 的 `fake_ip_range` 改至 `198.19.0.1/16`（与电脑端 `198.18.0.1/16` 完全错开）；
  4. 抓 `nf_conntrack` 证实 `%%%%%%%` 的 307 条告警是本机后台轮询一台旧网络打印机的 `161/9100` 端口，在 `eth2` 启用 `192.168.0.0/24` 时触发本地 ARP 失败所致，属无害噪音。

### 坑 9：侧面物理拨盘机械抖动 & OpenWrt BusyBox `pgrep -x` 匹配失效
- **现象**：
  1. 校准 `gpio-512`（`gpio-keys/mode`）物理方向时，单次从左向右拨动在 2 秒内触发了 `pressed → released → pressed` 三连事件；
  2. LED 脚本上线后，明明 `mihomo` 进程存活，灯却报 `proxy_err` 闪红灯。
- **如何发现**：实时查 `logread` 抓到按键抖动日志；在 TR3000 上对比测试发现 OpenWrt BusyBox 的 `pgrep -x mihomo` 返回空，而 `pidof mihomo` 准确返回 PID。
- **解决办法**：
  1. `/etc/rc.button/BTN_0` 不信任单次 `$ACTION`，而是异步拉起 `nikki-switch-sync.sh`：通过**原子锁目录 + `sleep 1` 消抖 + 待办重检循环 + 读取真实 `/sys/kernel/debug/gpio` 电平**保证无论怎么快拨都 100% 收敛到真实物理位置；
  2. 全脚本统一改用 `pidof mihomo`，并配合 `/tmp/nikki-starting` 启动缓冲标志与 `/tmp/tr3000-led.state` 幂等状态文件，消除启动瞬间误闪红灯与 `timer` 相位抖动。

### 坑 10：机场订阅全量 `url-test` 误选 `x10` 烧流量与香港节点封 AI 陷阱
- **现象**：订阅包含 148 个节点，混有 `x1`/`x2`/`x4` 与 `IX精品专线-禁止大流量-x10` 及香港节点；若直接对全量节点做 `url-test`，延迟最低的几乎总是香港 `x10`（10 倍扣费 + Gemini/OpenAI/Claude 地区封锁）。
- **解决办法**：启用 `nikki.mixin.mixin_file_content='1'`，通过 `/etc/nikki/mixin.yaml` 注入两层策略组（`🚀全自动故障切换` → 第一梯队 `⚡AI低延迟自动择优` 仅取新加坡/日本/台湾/美国且 `exclude-filter` 屏蔽 `x10|禁止大流量|香港|俄罗斯|澳门`；第二梯队 `🛡️全区兜底自动择优` `lazy: true` 仅在第一梯队全挂时唤醒），并配合 `unified-delay: true` + `expected-status: "204"` + `tolerance: 50ms`，更新订阅永不覆盖。

### 坑 11：F50 下 YouTube/Reddit 正常，唯独 Google / Google 搜索 / AI 服务报 `ERR_CONNECTION_CLOSED`
- **现象**：切到 Nikki `GLOBAL + 全 TUN` 并在 F50 下实测，国内网页、YouTube 网页视频、Reddit 图片全部正常，唯独 `google.com` 报 `ERR_CONNECTION_CLOSED`，电脑端 AI 模型持续断联。
- **如何发现**：不断电接回宽带保留日志现场，直读 `/var/log/nikki/core.log` 与 `ip link show nikki` 立刻抓到双重真凶：
  1. `nameserver-policy` 为 `geolocation-!cn` 配了 `https://1.1.1.1/dns-query` 和 `https://8.8.8.8/dns-query`，但 **`dns.respect-rules` 为关闭状态**——所有海外 UDP/QUIC 请求试图**裸连被墙 DoH**，导致 `core.log` 每分钟刷出几十条 `[UDP] dial GLOBAL ... error: can't resolve ip: couldn't find ip`，甚至触发 `⚡AI低延迟自动择优 failed multiple times`；
  2. `nikki` TUN 虚拟网卡未配置 MTU，**默认值高达 `9000`**！YouTube 走 1200B QUIC 能过，而 Chrome 访问 Google 的 TLS 1.3 后量子混合握手（`X25519MLKEM768`，ClientHello 约 1700B）在 4G 移动网较小的 MTU 下直接遭遇 PMTU 黑洞，同时开启的 `dns_ipv6` 让仅有 IPv4 出口的客户端反复卡在无效 AAAA 上。
- **解决办法**：
  - 开启 `nikki.mixin.dns_respect_rules='1'`，启用 `proxy-server-nameserver` 与 `direct-nameserver`，并将国内 `nameserver-policy` 显式标为 `#DIRECT`；
  - 设置 `nikki.mixin.tun_mtu='1400'`、`tun_gso='0'`，并关闭 Mihomo `ipv6` / `dns_ipv6`（保留 `ipv6_dns_hijack='1'` 对 AAAA 返回空响应以强制客户端秒走 IPv4）。
  - 生效后 `core.log` 报错计数从几十条/分直接归零（`0`），Google / YouTube / Reddit / Telegram / AI 模型全线丝滑。

### 坑 12：全线畅通后唯独手机 X App 刷新不出内容（缓存污染假 IP）
- **现象**：Google、YouTube、Reddit、Telegram 全部恢复流畅，路由器端直测 `x.com` / `api.x.com` / `pbs.twimg.com` 也全部 0.37–0.97s 正常响应，唯独手机 X App 打得开壳子但刷不出时间线。
- **如何发现**：抓手机（`%%%%%%%`）在 Mihomo 中的实时连接，看到 X App 正在用 `"host": ""`、`dnsMode: "normal"` 直连 **`199.59.148.102:443`** 与 **`199.59.149.210:443`**——这是之前左拨直连阶段被 GFW DNS 污染后缓存在 X App 内部的假 IP！而此时 Nikki 的域名嗅探（`sniffer`）处于关闭状态，没有把 TLS 握手中的真实 SNI 还原出来。
- **解决办法**：在 Nikki UCI 开启 `sniffer='1'`、`sniffer_sniff='1'`、`sniffer_sniff_pure_ip='1'`、`sniffer_sniff_dns_mapping='1'`（对 HTTP/TLS/QUIC 启用 `override-destination: true`）。实机强制用污染 IP 模拟测试 `curl --resolve x.com:443:199.59.148.102 https://x.com/` 直接被 Sniffer 纠偏并返回 `HTTP 200 (1.12s)`，手机 X App 无需清理缓存立刻恢复正常刷新！

---

## 五、复现与开源安全清单

如果你想基于本仓库复现一套相同的随身路由器，建议按以下顺序操作：
1. **刷机与底座（Phase 1）**：参考 [docs/WORKLOG_Phase1_TR3000.md](WORKLOG_Phase1_TR3000.md)，确认批次并备份 5 个原始 MTD 分区 → 刷入过渡固件 → 云定制刷入 ImmortalWrt 24.10.6 → 离线安装 OpenWrt-nikki 与 GeoData/Zashboard → 将 LAN 迁移至自定义独立网段（`%%%%%%%`）。
2. **一键部署全部 Phase 2 脚本**（请将 `%%%%%%%` 替换为你的实际管理员账号、路由器 IP、密码与 Wi-Fi 名称）：
   ```sh
   scp -r scripts/router %%%%%%%@%%%%%%%:/tmp/router
   ssh %%%%%%%@%%%%%%% "sh /tmp/router/install-all.sh"
   # 按需设置自定义管理密码与 Wi-Fi（切勿将真实密码写入仓库）
   ssh %%%%%%%@%%%%%%% "ROOT_PASS='%%%%%%%' WIFI_SSID='%%%%%%%' WIFI_PASS='%%%%%%%' sh /tmp/router/finalize-wifi-pw.sh"
   ```
3. **按自身订阅微调 `nikki-mixin.yaml`**：如果机场节点命名规则不同，编辑 `scripts/router/nikki-mixin.yaml` 中的 `filter` 与 `exclude-filter` 正则即可。
4. **中兴 F50 侧部署**：备份原机全分区与 `prodnv` 后降级 B09 + Magisk + UFI-TOOLS，将 `scripts/f50/99-ufi-tools-root.sh` 放入 `/data/adb/service.d/` 并赋权 `755`（注意切勿在同一目录留 `.bak` 文件）。
5. **开源隐私检查红线**：提交 GitHub 前务必确认 `.gitignore` 生效，**切勿提交** `.ssh/`、`backup/`（含路由器配置包与 F50 `prodnv`/IMEI）、`*subscription*.yaml` 或任何明文密码/Token。
