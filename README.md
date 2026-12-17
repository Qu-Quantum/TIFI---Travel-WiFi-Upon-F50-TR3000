# 便携双网随身翻路由器（Cudy TR3000 256MB + 中兴 F50）

将 **Cudy TR3000 256MB（MT7981BA / Wi-Fi 6 AX3000 / 2.5G WAN + 1G LAN + USB 3.0）** 与 **中兴 F50（初代标准版）** 打造成一套「在家优先宽带且严格零偷跑移动流量、断线/外出自动无缝切 F50、侧面物理拨盘一键启停全局透明代理、2×2 四态 LED 一眼判网、节点全自动测速择优与防污染纠偏」的便携随身路由器。

- **当前状态**：✅ **Phase 1（TR3000 刷机底座）与 Phase 2（F50 联调、零重启稳态、全自动择优随身翻、物理拨盘与四态 LED）全部验收完成**。
- 📖 **完整技术复盘、参考项目清单与 12 大真实踩坑实录**：[docs/PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md](docs/PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md)
- 📝 **Phase 1 刷机与防变砖详细工作日志**：[docs/WORKLOG_Phase1_TR3000.md](docs/WORKLOG_Phase1_TR3000.md)

---

## 项目定位与版权边界声明

> **重要声明**：本项目是一个基于多个优秀开源项目的**系统集成、工程调优与故障修补方案**，并非从零开发的独立固件或代理软件。路由器操作系统、透明代理内核、中兴 F50 Root 与管理后台均归属于各自上游开源作者；本仓库仅包含我们在实机联调过程中编写的**胶水脚本、状态机、配置模板、修补补丁与排障实录**，且不分发任何上游二进制固件或安装包。

### 我们站在哪些开源巨人的肩膀上？（上游致谢）
- **路由器系统底座**：[ImmortalWrt](https://github.com/immortalwrt/immortalwrt)（基于 [OpenWrt](https://openwrt.org/toh/cudy/tr3000)）与官方 [ASU 云定制服务](https://firmware-selector.immortalwrt.org/)
- **透明代理与面板**：[nikkinikki-org/OpenWrt-nikki](https://github.com/nikkinikki-org/OpenWrt-nikki)、[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)、[Zephyruso/zashboard](https://github.com/Zephyruso/zashboard)
- **中兴 F50 Root 与工具链**：[topjohnwu/Magisk](https://github.com/topjohnwu/Magisk)、[kanoqwq/UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS)，以及基于 [ilyakurdyukov/spreadtrum_flash](https://github.com/ilyakurdyukov/spreadtrum_flash)（`spd_dump`）与 [dikeckaan/zte-f50-toolkit](https://github.com/dikeckaan/zte-f50-toolkit) 社区生态的备份/降级/Root 工作流

### 本仓库做了哪些核心改进与自研集成？
| 改进模块 | 解决的核心痛点 | 对应代码 |
| :--- | :--- | :--- |
| **双网零偷跑切换与自愈守护** | 替代与 Nikki 冲突且会偷跑移动流量的 `mwan3`；自动识别 USB 网卡、**自动修正 F50 CDC-ECM 的主机/设备同 MAC 冲突**、切网自动清空 Mihomo 僵尸连接并即时触发新运营商节点重测 | `wan-failover-watchdog.sh`、`wan-failover.init` |
| **侧面物理拨盘开关 + 开机同步** | 接管 TR3000 `gpio-512 (mode)` 拨盘实现左直连 / 右随身翻；增加 1 秒机械消抖与原子锁状态收敛，开机 `S95` 早于 Nikki 同步物理位置 | `BTN_0.button`、`nikki-switch-sync.sh`、`nikki-switch.init` |
| **2×2 四态硬件 LED 状态矩阵** | 统一接管白/红两颗硬件 LED，结合底层探针与外网 `204` 代理探测实现幂等常亮/慢闪四态提示 | `tr3000-led-sync.sh` |
| **移动网全 TUN 与自动择优修补** | 通过 Nikki 原生 `mixin.yaml` 注入双层 `fallback + url-test`（屏蔽高倍率与 AI 受限节点）；系统修补了 `dns.respect-rules` 死锁、`TUN MTU 9000` 致 4G 下 TLS 1.3 大包黑洞，以及开启 Sniffer 纠偏 App 缓存污染假 IP | `nikki-mixin.yaml`、`install-all.sh` |
| **F50 Magisk 稳态守护与防断连补丁** | 基于 UFI-TOOLS 生态修补 IPv6 loopback 拦截 `::1:5555` 引发的 `adbd` 无限重启/USB 断连循环，拦截破坏性 `ctl.restart adbd`，永久禁 Wi-Fi/FOTA | `scripts/f50/99-ufi-tools-root.sh` |
| **冷启动无 RTC 校时 & USB 禁休眠** | 解决无主板电池冷启动 TLS 证书报错，固化禁用 USB 自动休眠；配套两步自动化刷机主机脚本 | `99-ntp-sync.hotplug`、`10-disable-usb-autosuspend.hotplug`、`20-usb-core.module`、`scripts/host/*.py` |

*(完整上游清单、参考对比的恩山论坛帖子与 GitHub Issues 链接详见 [docs/PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md](docs/PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md) 第二节。)*

---

## 核心特性

1. **家庭宽带优先 + F50 严格零偷跑**：弃用易冲突的 `mwan3`，采用自研守护进程 `wan-failover-watchdog.sh`；宽带健康时强制保持 `usbwan (eth2)` 处于 `DOWN`（实测 0 字节偷跑），拔线约 4 秒自动切 F50，并自动为 `eth2` 分配独立 LAA MAC（解决 ZTE F50 CDC-ECM MAC 冲突导致内核狂报错的隐藏坑）、清空旧连接并立刻在新运营商下重测节点。
2. **侧面物理拨盘一键切换 + 断电开机同步**：以 TR3000 正放、正视侧面拨盘（`gpio-512`）为基准，**向右拨启动 Nikki 全局随身翻、向左拨彻底关闭进入纯直连路由**；具备 1 秒机械消抖与状态收敛循环，开机 `S95nikki-switch` 早于 `S99nikki` 按物理拨盘位置决定是否拉起代理。
3. **2×2 四态硬件 LED 矩阵**：
   - ⚪ **白灯常亮**：左拨直连 + 网络正常
   - ⚪ **白灯慢闪**（亮 1s / 灭 1s）：右拨随身翻 + 底层网络与代理外网 `204` 均正常
   - 🔴 **红灯常亮**：左拨直连 + 宽带与 F50 均不可用
   - 🔴 **红灯慢闪**（亮 1s / 灭 1s）：右拨随身翻 + 底层断网或代理连续 2 次不可达
4. **免维护全自动择优 + 4G/5G 移动网深度适配**：Nikki（Mihomo Meta v1.19.32）长期 `GLOBAL` + 全 `TUN (MTU 1400)`，通过 `/etc/nikki/mixin.yaml` 注入双层 `fallback + url-test`（屏蔽高倍率 `x10` 与 AI 受限地区节点，更新订阅永不丢失），并开启 `dns.respect-rules` 与 HTTP/TLS/QUIC 域名嗅探（自动纠偏 App 缓存的 GFW 污染假 IP）。
5. **户外冷启动秒起**：无 RTC 电池联网即刻国内 NTP 校时 + 本地订阅缓存优先 + 永久禁用 Linux USB 自动休眠。

---

## 目录结构

```text
.
├── README.md                                        # 项目总览、快速部署与日常速查
├── .gitignore                                       # 严格忽略私钥、订阅链接、备份包与大体积固件
├── docs/
│   ├── PROJECT_RETROSPECTIVE_AND_DEBUGGING_GUIDE.md # 完整架构、上游参考清单与 12 大踩坑复盘
│   └── WORKLOG_Phase1_TR3000.md                     # Phase 1 TR3000 刷机与基础调优实录
├── scripts/
│   ├── router/                                      # 部署于 Cudy TR3000 (ImmortalWrt 24.10.6)
│   │   ├── install-all.sh                           # 一键幂等部署脚本（安装全部脚本、UCI 与 sysupgrade 持久化）
│   │   ├── setup-base.sh                            # 基础系统/时区/NTP/双网防火墙/Nikki 预调优
│   │   ├── finalize-wifi-pw.sh                      # 参数化配置管理密码与 AX3000 双频 Wi-Fi 模板
│   │   ├── wan-failover-watchdog.sh                 # 双网零偷跑切换 + MAC 去重 + 清连接重测 + LED 健康探针
│   │   ├── wan-failover.init                        # procd 开机自启服务 (/etc/init.d/wan-failover, START=96)
│   │   ├── tr3000-led-sync.sh                       # 2×2 四态硬件 LED 幂等控制器 (/usr/bin/tr3000-led-sync.sh)
│   │   ├── nikki-switch-sync.sh                     # 侧面物理拨盘 (gpio-512) 消抖与开机同步控制器
│   │   ├── nikki-switch.init                        # 开机早于 Nikki 同步拨盘状态 (/etc/init.d/nikki-switch, START=95)
│   │   ├── BTN_0.button                             # 侧面拨盘热插拔入口 (/etc/rc.button/BTN_0)
│   │   ├── nikki-mixin.yaml                         # 分层全自动测速择优策略组 (/etc/nikki/mixin.yaml)
│   │   ├── 10-disable-usb-autosuspend.hotplug       # 永久禁用 USB 运行期自动休眠 (/etc/hotplug.d/usb/)
│   │   ├── 20-usb-core.module                       # 内核级禁用 usbcore autosuspend (/etc/modules.d/20-usb-core)
│   │   └── 99-ntp-sync.hotplug                      # 无 RTC 电池联网即刻国内 NTP 校时 (/etc/hotplug.d/iface/)
│   ├── f50/                                         # 部署于中兴 F50 (/data/adb/service.d/)
│   │   └── 99-ufi-tools-root.sh                     # 修补 IPv6 loopback 拦截、防 adbd 重启循环、禁 Wi-Fi/FOTA
│   └── host/                                        # Windows 主机端刷机与网段迁移工具
│       ├── flash_step1_proceed.py                   # 阶段 1：Cudy 原厂二段请求触发过渡固件刷写
│       ├── flash_step2_immortalwrt.py               # 阶段 2：SSH sysupgrade 刷入定制 ImmortalWrt
│       ├── switch_lan_to_88.py                      # LAN 网段安全迁移至独立内网段 (%%%%%%%) 并自动验收
│       └── fast_download.py                         # 多线程 Range 分块高速下载辅助脚本
└── logs/phase1-tr3000/                              # Phase 1 刷机与迁移脱敏日志
```

---

## 快速部署（已在 TR3000 刷好 ImmortalWrt 24.10.6 + OpenWrt-nikki）

```sh
# 请将下列命令中的 %%%%%%% 替换为你的实际路由器管理员账号、路由器 LAN IP、密码与 Wi-Fi 名称
# 1. 上传并一键部署全部 TR3000 脚本、UCI 优化与升级持久化
scp -r scripts/router %%%%%%%@%%%%%%%:/tmp/router
ssh %%%%%%%@%%%%%%% "sh /tmp/router/install-all.sh"

# 2. 按需设置自定义管理密码与 Wi-Fi（切勿将真实密码提交到仓库）
ssh %%%%%%%@%%%%%%% "ROOT_PASS='%%%%%%%' WIFI_SSID='%%%%%%%' WIFI_PASS='%%%%%%%' sh /tmp/router/finalize-wifi-pw.sh"
```

> 中兴 F50 侧：完成原机全分区与 `prodnv` 备份并降级至 B09 + Magisk + UFI-TOOLS 后，将 `scripts/f50/99-ufi-tools-root.sh` 部署至 `/data/adb/service.d/99-ufi-tools-root.sh`（权限 `755`，切勿在同目录留 `.bak` 文件）。

---

## 日常运维速查

| 用途 | 地址 / 操作 | 说明 |
| :--- | :--- | :--- |
| **OpenWrt 管理后台** | `http://%%%%%%%` | 管理员账号 `%%%%%%%`（密码为自设管理密码） |
| **Mihomo 节点面板** | `http://%%%%%%%:9090/ui/` | Zashboard 界面，查看当前自动选中的最优节点与延迟 |
| **侧面物理拨盘开关** | 正放正视拨盘：**右拨 = 开随身翻 / 左拨 = 关（直连）** | 实时生效（1 秒防抖），断电重插按物理位置自动同步 |
| **四态指示灯速查** | ⚪白常亮=直连正常 / ⚪白慢闪=随身翻正常<br>🔴红常亮=直连断网 / 🔴红慢闪=随身翻或节点异常 | 随身翻开启时每 30–60 秒轻探外网 `204` |
| **查看双网与拨盘日志** | `ssh %%%%%%%@%%%%%%% "logread \| grep -E 'wan-failover\|nikki-switch\|tr3000-led'"` | 实时核对活跃出口、拨盘动作与 LED 状态 |
| **F50 4G / 5G 切换** | `http://192.168.0.1` 或 `http://192.168.0.1:2333` | 室内 5G 同频干扰差时切「仅 4G LTE」；外出 5G 良好时一键切回「5G/4G 自动」 |

---

## 开源隐私与安全声明

本仓库仅包含纯净脚本文档，**不包含**任何个人私钥、管理密码、Wi-Fi 密码、机场订阅链接、路由器配置备份或 F50 `prodnv`/IMEI 备份。复现或二次开发时请继续保留 `.gitignore` 规则，避免误传敏感文件。
