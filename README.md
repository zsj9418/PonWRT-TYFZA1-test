# PonWRT-TYFZA1 我的构建套件（2026-12-25）

解压后按目录结构丢进仓库根目录：

```
仓库根/
├─ apply-lucky-extra.sh                      ← 补丁脚本（给上游加源 + 加包）
└─ .github/workflows/
   └─ build-firmware-self.yml                ← 一条流：验证 → 编译 → 发 Release
```

## 这一版的关键点：lucky 界面进固件，核心单独装

| 包 | 配置 | 结果 | 体积 |
|---|---|---|---|
| `luci-app-lucky`（LuCI 界面） | `=y` | **装进固件**，刷完机 LuCI 里就有 lucky 菜单 | 源码仅约 200KB，几乎不占 |
| `lucky`（核心，Go 二进制） | `=m` | **只编译成 apk**，不进固件 | arm64 官方包 13.65MB，压进固件约 14MB |
| maofan 主题/应用/数据/stun、honk 面板+核心、luci-app-unishare | `=y` | 正常进固件 | — |

> 参考实测：上游 `v0.9.5-beta` 的 `sysupgrade.bin` 是 **28.9MB**；lucky 核心全塞进去变成 **43.7MB**，
> 差的 14.8MB 基本就是 lucky 核心。核心改成 `=m` 后应该回到 **29–30MB**。

**为什么必须动一下 Makefile**：`luci-app-lucky` 的 `LUCI_DEPENDS` 里带 `+lucky`，只要界面是 `=y`，
`make defconfig` 就会顺着依赖把核心也改成 `=y` 塞进固件。所以补丁脚本会在 `prepare_luci_feeds.sh` 里加一步：
把 `feeds/lucky/luci-app-lucky/Makefile` 的 `LUCI_DEPENDS` 中的 `+lucky` 去掉（其余依赖全保留）。实测：

```
原始：LUCI_DEPENDS:=+lucky +rpcd-mod-file +lua +libubus-lua +luci-lib-nixio +luci-lib-jsonc +luci-lib-ip
剥离：LUCI_DEPENDS:=+rpcd-mod-file +lua +libubus-lua +luci-lib-nixio +luci-lib-jsonc +luci-lib-ip
```

**`=m` 的包 `make world` 不会编**，所以工作流里单独加了一步
`make package/feeds/lucky/lucky/compile`，产出的 `lucky-*.apk` 收集到 `artifacts/extras/` 并挂到 Release。

### 关键坑：在这个项目里 `=m` 不等于"不进固件"

上游有 `scripts/embed_kmods.sh`，它做的事是：

```sh
# 从 port/configs/tyfza1-compat.config 里抓所有 =m 的包名
packages=$(awk ... "$config" "$tree/.config")
# 用 apk fetch --recursive 把它们下载到固件的离线仓库
"$apk" ... fetch --recursive -o "$root/usr/share/tyfza1/kmods" "$@"
```

也就是说，**只要在 `tyfza1-compat.config` 里写 `CONFIG_PACKAGE_lucky=m`，lucky 核心的 apk
（13.66MB）就会被预置到固件的 `/usr/share/tyfza1/kmods/` 里**，还会进 `packages.adb` 索引。

实测证据（`v0.9.5-beta-lucky-r8`，`sysupgrade.bin` 43.7MB，解开看 rootfs）：

```
13.66 MB  /usr/share/tyfza1/kmods/lucky-3.5.0-r1.apk   ← 核心在这儿躺着
/usr/bin/lucky                                         ← 不存在，确实没"安装"
/lib/apk/packages/lucky.list                           ← 不存在
```

所以核心既没装进系统、又实打实占了 13.7MB 体积，`sysupgrade.bin` 一点没瘦。

**正确做法**：lucky 的 `=m` 只写 `.config`，**绝不写 `tyfza1-compat.config`**。
补丁脚本已经改成这样：

- `tyfza1-compat.config`：只剩 `luci-app-lucky=y` 等，**不出现 `CONFIG_PACKAGE_lucky=`**
- `prepare_luci_feeds.sh` 追加段第 ⑥ 步：`sed` 清掉旧的 lucky 行，再往 `.config` 追加 `CONFIG_PACKAGE_lucky=m`

这样 `embed_kmods.sh` 抓不到 lucky，核心只留在 `bin/` 里由工作流收成 Release 附件。
工作流新增了一道核对：打包后若固件里再次出现 `/usr/share/tyfza1/kmods/lucky-*.apk`，
直接 `::error::` 退出；`sysupgrade.bin` ≥ 38MB 也会告警。

### 界面装了却没菜单？因为上游菜单自带 uci 门控

`luci-app-lucky` 的菜单注册文件 `root/usr/share/luci/menu.d/luci-app-lucky.json` 里写着：

```json
"depends": {
  "acl": [ "luci-app-lucky" ],
  "uci": { "lucky": true }
}
```

`uci: { "lucky": true }` 的意思是：**`/etc/config/lucky` 存在，才显示菜单**。这个配置文件由 lucky
核心包提供，核心不进固件就没有它，于是 LuCI 直接把 Lucky 菜单藏起来——表现就是
「包在、界面好好的，但左侧没有 Lucky」。

所以补丁脚本还会把这条 uci 门控去掉（只留 acl），菜单就恒显示：

```
原始：{"admin/services/lucky":{...,"depends":{"acl":["luci-app-lucky"],"uci":{"lucky":true}}}}
剥离：{"admin/services/lucky":{...,"depends":{"acl":["luci-app-lucky"]}}}
```

点进去时界面会自己检测核心状态（它的 acl 里本来就有 `lucky-backup core-status` / `core-install`
这些权限，说明上游就是按「界面与核心可分离」设计的），显示"未安装/未运行"，装完核心刷新即可。

注意：这个界面版本（3.0.0-31）会把视图文件重命名成 `config-3_0_0-31.js` 并同步改菜单里的
`"path"`，所以 `check` 会顺手验证这一步没被打乱。

刷完机装核心：

```
apk add --allow-untrusted /tmp/lucky-*.apk
```

装完刷新 LuCI 即可用；以后升级只换 apk，不用重编固件。

## 本版额外定制（主题 / honk / 精简 / 网络共享 / 时区 / LAN / ntfs3 / 软件源）

除 lucky 外，本版还做了下面几项改动，全部落在补丁脚本 + 叠加文件里，幂等、可回退：

| 需求 | 做法 | 位置 |
|---|---|---|
| 主题换 **maofan**（删 Vantage） | 删 `luci-theme-vantage` / `luci-app-vantage` 与 vantage feed，改加 maofan 四件套：`luci-theme-maofan`(主题) + `luci-app-maofan`(概览应用) + `maofan-data`(数据采集，含 collector 服务) + `maofan-stun`(NAT 探测)；主题包自带 `30-luci-theme-maofan` 会切到 maofan | `apply-lucky-extra.sh` 的 `FEEDS` / `FEED_PKGS` / `PKGS` |
| 加 **honk 面板 + 核心** | 加 `kenzok8/small` feed，装 `luci-app-honk`(面板) + `honk`(核心，预编译 aarch64 二进制；依赖 `kmod-sched-bpf`/`kmod-veth`/`kmod-nft-queue`/`v2ray-geoip`/`v2ray-geosite` 等，由快照源解析) | `apply-lucky-extra.sh` 的 `FEEDS` / `FEED_PKGS` / `PKGS` |
| **精简**：删多余插件 | 删 `luci-app-zerotier` + `zerotier`、`openvpn-openssl`、`mosquitto-client-ssl`；并删除套件自带的 `openvpn-8894` 叠加文件（init.d / 配置 / uci-defaults） | `apply-lucky-extra.sh` 的 `PKGS` / `EXT_APPS`；叠加目录 |
| 删除“网络共享”，改用 **luci-app-unishare** | 关掉 `luci-app-samba4` + `luci-i18n-samba4-zh-cn` 菜单；**保留 `samba4-server`**（unishare 的后端依赖）；加入 `luci-app-unishare`（源码：`linkease/nas-packages-luci` → `luci/luci-app-unishare`，依赖 `unishare` → `webdav2`，均在 `linkease/nas-packages`） | `apply-lucky-extra.sh` 的 `PKGS` / `DISABLE_PKGS` / `EXT_APPS`；关闭逻辑写进 `prepare_luci_feeds.sh` ⑤ 段 |
| 加 **openssh-sftp-server** | 上游已内置 `CONFIG_PACKAGE_openssh-sftp-server=y`，无需改动 | — |
| **ntfs3 挂载参数** | 叠加 hotplug 脚本，检测到 ntfs3 就用 `rw,relatime,uid=65534,gid=65534,force,iocharset=utf8` 重挂（中文文件名正常显示） | `port/overlay/.../base-files/etc/hotplug.d/block/90-ntfs3-options` |
| **软件源严格 5 条** | 上游 `base-files.mk` 默认 6 条（多一个 `video`）；补丁去掉 video，只留 `base/luci/packages/routing/telephony` 的 openwrt 快照源 | `apply-lucky-extra.sh`（sed `base-files.mk`，并同步改 `test_apk_repository_config.py`） |
| **时区新加坡** | 叠加 uci-defaults，默认时区设为 `Asia/Singapore` / `SGT-8`（空白或旧默认 Shanghai 时改写，用户自设的不动） | `.../base-files/etc/uci-defaults/97-tyfza1-timezone-sg` |
| **LAN 默认 IP 192.168.3.3** | 叠加 uci-defaults，把默认 `192.168.1.1` 改为 `192.168.3.3`（DHCP 段自动跟到 192.168.3.x；旧默认才改，用户自设的不动） | `.../base-files/etc/uci-defaults/97-tyfza1-lan-ip` |

> **为什么“删网络共享”要保留 samba4-server**：`unishare` 的依赖是 `+samba4-server +webdav2`——它是“统一管理 samba/webdav 的前端”。所以只能删**菜单**（`luci-app-samba4`），不能删 `samba4-server`，否则 unishare 装不上。

> **坑：关上游包不能写进 `tyfza1-compat.config`**。上游 `port/scripts/build.sh` 在 `make defconfig` 之后会拿
> `tyfza1-compat.config` **逐行核对** `.config`：`=y` 行必须原样出现，`# ... is not set` 行也必须原样出现，
> 对不上就 `exit 1`。实测 `core` 包（上游自带的 `dnsmasq`/`ip-tiny`）的 “is not set” 会回写，但 **feed 包
> （`luci-app-samba4`）经 defconfig 不回写** → 核对失败、编译在 defconfig 后立刻退出（就是这次 CI 的报错）。
> 所以关闭 `luci-app-samba4` 改成在 `prepare_luci_feeds.sh` 里、**defconfig 之前**直接往 `.config` 追加
> `# CONFIG_PACKAGE_luci-app-samba4 is not set`；`tyfza1-compat.config` 里只删掉上游的 `=y` 行、不再出现该包。

> unishare / webdav2 来自第三方仓库、**不锁版本**，且 `webdav2` 是 Go 包，会略微增加编译时间。

> 时区脚本编号 `97`，晚于上游的 `95-tyfza1-timezone`（先写 Shanghai）执行，因此最终固定为新加坡。

## 第二次编译能快多少

已开 **ccache**（`CONFIG_CCACHE=y` + Actions 缓存 `~/.ccache`），场景如下：

| 情况 | 大致耗时 | 说明 |
|---|---|---|
| 第一次（缓存空） | 80 分钟 | 还要额外花时间填缓存 |
| 第二次（同一基线，只改配置/包列表） | **30–40 分钟** | 大部分目标文件直接命中 |
| 第二次（上游 main 有更新） | 45–60 分钟 | 变化的那部分要重编，其余命中 |

**省不掉的部分**：工具链（host + aarch64-gcc，15–20 分钟）、rootfs 打包、PE/OMCI 链接（8–12 分钟）。
这就是 OpenWrt 云编译的物理下限，任何缓存都绕不过——镜像要整个重新打包。

想要更狠，把 workflow 里「恢复工具链（可选）」那 5 行注释打开，连 `staging_dir` 一起缓存：

```yaml
# - name: 恢复工具链（可选）
#   uses: actions/cache@v4
#   with:
#     path: sources/openwrt/staging_dir
```

能再省 15 分钟，但 runner 镜像（Ubuntu 24.04 补丁版本）更新后这个缓存可能失效，症状是莫名其妙的
链接错误。**只在连着几天反复编译时开，平时关着。**

几个实际限制：

- GitHub 的 Actions 缓存**单仓库总量 10GB**，超了会按最近使用时间淘汰旧缓存。ccache 限制 3GB（`CCACHE_MAXSIZE`），够用。
- 缓存在**分支间不完全共享**，从主仓库默认分支（main）dispatch 命中率最高。
- 缓存 7 天没被访问会自动清掉（GitHub 规则）。
- `dl` 下载缓存改成了前缀兜底（`restore-keys: openwrt-dl-Linux-`），上游换基线时也能复用大部分已下载的源码包。
- 编译完的日志里会有 `ccache -s` 统计，看 `cache hit (direct)` 比例：第二次通常在 80% 以上。

## 触发：先验证补丁，再决定编不编

Actions → **Build firmware (self-contained)** → Run workflow，`mode` 下拉框：

| mode | 做什么 | 耗时 |
|---|---|---|
| **check**（默认） | 只验证：静态检查 + 幂等检查 + 真拉 lucky/maofan/small feeds 试安装 + 验证 `+lucky` 能剥掉 + 打印核心包体积，不编译不发布 | 约 5 分钟 |
| **full** | 先跑同一套验证，**验证通过才**编译并发布 Release | 约 80 分钟 |

`build_only` 只在 `mode=full` 时生效：勾上只编译不发 Release，产物在 Actions 的 Artifacts。

## 怎么确认补丁真的生效了

仓库里 `apply-lucky-extra.sh` 必须是 **8723 字节**那一版（旧的 5047 字节版本里 lucky 还是 `=y`，跑出来就是 43.7MB）。
`check` 跑完在 Summary 里能看到「装进固件 / 只编不装」两行清单；静态检查里如果 `lucky` 不是 `=m` 会直接报错：

```
缺少 CONFIG_PACKAGE_lucky=m（核心必须只编不装，否则固件会大 14MB）
```

## 补丁脚本做了什么（apply-lucky-extra.sh）

开头集中 5 个变量，改配置只改这里：

| 变量 | 含义 |
|---|---|
| `FEEDS` | feed 源，格式 `名字|地址`（默认分支最新，不锁 commit） |
| `FEED_PKGS` | 从这些 feed 里要 `feeds install` 的包 |
| `EXT_APPS` | 官方 feed 里没有、要从别的仓库取源码的 LuCI 应用，`名字|仓库|目录` |
| `PKGS` | 要 `=y` 装进固件的包 |
| `DISABLE_PKGS` | 要关掉的上游包（写 `# ... is not set`），当前关上游“网络共享”菜单 |
| `MOD_PKGS` | 要 `=m` 只编译、不进固件的包（当前只有 `lucky`） |
| `SOFT_PKGS` | 不在 feeds 里、靠 sed 直接写 `.config` 的本地包/翻译包（当前为空） |

执行顺序固定为 **先源后包**：

1. **①检查仓库**（三个文件是否齐全）
2. **②先加源地址** `configs/feeds.conf`：缺就追加，有就更新成最新；清掉自己 feed 上的 `^<commit>`
   （**官方 packages/luci 两行的 pin 不动**）；`git ls-remote` 校验每个源能否拉到
3. **③再加包选择** `port/configs/tyfza1-compat.config`：`PKGS` 写 `=y`，`MOD_PKGS` 写 `=m`
4. **④加 feeds 逻辑** `scripts/prepare_luci_feeds.sh` 末尾追加一段：
   `feeds update 源` → 剥掉 `luci-app-lucky` 的 `+lucky` 依赖 → 取外部 app 源码到 `package/`
   → `feeds install 包` → 本地包/翻译包写进 `.config`
5. **⑤汇总**：三个文件有无变化、各组件跟随哪个仓库

第 ③④ 步段落带 `# --- tyfza1-extra BEGIN/END ---` 标记，**每次运行整段重写**，改完变量再跑一遍就生效、
不会越叠越长（实测第二遍跑完三个文件字节完全一致）。

## 版本策略：全部跟随最新（不锁版本）

| 组件 | 来源 | 版本 |
|---|---|---|
| lucky（核心 + 界面） | `github.com/gdy666/luci-app-lucky` | 默认分支 HEAD |
| maofan 主题/应用/数据/stun | `github.com/huladabang/luci-theme-maofan` | 默认分支 HEAD |
| honk 面板/核心 | `github.com/kenzok8/small` | 默认分支 HEAD |
| unishare 三件套 | `linkease/nas-packages-luci` + `linkease/nas-packages` | 默认分支 HEAD |

代价：同一份配置不同天编出来的固件可能不一样。要临时锁版本，改 `apply-lucky-extra.sh` 里 `FEEDS` 行加
`^<commit>`；外部 app（`EXT_APPS` 里 unishare 那段）换回 `git init` + `fetch --depth=1 origin <sha>` + `checkout --detach FETCH_HEAD`。

## 已知前提

- 仓库 secret `TYFZA1_FIT_SIGNING_KEY` 已配好（签名用）
- 依赖上游三个入口脚本不变：`port/scripts/prepare.sh`、`port/scripts/build.sh`、`scripts/package_release.sh`
- 固件用 apk 包管理，核心包后缀 `.apk`

## 403 Resource not accessible by integration

`Settings → Actions → General → Workflow permissions → 选 "Read and write permissions" → 点该区块的 Save`

别用 `gh api repos/... .permissions.push` 判断权限——对 Actions 自带 token 永远返回 `push=false`，
会误报。本工作流是真写一次临时标签再删掉，且**警告不阻断**。

备用：建 PAT（classic，勾 `repo`）存成 secret `RELEASE_TOKEN`，把发布步骤的
`GH_TOKEN: ${{ github.token }}` 换成 `${{ secrets.RELEASE_TOKEN }}`。

## 编译成功但发布失败时，别急着重跑

`上传 Actions 产物` 是 `if: always()`，固件和 lucky 核心包都已存下来：
运行页面底部 Artifacts → `firmware-and-build-log` → `artifacts/release/` 是 6 个固件文件，
`artifacts/extras/` 是 `lucky-*.apk`，可手动拖进 Releases。

## 硬件参考

512MB 内存 / 4×Cortex-A55@1.2GHz / UBI ≈251MB。
