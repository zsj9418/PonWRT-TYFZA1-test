#!/bin/sh
# apply-lucky-extra.sh  ——  给 PonWRT-TYFZA1 加我自己的软件（全部跟随上游最新）
#
# 执行顺序：① 检查仓库 → ② 先加 feed 源地址 → ③ 再加包选择
#          → ④ 加 feeds 安装逻辑 → ⑤ 汇总
#
# 只往少数几个文件里加/改东西，不改上游其余已有行。tyfza1-extra 段落是"整段重写"，
# 所以想增删源/包，只改下面第 1 节的变量，再跑一遍就生效（重复跑不会叠加）。
#
# 除了 configs/feeds.conf、port/configs/tyfza1-compat.config、scripts/prepare_luci_feeds.sh
# 这三个文件，本脚本还会：去掉 base-files.mk 里的 video feed、关掉上游"网络共享"菜单、
# 同步更新断言源列表的上游测试。另有若干叠加文件随仓库一起进 base-files（见 README）。
#
# 用法：  sh apply-lucky-extra.sh /path/to/PonWRT-TYFZA1
#         SKIP_NET_CHECK=1 sh apply-lucky-extra.sh .      # 不联网校验源地址
set -eu

ROOT=${1:-$(pwd)}

# ============ 1. 要加的东西，全写在这里 ============

# feed 源：  名字|仓库地址        （跟默认分支最新，不锁 commit）
FEEDS='lucky|https://github.com/gdy666/luci-app-lucky.git
maofan|https://github.com/huladabang/luci-theme-maofan.git
small|https://github.com/kenzok8/small.git'

# 从上面这些 feed 里要装进固件的包（会 feeds install）
# maofan 四件套：luci-theme-maofan(主题) + luci-app-maofan(概览应用) + maofan-data(数据采集) + maofan-stun(NAT探测)
# honk 两件：luci-app-honk(面板) + honk(核心，kenzok8/small)
FEED_PKGS='lucky luci-app-lucky luci-theme-maofan luci-app-maofan maofan-data maofan-stun luci-app-honk honk'

# 官方 feed 里没有、要从别的仓库取源码的应用：  名字|仓库|在仓库里的目录
# unishare 三件套：luci-app-unishare(界面) → unishare(统一共享管理) → webdav2(WebDAV 后端)
EXT_APPS='luci-app-unishare|https://github.com/linkease/nas-packages-luci.git|luci/luci-app-unishare
unishare|https://github.com/linkease/nas-packages.git|network/services/unishare
webdav2|https://github.com/linkease/nas-packages.git|network/services/webdav2'

# 全部要编进固件的包（写进 tyfza1-compat.config，=y）
PKGS='luci-app-lucky luci-theme-maofan luci-app-maofan maofan-data maofan-stun luci-app-honk honk luci-app-unishare'

# 关掉的上游包（写进 tyfza1-compat.config，`# ... is not set`）
# 上游“网络共享”菜单 = luci-app-samba4；改用 luci-app-unishare 接管 NAS 入口。
# 注意：samba4-server 必须保留——它是 unishare 的后端依赖，删了 unishare 就装不上。
DISABLE_PKGS='luci-app-samba4 luci-i18n-samba4-zh-cn'

# 只编译成 apk、不装进固件的包（写 =m）：lucky 核心太大，单独上传
MOD_PKGS='lucky'

# 本地包/翻译包：不在 feeds 里，靠 sed 写进 .config，编不过不报错（当前为空）
SOFT_PKGS=''

# ============ 2. 内部变量 ============

FEED_NAMES=$(echo "$FEEDS" | cut -d'|' -f1 | tr '\n' ' ' | sed 's/ *$//')

say() {
printf '\n== %s %s\n' "$1" "$2"
}

# 去掉文件里 tyfza1-extra BEGIN … END 整段，并去掉尾部多余空行
strip_section() {
awk '
{ line[NR] = $0 }
END {
for (i = 1; i <= NR; i++) {
if (line[i] ~ /tyfza1-extra BEGIN/) skip = 1
if (!skip) out[++n] = line[i]
if (line[i] ~ /tyfza1-extra END/) skip = 0
}
while (n > 0 && out[n] ~ /^[[:space:]]*$/) n--
for (i = 1; i <= n; i++) print out[i]
}' "$1"
}

# ============ 3. ① 检查 ============

cd "$ROOT"
for f in configs/feeds.conf port/configs/tyfza1-compat.config scripts/prepare_luci_feeds.sh; do
[ -f "$f" ] || {
echo "不是 PonWRT-TYFZA1 仓库根目录：$ROOT（缺少 $f）" >&2
exit 1
}
done
say '1/5' "仓库检查通过：$ROOT"
[ -d port/overlay/target/linux/rtl9617c/base-files ] \
|| echo '  提示：没有 port/overlay/target/linux/rtl9617c/base-files/，Lucky 页面会报错、openvpn-8894 不会进固件' >&2
BEFORE=$(cksum configs/feeds.conf port/configs/tyfza1-compat.config scripts/prepare_luci_feeds.sh)
echo "  要加的源：$(echo $FEED_NAMES)"
echo "  装进固件（=y）：$PKGS"
echo "  只编不装（=m）：$MOD_PKGS   ← lucky 核心太大，后期单独上传"

# ============ 4. ② 先加源地址 ============

say '2/5' '添加 feed 源地址 → configs/feeds.conf'
echo "$FEEDS" | while IFS='|' read -r name url; do
[ -n "$name" ] || continue
if grep -q "^src-git $name " configs/feeds.conf; then
sed -i "s#^src-git $name .*#src-git $name $url#" configs/feeds.conf
echo "  [更新] $name → $url"
else
printf 'src-git %s %s\n' "$name" "$url" >> configs/feeds.conf
echo "  [新增] $name → $url"
fi
done

# 顺手把遗留的 ^<commit> 固定版本去掉（只动我们自己加的 feed，官方 feed 的 pin 保持原样）
for name in $FEED_NAMES; do
if grep -Eq "^src-git $name [^ ]+\^[0-9a-fA-F]{6,}" configs/feeds.conf; then
sed -i -E "s#^(src-git $name [^ ]+)\^[0-9a-fA-F]{6,}.*#\1#" configs/feeds.conf
echo "  [清理] $name 的 ^commit 固定版本已去掉，改为跟随最新"
fi
done

# 源地址能不能拉到（只警告，不阻断）
if [ "${SKIP_NET_CHECK:-0}" != 1 ]; then
echo '  校验源地址（git ls-remote，每个最多 20 秒）：'
echo "$FEEDS" | while IFS='|' read -r name url; do
[ -n "$name" ] || continue
if timeout 20 git ls-remote "$url" HEAD >/dev/null 2>&1; then
echo "    $name 可访问 OK"
else
echo "    $name 拉不到（地址错/仓库改名/当前没网）——先确认这个源再编译" >&2
fi
done
fi

# 软件源严格按 openwrt 快照 5 条：去掉上游 base-files.mk 里的 video feed
# （base-files.mk 的 FeedSourcesAppendAPK 生成 /etc/apk/repositories.d/distfeeds.list）
BFMK=port/overlay/target/linux/rtl9617c/base-files.mk
if [ -f "$BFMK" ] && grep -q 'telephony video,' "$BFMK"; then
sed -i 's/telephony video,/telephony,/' "$BFMK"
echo '  [源] base-files.mk 去掉 video feed（现为 base/luci/packages/routing/telephony）'
fi
# 同步更新断言该源列表的上游测试，避免 CI 误报
APKTEST=scripts/test_apk_repository_config.py
if [ -f "$APKTEST" ] && grep -q "'telephony', 'video')" "$APKTEST"; then
sed -i "s/'telephony', 'video')/'telephony')/" "$APKTEST"
echo '  [源] test_apk_repository_config.py 的期望源列表同步去掉 video'
fi

# ============ 5. ③ 再加包选择 ============

say '3/5' '添加包选择 → port/configs/tyfza1-compat.config'
TMP=$(mktemp)
strip_section port/configs/tyfza1-compat.config > "$TMP"
# 去掉上游“网络共享”(samba4) 菜单行（保留 samba4-server，unishare 依赖它）
for p in $DISABLE_PKGS; do
sed -i "/^CONFIG_PACKAGE_$p=/d; /^# CONFIG_PACKAGE_$p is not set$/d" "$TMP"
done
{
printf '\n'
printf '# --- tyfza1-extra BEGIN ---\n'
printf '# 由 apply-lucky-extra.sh 生成；改包列表请改脚本里的 PKGS / MOD_PKGS 后重跑本脚本。\n'
printf '# 上面的 feed 都不锁 commit，跟随各自默认分支最新。\n'
printf '# 编译加速：开 ccache，配合 Actions 缓存，第二次编译省一大半时间。\n'
printf '# 只是给编译器套一层缓存，不改代码也不改产物体积。\n'
printf 'CONFIG_CCACHE=y\n'
for p in $PKGS; do
printf 'CONFIG_PACKAGE_%s=y\n' "$p"
done
# 关闭上游包（网络共享菜单 luci-app-samba4 / samba4 中文翻译）不在这里写“is not set”：
# 上游 port/scripts/build.sh 会拿本文件逐行核对 make defconfig 后的 .config，
# 而 feed 包的“# ... is not set”经 defconfig 不一定回写（core 包如 dnsmasq 会回写，
# feed 包如 luci-app-samba4 不会）→ 核对直接 exit 1。
# 关闭逻辑改到 prepare_luci_feeds.sh 里直接写 .config（见步骤④的 ⑤ 段），本文件只删上游 =y 行。
printf '# 注意：lucky 核心的 =m 绝对不能写在这个文件里！\n'
printf '# 上游 scripts/embed_kmods.sh 会把这个文件里所有 =m 的包用 apk fetch 预置进\n'
printf '# /usr/share/tyfza1/kmods/，等于又把 13.7MB 核心塞回固件，体积白改。\n'
printf '# lucky=m 只写进 .config（见 prepare_luci_feeds.sh 那一段）。\n'
printf '# --- tyfza1-extra END ---\n'
} >> "$TMP"
mv "$TMP" port/configs/tyfza1-compat.config
echo "  已写入 $(echo $PKGS | wc -w) 行 =y；lucky 的 =m 交给 prepare 脚本写 .config（写这里会被预置进固件）"

# ============ 6. ④ 加 feeds 安装逻辑 ============

say '4/5' '添加 feeds 安装逻辑 → scripts/prepare_luci_feeds.sh'
TMP=$(mktemp)
strip_section scripts/prepare_luci_feeds.sh > "$TMP"
{
printf '\n'
printf '# --- tyfza1-extra BEGIN: lucky / maofan / honk / unishare ---\n'
printf '# 由 apply-lucky-extra.sh 生成，每次运行整段重写，别手改这里。\n'
printf '# 单测 fixture 只拷了 scripts/ 和 configs/，有 port/configs 才算真仓库。\n'
printf 'if [ -f "$P/port/configs/tyfza1-compat.config" ]; then\n'
printf '# ① 先更新第三方 feed（源地址已在 configs/feeds.conf 里）\n'
printf './scripts/feeds update %s\n' "$FEED_NAMES"
printf '# lucky 界面进固件、核心后期单独装：去掉 luci-app-lucky 的 LUCI_DEPENDS 里的 +lucky，\n'
printf '# 否则 defconfig 会顺着依赖把核心也塞进固件，固件体积就大了。\n'
cat <<'LUCKY_DEPS'
LUCKY_APP_MK="$TREE/feeds/lucky/luci-app-lucky/Makefile"
if [ -f "$LUCKY_APP_MK" ]; then
sed -i -E '/LUCI_DEPENDS/ s/\+lucky[[:space:]]*//' "$LUCKY_APP_MK"
if grep -q '^LUCI_DEPENDS:=.*+lucky' "$LUCKY_APP_MK"; then
echo "warning: luci-app-lucky 的 +lucky 依赖没去掉，lucky 核心会被拉进固件" >&2
fi
else
echo "warning: 找不到 $LUCKY_APP_MK，lucky 核心可能仍会被拉进固件" >&2
fi
# 菜单默认 depends.uci: lucky —— 固件里没有 /etc/config/lucky（核心是后期装的）时，
# LuCI 会把 Lucky 菜单项藏起来，表现就是"包装了、界面没入口"。
LUCKY_MENU="$TREE/feeds/lucky/luci-app-lucky/root/usr/share/luci/menu.d/luci-app-lucky.json"
if [ -f "$LUCKY_MENU" ]; then
if command -v python3 >/dev/null 2>&1; then
python3 - "$LUCKY_MENU" <<'LUCKY_MENU_FIX'
import io, json, sys
p = sys.argv[1]
with io.open(p, encoding='utf-8') as fh:
    d = json.load(fh)
for v in d.values():
    if isinstance(v, dict) and isinstance(v.get('depends'), dict):
        v['depends'].pop('uci', None)
        if not v['depends']:
            v.pop('depends')
with io.open(p, 'w', encoding='utf-8') as fh:
    fh.write(json.dumps(d, indent='\t', ensure_ascii=False) + '\n')
LUCKY_MENU_FIX
else
sed -i -e '/"uci": { "lucky": true }/d' \
-e 's/\("acl": \[ "luci-app-lucky" \]\),/\1/' "$LUCKY_MENU"
fi
if grep -q '"uci"' "$LUCKY_MENU"; then
echo "warning: 菜单的 uci 门控没去掉，LuCI 里可能看不到 Lucky（核心没装时）" >&2
fi
else
echo "warning: 找不到 $LUCKY_MENU，菜单可能因缺 /etc/config/lucky 而隐藏" >&2
fi
LUCKY_DEPS
printf '# ② 官方 LuCI feed 里没有的应用：取别的仓库最新源码放到 package/\n'
echo "$EXT_APPS" | while IFS='|' read -r app repo path; do
[ -n "$app" ] || continue
printf 'APP="%s"\n' "$app"
printf 'SRC="$TREE/.$APP-src"\n'
printf 'if [ ! -d "$TREE/package/$APP" ]; then\n'
printf 'rm -rf "$SRC"\n'
printf 'git clone --depth=1 %s "$SRC"\n' "$repo"
printf 'cp -a "$SRC/%s" "$TREE/package/$APP"\n' "$path"
printf 'rm -rf "$SRC"\n'
printf 'fi\n'
printf 'test -f "$TREE/package/$APP/Makefile" || { echo "missing package/$APP/Makefile" >&2; exit 1; }\n'
printf 'sed -i "s#^include \\.\\./\\.\\./luci\\.mk#include $(TOPDIR)/feeds/luci/luci.mk#" "$TREE/package/$APP/Makefile"\n'
printf 'grep -q "feeds/luci/luci.mk" "$TREE/package/$APP/Makefile" || echo "warning: $APP 的 Makefile 没有 include feeds/luci/luci.mk" >&2\n'
done
printf '# ③ 再装包（.config 里那套 install 列表在这些 feed 出现前就算过了）\n'
printf './scripts/feeds install %s\n' "$FEED_PKGS"
printf '# ④ 本地包/翻译包直接写进 .config（去重，避免 is not set 冲突）\n'
printf 'for pkg in %s; do\n' "$SOFT_PKGS"
printf 'sed -i "/^CONFIG_PACKAGE_$pkg=/d" .config\n'
printf 'sed -i "/^# CONFIG_PACKAGE_$pkg is not set$/d" .config\n'
printf 'echo "CONFIG_PACKAGE_$pkg=y" >> .config\n'
printf 'done\n'
printf '# ⑥ lucky 核心只编不装：=m 只写 .config，绝不写 compat.config\n'
printf '# （embed_kmods.sh 会把 compat.config 里所有 =m 的 apk 预置进固件，体积就白省了）\n'
printf 'for pkg in %s; do\n' "$MOD_PKGS"
printf 'sed -i "/^CONFIG_PACKAGE_$pkg=/d" .config\n'
printf 'sed -i "/^# CONFIG_PACKAGE_$pkg is not set$/d" .config\n'
printf 'echo "CONFIG_PACKAGE_$pkg=m" >> .config\n'
printf 'done\n'
printf '# ⑤ 关闭上游包（网络共享菜单 luci-app-samba4 等）：只写 .config，绝不写 compat.config\n'
printf '# （上游 build.sh 拿 compat.config 逐行核对 .config；feed 包的“is not set”\n'
printf '#  经 defconfig 不一定回写，写 compat.config 会让核对失败、编译直接退出）\n'
printf 'for pkg in %s; do\n' "$DISABLE_PKGS"
printf 'sed -i "/^CONFIG_PACKAGE_$pkg=/d" .config\n'
printf 'sed -i "/^# CONFIG_PACKAGE_$pkg is not set$/d" .config\n'
printf 'echo "# CONFIG_PACKAGE_$pkg is not set" >> .config\n'
printf 'done\n'
printf 'fi\n'
printf '# --- tyfza1-extra END ---\n'
} >> "$TMP"
mv "$TMP" scripts/prepare_luci_feeds.sh
echo "  已追加 feeds update → 取外部 app → feeds install → 写入 .config"

# ============ 7. ⑤ 汇总 ============

say '5/5' '汇总'
AFTER=$(cksum configs/feeds.conf port/configs/tyfza1-compat.config scripts/prepare_luci_feeds.sh)
if [ "$BEFORE" = "$AFTER" ]; then
echo "  三个文件内容与运行前一致（补丁已经全部就位，无需改动）"
else
echo "  已更新：configs/feeds.conf、port/configs/tyfza1-compat.config、scripts/prepare_luci_feeds.sh"
fi
echo ''
echo "版本策略：以下全部跟随各自默认分支最新，不锁 commit"
echo "  lucky            https://github.com/gdy666/luci-app-lucky.git"
echo "  maofan 主题/应用/数据/stun https://github.com/huladabang/luci-theme-maofan.git"
echo "  honk 面板/核心    https://github.com/kenzok8/small.git"
echo "  unishare 三件套   https://github.com/linkease/nas-packages-luci.git + nas-packages.git"
echo ''
echo "本次定制："
echo "  - 主题：删 Vantage，改 maofan（主题+应用+数据采集+NAT探测 四件套）"
echo "  - 代理：加 honk 面板 + 核心（kenzok8/small）"
echo "  - 精简：删 luci-app-zerotier/zerotier、openvpn-openssl、mosquitto-client-ssl（含 openvpn-8894 叠加文件）"
echo "  - 网络共享：关掉 luci-app-samba4 菜单，改用 luci-app-unishare（samba4-server 保留作后端）"
echo "  - openssh-sftp-server：上游已内置 =y，无需改动"
echo "  - 软件源：去掉 video，严格 base/luci/packages/routing/telephony 5 条 openwrt 快照源"
echo "  - 时区：新加坡（叠加文件 97-tyfza1-timezone-sg）"
echo "  - LAN 默认 IP：192.168.3.3（叠加文件 97-tyfza1-lan-ip）"
echo "  - ntfs3 挂载：rw,relatime,uid=65534,gid=65534,force,iocharset=utf8（叠加文件 hotplug.d/block/90-ntfs3-options）"
echo ''
echo "注意：不锁版本，同一份配置不同时间可能编出不同固件。"
echo "上游更新后：git pull，再执行本脚本即可。"
