# ChatGPT Guard · OpenWrt 防直连

当 PassWall 停止、崩溃、重启，或者路由器刚开机时，阻止发往已知 ChatGPT、OpenAI API、Codex 目标的直连。代理恢复后，原有代理路径继续使用。可与 [Claude Guard](https://github.com/ruiwangriji/claude-guard) 同时安装。

**这是地址级保护。** 不能保证覆盖所有新地址，也不会在安装时改变 PassWall 的节点或分流。请先看[保护范围](#保护范围)和[验证记录](TESTING.md)。

![ChatGPT Guard 在隔离虚拟机里的状态页](docs/status-lab.jpg)

图中是隔离测试机。ZZ、LAB 和文档保留地址是界面验收用的模拟出口，计数来自合成流量。

## 安装

已验证的环境为 ImmortalWrt 25.12.1 x86/64、firewall4、LuCI、PassWall 和 Xray。其他固件与架构尚未验收。需要 nft（含 JSON）、Lua 5.1、nixio、luci.jsonc、uci，以及 BusyBox 的 flock、timeout、setsid、mktemp、sha256sum 等命令。DNS 应答学习还需要支持 nftset 的 dnsmasq。出口检测还需要支持 SOCKS、HTTPS 的 curl 和可信 CA 证书。安装器不自动安装依赖。

下载 [1.1.0 安装包](https://raw.githubusercontent.com/ruiwangriji/chatgpt-guard/main/dist/chatgpt-guard-1.1.0.tar.gz) 和 [SHA256SUMS](https://raw.githubusercontent.com/ruiwangriji/chatgpt-guard/main/dist/SHA256SUMS)，通过可信管理连接传到路由器，在路由器上用 root 执行以下命令。先备份并在测试环境验证。安装前可阅读 [install.sh](install.sh)。

```sh
# 在安装包所在目录执行
sha256sum -c SHA256SUMS &&
work=$(mktemp -d /tmp/chatgpt-guard.XXXXXX) &&
tar -xzf chatgpt-guard-1.1.0.tar.gz -C "$work" &&
cd "$work" &&
sh install.sh --dnsmasq --dry-run
```

预演通过后，在同一个目录安装。

```sh
sh install.sh --dnsmasq --deadman 300
/usr/libexec/chatgpt-guard/ctl status
```

检查网络、LuCI 和状态。确认可用后，在 300 秒内执行下方命令保留安装。未确认会由本机计时器自动恢复安装前的文件和规则。确认前不要重启路由器，重启会丢失计时器。

```sh
/usr/libexec/chatgpt-guard/ctl confirm
```

- 安装会启用本插件、清理 LuCI 索引缓存并重载 rpcd。不会重启网络、防火墙、PassWall 或 dnsmasq。
- `--dnsmasq` 在 `/etc/dnsmasq.conf` 添加一段带标记的 nftset 规则，不改变 DNS 上游。**已有 DNS 进程要等下次正常启动才加载。** 内置地址和主动刷新立即可用。省略此选项不会添加规则，升级时也不会移除之前添加的规则。
- LuCI 入口在 **服务 → ChatGPT 防直连**。顶部显示线路、拦截统计和自检。下方可展开拦截记录、保护检查、拦的地址和日志。设置页分常用和高级两栏。
- 升级沿用上述方法，保留 UCI 设置。手工安装的程序在刷写固件后需要重新安装。保留配置不等于保留程序。

## 使用管理页

- **自检** 用保留地址探测规则。代理运行且有本机 SOCKS 入口时，另通过该入口匿名请求 `https://chatgpt.com/cdn-cgi/trace`，验证 TLS 证书，不携带 Cookie、账号或 API 密钥。显示的 IP、地区和边缘机房仅代表这次探测，无法证明每台设备或每条请求的路径相同。
- **自动检测出口** 默认只在状态页打开时进行，同一配置的结果缓存 10 分钟，可在设置里关闭。不支持本机 SOCKS 时跳过。检测失败不会尝试直接联网。保护检查和出口检测分开显示，规则通过也可能暂时连不上代理。
- **换节点** 仅支持已运行的 PassWall Xray 分流节点。默认沿用现有分流。手动点保存才创建或更新 `ChatGPTGuard` 域名规则，涵盖 ChatGPT、OpenAI、部分静态资源与文件域名。规则放在其他分流之前，影响这些域名在 PassWall 的匹配。不能保证只使用 IP 的客户端或语音连接也选中同一节点。
- 保存前在私有副本上运行 PassWall 配置生成和 Xray 校验，核对其他分流、备份原配置。存在未提交的改动时拒绝写入。**保存** 等下次 PassWall 启动后生效。**保存并重启** 会中断所有依赖 PassWall 的连接。要回到默认出口，可选择「跟随默认节点」。安装、日常看护、自检和刷新地址均不会重启 PassWall。
- **更多** 中可以更新地址、重新加载规则、重置统计或手动停用。停用后不再拦截，需要手动启用。拦截记录按检查时段合并，只在内存里保留最近 30 条计数变化。计数从加载或清零时开始，自检单独计数。

## 保护范围

| 流量 | 默认处理 |
| --- | --- |
| 网页、登录、API、WebSocket、Codex、部分文件及静态资源 | 已知 IPv4 / IPv6 地址上的 TCP 和 UDP 80、443 直连被拒绝 |
| 语音 | [官方清单](https://openai.com/chatgpt-voice.json) 的 IPv4 单地址快照，阻止 UDP 3478 和 TCP 443 直连 |
| 其他地址 | 不改变分流。共享同一 IP 和端口的其他服务可能一并被拦 |
| 第三方登录、支付、遥测、其他应用或自定义 API 地址 | 默认不保证覆盖 |

地址有三种来源。

1. [内置清单](files/usr/share/chatgpt-guard/targets.txt)提供开机时的核心 IPv4 地址，随插件版本更新。IP 会变，清单不代表官方专用网段。语音地址单独保存在 [voice4.txt](files/usr/share/chatgpt-guard/voice4.txt)。
2. 检测到 PassWall 表和相应代理进程后，默认每 30 分钟通过路由器现有解析器刷新列出的主机。成功解析后旧地址默认再保留 72 小时。某个域名解析失败保留其上次结果。刷新任务不请求登录、API、会话或外部 IP 查询接口。
3. 可选的 [DNS 应答学习](files/usr/share/chatgpt-guard/dnsmasq.line) 由 dnsmasq 向独立集合添加 chatgpt.com、openai.com、oaistatic.com、oaiusercontent.com、oaistatsig.com 及其子域的地址，超时 72 小时，IPv4 / IPv6 各最多 4096 项。只记录目标地址和有效期，不保存客户端请求日志。另可在设置里补充单个地址。

### 边界

- 识别依据是目的地址和端口。客户端自带加密 DNS、其他解析器、未收录的 CDN 地址、IPv6 地址未学到、域名答案变化、不同网关、旁路、已有硬件或软件加速连接均可能导致漏拦。DNS 请求本身不在拦截范围内。对必须完全禁止直出的设备，还需独立的设备级出口限制。
- 保护不检查 HTTPS 正文，也不判定服务是否可用。使用代理时，路由器只看得到外层连接。代理节点本身回退到本地直连的行为，只有目的地址仍在保护集合时才会被拦。
- 地址学习信任现有 DNS。错误或被污染的结果可能让其他公网 IP 被误拦。大面积共享的 CDN 网段没有整段加入。手动添加地址时也要避免加入代理节点。
- 不扫描、不清理现有连接跟踪。统计只计被本插件拦截的数据包，不能推算出用户次数或历史泄露。自检用文档保留地址，证明对应测试包命中规则，不能证明所有目标已覆盖。
- 删除表、清空规则或损坏插件可能造成短暂空窗。地址快照定期写盘，突然断电可能丢失最新学习项。恢复系统配置后请重新核对自检。

## 原理与维护

插件在启动顺序 S14 建立独立 `inet chatgpt_guard` 表，先于当前测试固件的 firewall 和 network。forward 阻止设备直出，output 在 PassWall 地址转换之后检查本机连接，postrouting 对仍从非回环接口发出的目标包兜底丢弃。TPROXY 标记从 PassWall 的 nftables.sh 读取。nft 批处理原子更新。独立的 procd 进程监听规则变化、周期核对并刷新地址。停止看护进程本身不会卸载已生效的规则。

```sh
C=/usr/libexec/chatgpt-guard/ctl
$C status     # 只读查看
$C selftest   # 自检
$C trace      # 经本机 PassWall 检测出口
$C refresh    # 主动解析
$C repair     # 重新装入规则
$C disable    # 停用拦截，保留学习集合
$C enable     # 恢复拦截
```

备份在安装器打印的 `/etc/chatgpt-guard/backup/pre-…`。需要手动恢复时，核对备份目录和后续改动，运行该目录内的 `sh rollback.sh restore`。如 DNS 文件在安装后另有修改，恢复脚本不会覆盖新内容，需要另行核对标记段。卸载用 `sh /usr/libexec/chatgpt-guard/uninstall.sh`，备份保留。若曾手动保存专用分流，卸载不会自动改动 PassWall。可在 PassWall 中自行删除对应规则或核对保存时的备份。备份目录下的 `passwall-*` 含私人配置，请勿分享。现有 DNS 进程下次启动才读到删除标记段的变动。

维护者可在电脑上运行 `python3 tools/prepare.py` 更新兜底规则和文件校验，再运行 `python3 tools/package.py` 生成安装包。更新语音地址时，下载官方 JSON，执行 `python3 tools/voice.py chatgpt-voice.json` 并审查输出，测试后再替换快照。不要把设备备份或运行时数据放进仓库。

参考 [OpenAI 网络要求](https://help.openai.com/en/articles/9247338-network-recommendations-for-chatgpt-errors-on-web-and-apps) 和 [dnsmasq 文档](https://thekelleys.org.uk/dnsmasq/docs/dnsmasq-man.html)。LuCI 管理页基于 [Claude Guard 1.3.2](https://github.com/ruiwangriji/claude-guard) 的页面改写，沿用其布局和交互，调整了线路识别、地址、记录与检查内容。界面审查方法参考 [unslop](https://github.com/heydamir/unslop)（Damir Sokolovsky，CC BY 4.0），线条图标来自 [Lucide](https://lucide.dev/)，见 [图标许可](LICENSE-ICONS)。[GPL-3.0](LICENSE)。本项目与 OpenAI 无隶属关系，不提供代理服务。请遵守当地法律和服务条款。
