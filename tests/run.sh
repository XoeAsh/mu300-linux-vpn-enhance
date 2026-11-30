#!/bin/sh
# Host-side syntax / compatibility probes; no router filesystem touched.
set -eu
ROOT=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/mu300-enhance-tests.XXXXXX)
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAILED: $1" >&2; exit 1; }
for f in "$ROOT"/*.sh "$ROOT"/assets/mu300-mihomo-selector "$ROOT"/assets/mu300mselect; do
    sh -n "$f" || fail "shell $f"
done
command -v node >/dev/null 2>&1 && for f in "$ROOT"/assets/*.js; do node --check "$f" || fail "JavaScript $f"; done
jq -e '."luci-app-mu300-mihomo-select".read.ubus.mu300mselect==["get"] and
    ."luci-app-mu300-mihomo-select".write.ubus.mu300mselect==["set"]' \
    "$ROOT/assets/luci-app-mu300-mihomo-select.json" >/dev/null || fail ACL
cat > "$T/cli" <<'SRC'
url_get() {
    _p='=https'
    if command -v curl >/dev/null 2>&1; then
        printf 'url = "%s"\n' "$1" | curl -fsSL -m 30 --proto "$_p" --proto-redir "$_p" -K - 2>/dev/null
    fi
}
sub_apply() {
        if ( profile_edit "$_hit" "$3" ) >/dev/null 2>&1; then
            :
        fi
    case $_fmt in
        mihomo) _put "$_sname" mihomo "$_file" ;;
    esac
}
sub_format() {
    if grep -q '^proxies:' "$1"; then echo mihomo; else echo links; fi
}
sub_fetch_apply() {
    fetch_to "$URL" "$_f" || { URL=; URL_INSECURE=; return 1; }
    sub_apply "$1" "$_f" "$_fmt" "$_want"
    rm -f "$_f"
}
subscription_usage() {
    echo "usage: mu300-vpn subscription add NAME URL|- [--type auto|links|mihomo|dae]"
}
subscription_cmd() {
    case $_type in auto|links|mihomo|dae) : ;; esac
}
main() {
    case "$1" in
    off|stop)
        set_enable 0
        svc stop; svc disable
        killswitch_off; ipv6_guard_off; echo "kill switch removed"; routing_cleanup ;;
    esac
}
SRC
awk -v base="$ROOT/snippets/" -f "$ROOT/scripts/patch-native-cli.awk" "$T/cli" > "$T/cli.patched" || fail 'CLI patch'
grep -Fq 'SUB_DOWNLOAD_UA=sing-box/1.14.1' "$T/cli.patched" || fail 'CLI user agent'
grep -Fq 'cmp -s' "$T/cli.patched" || fail 'CLI no-change'
grep -Fq 'subscription import/check failed' "$T/cli.patched" || fail 'CLI invalid complete config'
! awk -v base="$ROOT/snippets/" -f "$ROOT/scripts/patch-native-cli.awk" "$T/cli.patched" >/dev/null 2>&1 || fail 'CLI double patch should fail'
sh "$ROOT/tests/subscriptions.sh" "$T" || fail 'CLI format selection and fallback'
sh -s "$T" <<'SRC' || fail 'DNS redirect cleanup on VPN stop'
set -eu
. "$1/cli.patched"
table=$1/stale-vpn-dns
set_enable() { ENABLE=$1; }
svc() { :; }
killswitch_off() { :; }
ipv6_guard_off() { :; }
routing_cleanup() { :; }
read_enable() { ENABLE=$saved_enable; }
nft() {
    [ "$*" = 'delete table ip mu300_vpn_dns' ] || exit 2
    [ -f "$table" ] && rm "$table"
}
saved_enable=0
touch "$table"
main off >/dev/null
[ ! -e "$table" ]
main stop >/dev/null
saved_enable=1
touch "$table"
main off >/dev/null
[ -f "$table" ]
SRC
cat > "$T/driver" <<'SRC'
MIHOMO_OURS='routing-mark allow-lan bind-address tun dns'
routing-mark: $((MARK))
    echo "tunnel up on $TUN (mihomo $MHPID)"
SRC
awk -f "$ROOT/scripts/patch-mihomo-driver.awk" "$T/driver" > "$T/driver.patched" || fail 'Mihomo driver patch'
grep -Fq 'external-controller-unix: /run/mu300-vpn/mihomo-control.sock' "$T/driver.patched" || fail 'Mihomo socket'
grep -Fq '/usr/libexec/mu300-mihomo-selector restore' "$T/driver.patched" || fail 'Mihomo restore'
! awk -f "$ROOT/scripts/patch-mihomo-driver.awk" "$T/driver.patched" >/dev/null 2>&1 || fail 'driver double patch should fail'
cat > "$T/sb-driver" <<'SRC'
drv_start() { exec "$BIN" run -c "$RUN/config.json" --disable-color; }
SING_BOX_JSON_REBUILD='
def mu_in($list): . as $key | $list | index($key) != null;
  (.endpoints // []) as $eps
| ["dns", "route", "outbounds"] as $keep
| with_entries(select(.key | mu_in($keep)))
| .inbounds = [{"type": "tun", "tag": "tun-in"}]
    | .route = (.route // {})
    | if ($eps | length) > 0
      then .route.rules = [{"inbound": ($eps | map(.tag)), "action": "reject"}] + (.route.rules // []) else . end'
SING_BOX_JSON_NAMES=
valid_id() { case $1 in ''|*[!a-z0-9-]*) return 1 ;; esac; }
singbox_json_rebuild() {
    (
        jq "$SING_BOX_JSON_REBUILD" "$PDIR/config.json" \
        --arg names "$SING_BOX_JSON_NAMES"
    ) > "$1"
}
gen_singbox_json() {
    singbox_json_rebuild "$RUN/config.json" || exit 1
}
SRC
awk -f "$ROOT/scripts/patch-sing-box-driver.awk" "$T/sb-driver" > "$T/sb-driver.patched"
sh -n "$T/sb-driver.patched"
grep -Fq 'prepare-sing-box' "$T/sb-driver.patched" || fail 'sing-box controller startup'
! awk -f "$ROOT/scripts/patch-sing-box-driver.awk" "$T/sb-driver.patched" >/dev/null 2>&1 || fail 'sing-box double patch should fail'
sh -s "$T" <<'SRC' || fail 'sing-box TUN rules'
set -eu
. "$1/sb-driver.patched"
printf 'def rebuild: %s;\n' "$SING_BOX_JSON_REBUILD" > "$1/sb-rules.jq"
cat >> "$1/sb-rules.jq" <<'JQ'
{outbounds: [{type: "direct", tag: "direct"}],
 dns: {rules: [{inbound: "tun", server: "remote"}, {server: "local"}]},
 route: {rules: [{type: "logical", mode: "and", rules: [
   {inbound: ["tun", "wireguard"]}, {port: 53}], action: "hijack-dns"}]}} as $profile
| ($profile + {inbounds: [{type: "tun", tag: "tun"}, {type: "mixed", tag: "mixed"}],
                endpoints: [{tag: "wireguard"}]} | rebuild) as $generated
| $generated.inbounds == [{type: "tun", tag: "tun-in"}]
  and $generated.dns.rules == [{inbound: "tun-in", server: "remote"}, {server: "local"}]
  and $generated.route.rules[0] == {inbound: ["wireguard"], action: "reject"}
  and $generated.route.rules[1].rules == [{inbound: ["tun-in", "wireguard"]}, {port: 53}]
  and ($profile | rebuild | .dns.rules[0].inbound == "tun-in")
  and ($profile | .inbounds = [{type: "tun", tag: "custom"}] | .dns.rules[0].inbound = "custom"
       | rebuild | .dns.rules[0].inbound == "tun-in")
  and ($profile | .inbounds = [{type: "mixed", tag: "tun"}] | rebuild | .dns.rules[0].inbound == "tun")
  and ($profile | .inbounds = [{type: "tun", tag: "tun"}, {type: "tun", tag: "another"}]
       | rebuild | .dns.rules[0].inbound == "tun")
  and ($profile | .endpoints = [{tag: "tun"}] | rebuild | .dns.rules[0].inbound == "tun")
  and ({outbounds: $profile.outbounds} | rebuild | .dns == null and .route.rules == null)
JQ
jq -ne --arg cache_profile "" -f "$1/sb-rules.jq" >/dev/null

PDIR=$1/sb-profile
RUN=$1/sb-run
mkdir "$PDIR" "$RUN"
ACTIVE=fixture
printf '%s\n' '{"dns":{"servers":[{"type":"fakeip","tag":"remote"}]}}' > "$PDIR/config.json"
gen_singbox_json
jq -e '.experimental.cache_file == {
    enabled: true, store_fakeip: true,
    path: "/root/.mu300-linux-vpn-enhance/sing-box-fakeip-fixture.db"}' "$RUN/config.json" >/dev/null
ACTIVE=other gen_singbox_json
jq -e '.experimental.cache_file.path | endswith("/sing-box-fakeip-other.db")' "$RUN/config.json" >/dev/null
ACTIVE='../other' gen_singbox_json
jq -e '.experimental == null' "$RUN/config.json" >/dev/null
SB_ASK=1 gen_singbox_json
jq -e '.experimental == null' "$RUN/config.json" >/dev/null
singbox_json_rebuild "$RUN/check.json"
jq -e '.experimental == null' "$RUN/check.json" >/dev/null
printf '%s\n' '{"dns":{"servers":[{"type":"https","tag":"remote"}]}}' > "$PDIR/config.json"
gen_singbox_json
jq -e '.experimental == null' "$RUN/config.json" >/dev/null
SRC
cat > "$T/vpn-rpc" <<'SRC'
m_sub_add() {
    allowed "${type:-auto}" '(auto|links|mihomo|dae)' || return 1
}
SRC
awk -f "$ROOT/scripts/patch-subscription-rpc.awk" "$T/vpn-rpc" > "$T/vpn-rpc.patched"
sh -n "$T/vpn-rpc.patched"
grep -Fq '(auto|links|mihomo|sing-box|dae)' "$T/vpn-rpc.patched" || fail 'sing-box RPC format'
cat > "$T/sub.js" <<'SRC'
            E('option', { 'value': 'auto' }, [ _('Detect') ]),
            E('option', { 'value': 'mihomo' }, [ _('Clash/mihomo YAML: one mihomo profile') ]),
            V.note(_('The URL usually holds your account token: it is stored on the device readable by root only, and never shown again.'))
SRC
awk -v base="$ROOT/snippets/" -f "$ROOT/scripts/patch-subscription-view.awk" "$T/sub.js" > "$T/sub.patched.js" || fail 'subscriptions page patch'
grep -Fq "_('Detect (prefer full configurations)')" "$T/sub.patched.js" || fail 'subscriptions auto UI'
grep -Fq "'value': 'sing-box'" "$T/sub.patched.js" || fail 'subscriptions sing-box UI'
! awk -v base="$ROOT/snippets/" -f "$ROOT/scripts/patch-subscription-view.awk" "$T/sub.patched.js" >/dev/null 2>&1 || fail 'subscriptions double patch should fail'
cat > "$T/overview.js" <<'SRC'
'require mu300.vpn as V';
return view.extend({
load: function() {
    return Promise.all([ V.status(false), L.resolveDefault(V.call.profiles(), {}) ]);
},
render: function(data) {
    this.paint(data[0], data[1]);
},
reload: function() {
    if (a && a.tagName === 'SELECT') return;
    return Promise.all([ V.status(false), L.resolveDefault(V.call.profiles(), {}) ]).then(function(d) {
        self.paint(d[0], d[1]);
    });
},
paint: function(st, pl) {
    var grid = E('div', { 'class': 'mud-grid' }, [ ctl, ksCard, swCard, ipv6Card ]);
    var title = _('Overview');
}
});
SRC
awk -f "$ROOT/scripts/patch-stock-overview.awk" "$T/overview.js" > "$T/overview.patched.js" || fail 'stock overview patch'
grep -Fq 'MS.card(ms, function()' "$T/overview.patched.js" || fail 'Overview card'
grep -Fq 'MS.load()' "$T/overview.patched.js" || fail 'Overview offline loader'
grep -Fq 'reload: function(force)' "$T/overview.patched.js" || fail 'Overview update'
grep -Fq "'require mu300.mselect_overview_enhance as MS';" "$T/overview.patched.js" || fail 'Overview module'
grep -Fq "var title = _('Overview');" "$T/overview.patched.js" || fail 'upstream translation hook'
! awk -f "$ROOT/scripts/patch-stock-overview.awk" "$T/overview.patched.js" >/dev/null 2>&1 || fail 'Overview double patch should fail'
if command -v node >/dev/null 2>&1; then
    node --check "$T/overview.patched.js" || fail 'Overview generated JS'
    node --check "$T/sub.patched.js" || fail 'Subscription generated JS'
    node "$ROOT/tests/i18n.js" "$ROOT" "$T/sub.patched.js" || fail 'LuCI locales'
fi
printf 'PASS: Shell, LuCI JavaScript, ACL, native CLI, driver, Overview, subscription source matches, double-patch guards.\n'
sh "$ROOT/tests/controller.sh" "$ROOT" "$T"
sh "$ROOT/tests/lifecycle.sh" "$ROOT" "$T"
