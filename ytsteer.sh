#!/bin/sh
set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin

TABLE=ytsteer
SELF=/usr/bin/ytsteer
INIT=/etc/init.d/ytsteer
LOG=/var/log/ytsteer.log
STATE=/root/ytsteer.state
IPMAP=/root/ytsteer.ipmap
LAN=${LAN:-192.168.1.0/24}
LANIF=${LANIF:-br-lan}
WANIF=${WANIF:-wan}
SNI=${SNI:-steer.googlevideo.com}
BLOCKS=${BLOCKS:-"51200 51264 51328 51392 51456 51520 51584 51648 51712 51776 51840 51904 51968 52032 52096 52160"}
LOOP_SECS=2
REFRESH_TICKS=30
MAXIP=8
PROBE_TIMEOUT=${PROBE_TIMEOUT:-2}
CLASSIFY_TIMEOUT=${CLASSIFY_TIMEOUT:-1}
PENDFLAG=/tmp/ytsteer.pending
FRONTEND_STATE=${FRONTEND_STATE:-/root/ytsteer.frontend}
FRONTEND_FAILS=/tmp/ytsteer.frontend.fails
FRONTEND_BEGIN='# ytsteer-frontend begin'
FRONTEND_END='# ytsteer-frontend end'
FRONTEND_LEGACY_CONF=/etc/ytsteer-frontend.conf
FRONTEND_HOSTS="youtube.com youtubei.googleapis.com youtube.googleapis.com youtubeembeddedplayer.googleapis.com jnn-pa.googleapis.com"
FRONTEND_PROBE_HOSTS="www.youtube.com youtubei.googleapis.com"
FRONTEND_DISCOVER="s.ytimg.com yt3.ggpht.com youtube-ui.l.google.com wide-youtube.l.google.com i.ytimg.com www.gstatic.com www.google.com play.googleapis.com"
SNAP_yt4=
SNAP_ytp0=
SNAP_ytp1=
SNAP_ytbad=

log() {
  printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG" 2>/dev/null
  n=$(wc -c < "$LOG" 2>/dev/null || echo 0)
  if [ "${n:-0}" -gt 262144 ]; then
    tail -n 800 "$LOG" > "$LOG.t" 2>/dev/null && cat "$LOG.t" > "$LOG" && rm -f "$LOG.t"
  fi
}

wanip() {
  ip -4 route get 1.1.1.1 2>/dev/null |
    awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1);exit}}'
}

probe() {
  _o=$(curl -sk -o /dev/null --max-time "${3:-$PROBE_TIMEOUT}" --resolve "$SNI:443:$1" --local-port "$2" \
    -w '%{http_code} %{time_total}' "https://$SNI/" 2>/dev/null)
  printf '%s %s\n' "${_o:-000 0}" "$?"
}

score_probe() {
  case "$1:$2" in
    *:45) echo r ;;
    000:28) echo 0 ;;
    000:35|000:52|000:56) echo 1 ;;
    000:*) echo u ;;
    *) echo 1 ;;
  esac
}

bit_pass() {
  _ip=$1; _b=$2; _bit=$3; _slot=$4; _to=${5:-$PROBE_TIMEOUT}; _n=0
  while [ "$_n" -lt 8 ]; do
    _j=$(( (_slot + _n) % 32 ))
    _p=$(( _b + _bit * 4 + 8 * (_j / 4) + (_j % 4) ))
    _r=$(probe "$_ip" "$_p" "$_to")
    set -- $_r
    _c=${1:-000}; _rc=${3:-}
    [ -n "$_c" ] || _c=000
    _v=$(score_probe "$_c" "$_rc")
    case "$_v" in
      r) _n=$((_n+1)) ;;
      *) echo "$_v"; return ;;
    esac
  done
  echo u
}

frontend_current() {
  [ -f "$FRONTEND_STATE" ] && awk 'NF { print $1; exit }' "$FRONTEND_STATE" 2>/dev/null
}

frontend_fails() {
  _f=$(cat "$FRONTEND_FAILS" 2>/dev/null)
  case "$_f" in ''|*[!0-9]*) _f=0 ;; esac
  echo "$_f"
}

frontend_pin() {
  _ip=$1
  [ -n "$_ip" ] || return 0
  nft flush set inet "$TABLE" ytui_pin 2>/dev/null || true
  nft add element inet "$TABLE" ytui_pin "{ $_ip }" 2>/dev/null || true
}

frontend_restore_ytui() {
  _ip=$(frontend_current)
  [ -n "$_ip" ] || return 0
  frontend_pin "$_ip"
}

frontend_probe_ip() {
  _ip=$1
  [ -n "$_ip" ] || return 1
  for _h in $FRONTEND_PROBE_HOSTS; do
    _o=$(curl -sk -o /dev/null --connect-timeout 2 --max-time 3 --resolve "$_h:443:$_ip" \
      -w '%{http_code}' "https://$_h/" 2>/dev/null)
    _rc=$?
    [ "$_rc" = 0 ] || return 1
    case "$_o" in
      [1-5][0-9][0-9]) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

frontend_dns_a() {
  _h=$1
  _r=$(nslookup "$_h" 127.0.0.1 2>/dev/null |
    awk '$1=="Address:" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2 }')
  if [ -z "$_r" ]; then
    _r=$(curl -sk --max-time 4 "https://dns.google/resolve?name=$_h&type=A" 2>/dev/null |
      grep -oE '"data":"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"' | cut -d'"' -f4)
  fi
  [ -n "$_r" ] && printf '%s\n' "$_r"
}

frontend_candidates() {
  for _h in $FRONTEND_DISCOVER; do
    frontend_dns_a "$_h"
  done | awk 'NF && !seen[$1]++ { print $1 }'
}

frontend_write_conf() {
  _ip=$1
  _tmp=/tmp/dnsmasq.conf.ytsteer.$$
  awk -v b="$FRONTEND_BEGIN" -v e="$FRONTEND_END" '
    $0 == b { skip=1; next }
    skip { if ($0 == e) skip=0; next }
    /^address=\/(youtube[.]com|youtubei[.]googleapis[.]com|youtube[.]googleapis[.]com|youtubeembeddedplayer[.]googleapis[.]com|jnn-pa[.]googleapis[.]com)\// { next }
    /^conf-file=.*ytsteer-frontend[.]conf$/ { next }
    { print }
  ' /etc/dnsmasq.conf > "$_tmp" || return 1
  {
    printf '%s\n' "$FRONTEND_BEGIN"
    for _h in $FRONTEND_HOSTS; do
      printf 'address=/%s/%s\n' "$_h" "$_ip"
    done
    printf '%s\n' "$FRONTEND_END"
  } >> "$_tmp" || { rm -f "$_tmp"; return 1; }
  FRONT_CHANGED=0
  cmp -s "$_tmp" /etc/dnsmasq.conf 2>/dev/null || FRONT_CHANGED=1
  if [ "$FRONT_CHANGED" = 1 ]; then
    if ! dnsmasq --test -C "$_tmp" >/dev/null 2>&1; then
      rm -f "$_tmp"
      log "frontend bad dnsmasq config ip=$_ip"
      return 1
    fi
    cat "$_tmp" > /etc/dnsmasq.conf || { rm -f "$_tmp"; return 1; }
  fi
  rm -f "$_tmp"
  return 0
}

frontend_install() {
  _ip=$1
  [ -n "$_ip" ] || return 1
  frontend_write_conf "$_ip" || return 1
  _cur=$(frontend_current)
  if [ "$_cur" != "$_ip" ]; then
    printf '%s\n' "$_ip" > "$FRONTEND_STATE.tmp" &&
      cat "$FRONTEND_STATE.tmp" > "$FRONTEND_STATE" &&
      rm -f "$FRONTEND_STATE.tmp"
  fi
  frontend_pin "$_ip"
  if [ "$FRONT_CHANGED" = 1 ]; then
    /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
    log "frontend dnsmasq restarted ip=$_ip"
  fi
  return 0
}

frontend_rotate() {
  _old=$1
  _new=
  _n=0
  for _ip in $(frontend_candidates); do
    [ "$_ip" = "$_old" ] && continue
    _n=$((_n + 1))
    [ "$_n" -gt 16 ] && break
    if frontend_probe_ip "$_ip"; then
      _new=$_ip
      break
    fi
  done
  if [ -z "$_new" ]; then
    log "frontend no candidate old=${_old:-none}"
    return 1
  fi
  frontend_install "$_new" || return 1
  printf '0\n' > "$FRONTEND_FAILS"
  log "frontend switch old=${_old:-none} new=$_new"
  return 0
}

frontend_check() {
  lock_acquire front 120 || { log "frontend check busy"; return 0; }
  _cur=$(frontend_current)
  if [ -z "$_cur" ]; then
    log "frontend no state"
    frontend_rotate ""
    lock_release front
    return 0
  fi
  if frontend_probe_ip "$_cur"; then
    _f=$(frontend_fails)
    if [ "$_f" != 0 ]; then
      printf '0\n' > "$FRONTEND_FAILS"
      log "frontend up ip=$_cur"
    fi
    frontend_install "$_cur"
    lock_release front
    return 0
  fi
  _f=$(frontend_fails)
  _f=$((_f + 1))
  printf '%s\n' "$_f" > "$FRONTEND_FAILS"
  log "frontend dead ip=$_cur fails=$_f"
  if [ "$_f" -ge 2 ]; then
    frontend_rotate "$_cur"
  else
    frontend_pin "$_cur"
  fi
  lock_release front
  return 0
}

ensure_table() {
  nft add table inet "$TABLE" 2>/dev/null || true
  nft add set inet "$TABLE" yt4 '{ type ipv4_addr; flags timeout; timeout 1h; }' 2>/dev/null || true
  nft add set inet "$TABLE" ytp0 '{ type ipv4_addr; flags timeout; timeout 1h; }' 2>/dev/null || true
  nft add set inet "$TABLE" ytp1 '{ type ipv4_addr; flags timeout; timeout 1h; }' 2>/dev/null || true
  nft add set inet "$TABLE" ytbad '{ type ipv4_addr; flags timeout; timeout 30m; }' 2>/dev/null || true
  nft add set inet "$TABLE" ytui '{ type ipv4_addr; flags timeout; timeout 1h; }' 2>/dev/null || true
  nft add set inet "$TABLE" ytui_pin '{ type ipv4_addr; }' 2>/dev/null || true
  nft add chain inet "$TABLE" pre '{ type filter hook prerouting priority -160; policy accept; }' 2>/dev/null || true
  nft add chain inet "$TABLE" post '{ type nat hook postrouting priority 99; policy accept; }' 2>/dev/null || true
  nft add chain inet "$TABLE" dnsdelay '{ type filter hook output priority -150; policy accept; }' 2>/dev/null || true
  restore_ipmap
  frontend_restore_ytui
}

table_delete() {
  nft delete table inet "$TABLE" 2>/dev/null || true
}

set_ips() {
  nft list set inet "$TABLE" "$1" 2>/dev/null | awk '
    { while (match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
        print substr($0, RSTART, RLENGTH)
        $0 = substr($0, RSTART + RLENGTH) } }'
}

snapshot_load() {
  _snap_out=$(nft list table inet "$TABLE" 2>/dev/null) || return 1
  eval "$(printf '%s\n' "$_snap_out" | awk '
    /^\tset [A-Za-z0-9_]+ \{/ { s=$2; inel=0; next }
    /^\t\}/ { s=""; inel=0; next }
    s != "" && /elements = \{/ { inel=1 }
    inel {
      line=$0
      while (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
        ips[s] = ips[s] " " substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
      }
      if ($0 ~ /}/) { inel=0; s="" }
    }
    END {
      n = split("yt4 ytp0 ytp1 ytbad ytui", names, " ")
      for (i = 1; i <= n; i++) {
        v = ips[names[i]]
        sub(/^ /, "", v)
        printf "SNAP_%s=\"%s\"\n", names[i], v
      }
    }')"
}

add_ip() {
  nft add element inet "$TABLE" "$1" "{ $2 }" 2>/dev/null || true
}

state_g() { awk -v b="$1" '$1==b{print $2}' "$STATE" 2>/dev/null; }
state_status() { awk -v b="$1" '$1==b{print $3}' "$STATE" 2>/dev/null; }
state_wan() { awk '$1=="wan"{print $2}' "$STATE" 2>/dev/null; }

state_set() {
  awk -v b="$1" -v g="$2" -v s="$3" '
    $1==b { print b" "g" "s; next }
    { print }' "$STATE" > "$STATE.t" 2>/dev/null &&
    cat "$STATE.t" > "$STATE" && rm -f "$STATE.t"
}

set_state_wan() {
  awk -v w="$1" '$1=="wan"{print "wan " w; next} {print}' "$STATE" > "$STATE.t" 2>/dev/null &&
    cat "$STATE.t" > "$STATE" && rm -f "$STATE.t"
}

usable() { awk '$1 ~ /^[0-9]+$/ && $3=="ok" {print $1, $2}' "$STATE" 2>/dev/null; }

state_blocks() {
  _c=$(awk '$1 ~ /^[0-9]+$/{n++} END{print n+0}' "$STATE" 2>/dev/null)
  echo "${_c:-0}"
}

usable_count() {
  _c=$(awk '$1 ~ /^[0-9]+$/ && $3=="ok"{n++} END{print n+0}' "$STATE" 2>/dev/null)
  echo "${_c:-0}"
}

ipmap_class() {
  awk -v ip="$1" -v now="$(date +%s)" '
    $1==ip && (now-$3) < 7200 { c=$2 } END{ if (c!="") print c }' "$IPMAP" 2>/dev/null
}

ipmap_append() {
  printf '%s %s %s\n' "$1" "$2" "$(date +%s)" >> "$IPMAP"
}

ipmap_put() {
  ipmap_drop "$1"
  ipmap_append "$1" "$2"
}

ipmap_drop() {
  [ -f "$IPMAP" ] || return 0
  awk -v ip="$1" '$1==ip{f=1} END{exit !f}' "$IPMAP" 2>/dev/null || return 0
  awk -v ip="$1" '$1!=ip' "$IPMAP" > "$IPMAP.t" 2>/dev/null &&
    cat "$IPMAP.t" > "$IPMAP" && rm -f "$IPMAP.t"
}

first_unbad_ip() {
  _bad=$(set_ips ytbad | tr '\n' ' ')
  set_ips yt4 | awk -v bad="$_bad" '
    BEGIN { n = split(bad, a, " ") }
    { for (i = 1; i <= n; i++) if (a[i] == $1) next; print; exit }'
}

ref_ip() {
  awk -v c="$1" -v now="$(date +%s)" '
    $2==c && (now-$3)<7200 { if ($3>=best) { best=$3; ip=$1 } }
    END { if (ip!="") print ip }' "$IPMAP" 2>/dev/null
}

restore_ipmap() {
  [ -f "$IPMAP" ] || return 0
  _e0=$(set_ips ytp0)
  _e1=$(set_ips ytp1)
  # nothing to do only when both class sets are already populated
  [ -z "$_e0" ] || [ -z "$_e1" ] || return 0
  _bad=$(set_ips ytbad | tr '\n' ' ')
  _pairs=$(awk -v now="$(date +%s)" -v bad="$_bad" -v e0="${_e0:+1}" -v e1="${_e1:+1}" '
    BEGIN { n = split(bad, a, " "); for (i = 1; i <= n; i++) B[a[i]] = 1 }
    /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+ / && ($2 == "0" || $2 == "1") && (now - $3) < 3600 {
      if (($2 == "0" && e0 != "") || ($2 == "1" && e1 != "")) next
      k = $1
      if (!(k in TS) || $3 > TS[k]) { TS[k] = $3; CL[k] = $2 }
    }
    END { for (k in TS) if (!(k in B)) print k, CL[k] }' "$IPMAP" 2>/dev/null)
  [ -n "$_pairs" ] || return 0
  set -- $_pairs
  _added=0
  while [ $# -ge 2 ]; do
    add_ip yt4 "$1"
    add_ip "ytp$2" "$1"
    _added=$((_added + 1))
    shift 2
  done
  [ "$_added" -gt 0 ] && log "restore ipmap added=$_added"
  return 0
}

ipmap_prune() {
  [ -f "$IPMAP" ] || return 0
  _need=$(awk -v now="$(date +%s)" '
    (now-$3) >= 7200 { n++ }
    { c[$1]++; if (c[$1] > 1) n++ }
    END { print n+0 }' "$IPMAP" 2>/dev/null)
  [ "${_need:-0}" = 0 ] && return 0
  awk -v now="$(date +%s)" '
    (now-$3) < 7200 {
      if (!($1 in TS) || $3 > TS[$1]) { TS[$1]=$3; CL[$1]=$2 }
    }
    END { for (k in TS) print k, CL[k], TS[k] }' "$IPMAP" > "$IPMAP.t" 2>/dev/null &&
    cat "$IPMAP.t" > "$IPMAP" && rm -f "$IPMAP.t"
}

apply_rules() {
  _wan=$1
  [ -n "$_wan" ] || return 1
  set -- $(usable)
  _n=$(( $# / 2 ))
  if [ "$_n" -lt 1 ]; then
    log "apply: no usable blocks"
    return 1
  fi
  _m=$((_n * 8))
  {
    echo "flush chain inet $TABLE pre"
    echo "flush chain inet $TABLE post"
    echo "flush chain inet $TABLE dnsdelay"
    echo "add rule inet $TABLE dnsdelay oifname \"$LANIF\" ip saddr $LAN ip daddr $LAN udp sport 53 queue num 301 bypass"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @ytp0 tcp dport 443 ct state new counter ct mark set numgen inc mod $_m offset 1 return"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @ytp1 tcp dport 443 ct state new counter ct mark set numgen inc mod $_m offset 1 return"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @ytbad tcp dport 443 ct state new return"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @yt4 tcp dport 443 tcp flags syn ct state new counter drop"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @yt4 udp dport 443 counter reject"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @ytui udp dport 443 counter reject"
    echo "add rule inet $TABLE pre iifname \"$LANIF\" ip saddr $LAN ip daddr @ytui_pin udp dport 443 counter reject with icmp port-unreachable"
    _i=0
    while [ $# -ge 2 ]; do
      _b=$1; _g=$2; shift 2
      _i=$((_i + 1))
      _c=0
      while [ "$_c" -lt 8 ]; do
        _mk=$(((_i - 1) * 8 + _c + 1))
        _c0=$(( _b + 8 * _c + 4 * _g ))
        _c1=$(( _b + 8 * _c + 4 * (1 - _g) ))
        echo "add rule inet $TABLE post oifname \"$WANIF\" ip saddr $LAN ip daddr @ytp0 tcp dport 443 ct mark $_mk counter snat ip to $_wan:$_c0-$((_c0+3))"
        echo "add rule inet $TABLE post oifname \"$WANIF\" ip saddr $LAN ip daddr @ytp1 tcp dport 443 ct mark $_mk counter snat ip to $_wan:$_c1-$((_c1+3))"
        _c=$((_c + 1))
      done
    done
  } | nft -f - || { log "apply: nft batch failed"; return 1; }
  log "applied blocks=$_n wan=$_wan"
  return 0
}

learn_g() {
  _ip=$1; _cls=$2
  _wan=$(wanip)
  _slot=0
  _t=$STATE.new
  printf 'wan %s\nts %s\n' "$_wan" "$(date +%s)" > "$_t"
  for _b in $BLOCKS; do
    _p0=$(bit_pass "$_ip" "$_b" 0 "$_slot")
    _p1=$(bit_pass "$_ip" "$_b" 1 "$_slot")
    _slot=$(( (_slot + 1) % 4 ))
    if [ "$_p0" = 1 ] && [ "$_p1" = 0 ]; then _mc=0
    elif [ "$_p0" = 0 ] && [ "$_p1" = 1 ]; then _mc=1
    else _mc=X; fi
    case "$_mc" in
      X) printf '%s 0 down\n' "$_b" >> "$_t" ;;
      *) printf '%s %s ok\n' "$_b" "$(( _mc ^ _cls ))" >> "$_t" ;;
    esac
  done
  _n=$(awk '$3=="ok"{n++} END{print n+0}' "$_t" 2>/dev/null)
  if [ "${_n:-0}" -lt 4 ]; then
    rm -f "$_t"
    log "learn ip=$_ip class=$_cls ok_blocks=${_n:-0} rejected"
    return 1
  fi
  cat "$_t" > "$STATE"; rm -f "$_t"
  log "learn ip=$_ip class=$_cls ok_blocks=$_n"
  return 0
}

learn_candidates() {
  for _cand in "0:$(ref_ip 0)" "1:$(ref_ip 1)"; do
    _cl=${_cand%%:*}; _ci=${_cand#*:}
    [ -n "$_ci" ] || continue
    if learn_g "$_ci" "$_cl"; then
      add_ip "ytp$_cl" "$_ci"; ipmap_put "$_ci" "$_cl"
      apply_rules "$(wanip)"
      return 0
    fi
  done
  _ip=$(first_unbad_ip)
  [ -n "$_ip" ] || return 1
  nft flush set inet "$TABLE" ytp0 2>/dev/null || true
  nft flush set inet "$TABLE" ytp1 2>/dev/null || true
  : > "$IPMAP"
  log "phase reset: no known-class edge, ipmap cleared"
  if learn_g "$_ip" 0; then
    add_ip ytp0 "$_ip"; ipmap_put "$_ip" 0
    apply_rules "$(wanip)"
    return 0
  fi
  add_ip ytbad "$_ip"
  return 1
}

pick_pair() {
  awk -v n="${1##*.}" '
    $1 ~ /^[0-9]+$/ && $3=="ok" { i++; b[i]=$1; g[i]=$2; c=i }
    END { if (c>0) { k=(n%c)+1; print b[k], g[k] } }' "$STATE" 2>/dev/null
}

classify_ip() {
  _ip=$1
  _pair=$(pick_pair "$_ip")
  [ -n "$_pair" ] || return 1
  set -- $_pair
  _b=$1; _g=$2
  _slot=$(( (${_ip##*.} * 7 + $(date +%s)) % 32 ))
  _d=/tmp/ytcls.$$.$_ip
  rm -f "$_d.0" "$_d.1"
  ( _r=$(bit_pass "$_ip" "$_b" 0 "$_slot" "$CLASSIFY_TIMEOUT"); printf '%s\n' "${_r:-u}" > "$_d.0" ) &
  _p0=$!
  ( _r=$(bit_pass "$_ip" "$_b" 1 "$_slot" "$CLASSIFY_TIMEOUT"); printf '%s\n' "${_r:-u}" > "$_d.1" ) &
  _p1=$!
  _got=; _i=0
  while [ "$_i" -lt 80 ]; do
    for _k in 0 1; do
      if [ -s "$_d.$_k" ] && [ "$(cat "$_d.$_k" 2>/dev/null)" = 1 ]; then
        _got=$_k; break
      fi
    done
    [ -n "$_got" ] && break
    [ -s "$_d.0" ] && [ -s "$_d.1" ] && break
    sleep 0.05
    _i=$((_i + 1))
  done
  if [ -n "$_got" ]; then
    kill "$_p0" "$_p1" 2>/dev/null
    rm -f "$_d.0" "$_d.1"
    echo "$(( _got ^ _g ))"
    return 0
  fi
  wait "$_p0" "$_p1" 2>/dev/null
  _r0=$(cat "$_d.0" 2>/dev/null)
  _r1=$(cat "$_d.1" 2>/dev/null)
  rm -f "$_d.0" "$_d.1"
  if [ "$_r0" = u ] || [ "$_r1" = u ] || [ -z "$_r0" ] || [ -z "$_r1" ]; then
    echo u; return 0
  fi
  echo bad
}

bad_strike() {
  _ip=$1; _f=/root/ytsteer.bad; _now=$(date +%s)
  _age=$(awk -v ip="$_ip" -v now="$_now" '$1==ip && now-$2>=0 && now-$2<600 {print now-$2; exit}' "$_f" 2>/dev/null)
  if [ -n "$_age" ] && [ "$_age" -lt 60 ]; then
    return 1
  fi
  if [ -n "$_age" ]; then
    awk -v ip="$_ip" '$1!=ip' "$_f" > "$_f.t" 2>/dev/null &&
      cat "$_f.t" > "$_f" && rm -f "$_f.t"
    return 0
  fi
  printf '%s %s\n' "$_ip" "$_now" >> "$_f"
  awk -v now="$_now" '$2+0 > now-600' "$_f" > "$_f.t" 2>/dev/null &&
    cat "$_f.t" > "$_f" && rm -f "$_f.t"
  return 1
}

lock_acquire() {
  _lk=/tmp/ytsteer.$1.lock
  if mkdir "$_lk" 2>/dev/null; then return 0; fi
  _mtime=$(date -r "$_lk" +%s 2>/dev/null)
  case "$_mtime" in ''|*[!0-9]*) return 1 ;; esac
  _age=$(( $(date +%s) - _mtime ))
  if [ "$_age" -gt "${2:-30}" ]; then
    rm -rf "$_lk"
    mkdir "$_lk" 2>/dev/null && return 0
  fi
  return 1
}

lock_release() {
  rm -rf "/tmp/ytsteer.$1.lock"
}

discover() {
  lock_acquire disc 30 || { : > "$PENDFLAG"; return 0; }
  _discover "$1"
  lock_release disc
}

_discover() {
  _slot=$1
  [ "$(usable_count)" -ge 1 ] || return 0
  if [ "${SNAP_FRESH:-0}" = 1 ]; then
    SNAP_FRESH=0
  else
    snapshot_load || return 0
  fi
  _seen=$SNAP_yt4
  [ -n "$_seen" ] || return 0
  _k0=$SNAP_ytp0; _k1=$SNAP_ytp1; _kb=$SNAP_ytbad
  _todo=
  for _ip in $_seen; do
    _skip=0
    for _x in $_k0 $_k1 $_kb; do
      [ "$_x" = "$_ip" ] && { _skip=1; break; }
    done
    [ "$_skip" = 1 ] && continue
    _c=$(ipmap_class "$_ip")
    if [ -n "$_c" ]; then
      add_ip "ytp$_c" "$_ip"
      log "restore ip=$_ip class=$_c"
      continue
    fi
    _todo="$_todo $_ip"
  done
  [ -n "$_todo" ] || { PENDING=0; return 0; }
  _total=0
  for _x in $_todo; do _total=$((_total + 1)); done
  PENDING=0
  [ "$_total" -gt "$MAXIP" ] && { PENDING=1; : > "$PENDFLAG"; }
  _d=/tmp/ytsteer.disc.$$
  rm -rf "$_d"
  mkdir -p "$_d" 2>/dev/null || return 0
  _pids=; _i=0
  for _ip in $_todo; do
    [ "$_i" -ge "$MAXIP" ] && break
    _i=$((_i + 1))
    ( _t0=$(cut -d" " -f1 /proc/uptime); _c=$(classify_ip "$_ip"); _t1=$(cut -d" " -f1 /proc/uptime)
      _c=${_c:-bad}
      _t=$(awk -v s="$_t0" -v e="$_t1" 'BEGIN{printf "%.2f", e-s}')
      printf '%s %s %s\n' "$_ip" "$_c" "$_t" > "$_d/$_i" ) &
    _pids="$_pids $!"
  done
  for _p in $_pids; do wait "$_p" 2>/dev/null; done
  for _f in "$_d"/*; do
    [ -f "$_f" ] || continue
    _ip=; _c=; _t=
    read -r _ip _c _t < "$_f"
    case "$_c" in
      u) PENDING=1; : > "$PENDFLAG"; log "classify ip=$_ip unavailable t=$_t" ;;
      ""|bad)
        if bad_strike "$_ip"; then
          add_ip ytbad "$_ip"; ipmap_drop "$_ip"; log "classify ip=$_ip failed t=$_t"
        else
          PENDING=1; : > "$PENDFLAG"; log "classify ip=$_ip failed (retry) t=$_t"
        fi
        ;;
      *) add_ip "ytp$_c" "$_ip"; ipmap_append "$_ip" "$_c"; log "classify ip=$_ip class=$_c t=$_t" ;;
    esac
  done
  rm -rf "$_d"
}

refresh() {
  _slot=${1:-0}
  _wan=$(wanip)
  if [ -z "$_wan" ]; then
    table_delete
    log "refresh: no wan, table removed"
    return
  fi
  _need_apply=0
  nft list table inet "$TABLE" >/dev/null 2>&1 || _need_apply=1
  ensure_table
  nft list chain inet "$TABLE" pre 2>/dev/null | grep -q 'numgen' || _need_apply=1
  _sw=$(state_wan)
  _changed=0; _total=0; _down=0
  if [ -n "$_sw" ] && [ "$_sw" != "$_wan" ]; then
    set_state_wan "$_wan"
    _changed=1
    log "refresh: wan changed $_sw -> $_wan"
  fi
  _r0=$(ref_ip 0)
  _r1=$(ref_ip 1)
  [ -n "$_r0" ] || _r0=$(set_ips ytp0 | awk 'NR==1')
  [ -n "$_r1" ] || _r1=$(set_ips ytp1 | awk 'NR==1')
  [ -f "$STATE" ] || return 0
  _a0=1; _a1=1
  for _b in $BLOCKS; do
    _g=$(state_g "$_b")
    [ -n "$_g" ] || continue
    _total=$((_total + 1))
    _ev0=skip; _ev1=skip; _u0=0; _u1=0
    if [ -n "$_r0" ] && [ "$_a0" = 1 ]; then
      _x=$(bit_pass "$_r0" "$_b" "$_g" "$_slot")
      case "$_x" in
        1) _ev0=same ;;
        u) _u0=1; _ev0=none ;;
        *)
          _x=$(bit_pass "$_r0" "$_b" "$((1-_g))" "$_slot")
          case "$_x" in
            1) _ev0=flip ;;
            u) _u0=1; _ev0=none ;;
            *) _ev0=none ;;
          esac
          ;;
      esac
    fi
    if [ -n "$_r1" ] && [ "$_a1" = 1 ]; then
      _x=$(bit_pass "$_r1" "$_b" "$((1-_g))" "$_slot")
      case "$_x" in
        1) _ev1=same ;;
        u) _u1=1; _ev1=none ;;
        *)
          _x=$(bit_pass "$_r1" "$_b" "$_g" "$_slot")
          case "$_x" in
            1) _ev1=flip ;;
            u) _u1=1; _ev1=none ;;
            *) _ev1=none ;;
          esac
          ;;
      esac
    fi
    case "$_ev0:$_ev1" in
      flip:flip)
        _g=$((1 - _g)); state_set "$_b" "$_g" ok; _changed=1
        log "block=$_b flip g=$_g (both refs)"
        ;;
      flip:same)
        log "reclass ref=$_r0 0->1"
        nft delete element inet "$TABLE" ytp0 "{ $_r0 }" 2>/dev/null || true
        add_ip ytp1 "$_r0"; ipmap_put "$_r0" 1; _a0=0
        ;;
      same:flip)
        log "reclass ref=$_r1 1->0"
        nft delete element inet "$TABLE" ytp1 "{ $_r1 }" 2>/dev/null || true
        add_ip ytp0 "$_r1"; ipmap_put "$_r1" 0; _a1=0
        ;;
      flip:skip|flip:none)
        _g=$((1 - _g)); state_set "$_b" "$_g" ok; _changed=1
        log "block=$_b flip g=$_g (single ref)"
        ;;
      none:none)
        if [ "$_u0" = 1 ] || [ "$_u1" = 1 ]; then
          log "block=$_b probe unavailable"
        else
          if [ "$(state_status "$_b")" = ok ]; then
            log "block=$_b down"
            _changed=1
          fi
          state_set "$_b" "$_g" down; _down=$((_down + 1))
        fi
        ;;
      *:same|same:*)
        [ "$(state_status "$_b")" != ok ] && { state_set "$_b" "$_g" ok; _changed=1; log "block=$_b up"; }
        ;;
    esac
  done
  if [ "$_total" -gt 0 ] && [ "$_down" -eq "$_total" ]; then
    _ip=$(first_unbad_ip)
    if [ -n "$_ip" ] && [ "$_ip" != "$_r0" ] && [ "$_ip" != "$_r1" ]; then
      _c=$(classify_ip "$_ip")
      case "$_c" in
        0|1)
          add_ip "ytp$_c" "$_ip"; ipmap_put "$_ip" "$_c"
          log "refs dead, new ref=$_ip class=$_c"
          return
          ;;
      esac
    fi
    table_delete
    log "WATCHDOG all blocks down, table removed"
    return
  fi
  _n=$(usable_count)
  if [ "$_n" -lt 1 ]; then
    table_delete
    log "WATCHDOG no usable blocks, table removed"
    return
  fi
  if [ "$_changed" = 1 ] || [ "$_need_apply" = 1 ]; then
    apply_rules "$_wan"
  fi
  log "refresh ok=$_n down=$_down changed=$_changed"
}

bg_refresh() {
  _rp=/tmp/ytsteer.$$.refresh.pid
  if [ -f "$_rp" ]; then
    _op=$(cat "$_rp" 2>/dev/null)
    if [ -n "$_op" ] && kill -0 "$_op" 2>/dev/null; then
      return 0
    fi
    rm -f "$_rp"
  fi
  ( refresh "${1:-0}"; ipmap_prune; frontend_check; rm -f "$_rp" ) &
  echo $! > "$_rp"
}

dnsmasq_on() {
  _l1='nftset=/googlevideo.com/4#inet#ytsteer#yt4'
  _l2='nftset=/youtube.com/youtubei.googleapis.com/ytimg.com/ggpht.com/youtu.be/4#inet#ytsteer#ytui'
  _need=0
  for _l in "$_l1" "$_l2"; do
    awk -v l="$_l" '$0==l{f=1} END{exit !f}' /etc/dnsmasq.conf 2>/dev/null || _need=1
  done
  [ "$_need" = 1 ] || return 0
  cp /etc/dnsmasq.conf "/etc/dnsmasq.conf.ytsteer.bak" 2>/dev/null || true
  for _l in "$_l1" "$_l2"; do
    awk -v l="$_l" '$0==l{f=1} END{exit !f}' /etc/dnsmasq.conf 2>/dev/null ||
      printf '%s\n' "$_l" >> /etc/dnsmasq.conf
  done
  /etc/init.d/dnsmasq restart
  log "dnsmasq nftset enabled"
}

dnsmasq_off() {
  awk -v b="$FRONTEND_BEGIN" -v e="$FRONTEND_END" '
    $0 == b { skip=1; next }
    skip { if ($0 == e) skip=0; next }
    /inet#ytsteer#yt(4|ui)/ { next }
    /^address=\/(youtube[.]com|youtubei[.]googleapis[.]com|youtube[.]googleapis[.]com|youtubeembeddedplayer[.]googleapis[.]com|jnn-pa[.]googleapis[.]com)\// { next }
    /^conf-file=.*ytsteer-frontend[.]conf$/ { next }
    { print }
  ' /etc/dnsmasq.conf > /tmp/dnsmasq.conf.yt.tmp &&
    cat /tmp/dnsmasq.conf.yt.tmp > /etc/dnsmasq.conf
  rm -f /tmp/dnsmasq.conf.yt.tmp "$FRONTEND_LEGACY_CONF"
  /etc/init.d/dnsmasq restart
  log "dnsmasq nftset disabled"
}

seed() {
  _h=$1
  [ -n "$_h" ] || return 0
  nslookup "$_h" 127.0.0.1 >/dev/null 2>&1 || true
}

watch_events() {
  _fifo=/tmp/ytsteer.$$.fifo
  _mpf=/tmp/ytsteer.$$.mon.pid
  rm -f "$_fifo" "$_mpf"
  mkfifo "$_fifo" 2>/dev/null || return 0
  while :; do
    nft monitor 2>/dev/null > "$_fifo" &
    _mp=$!
    printf '%s\n' "$_mp" > "$_mpf"
    while IFS= read -r _l; do
      case "$_l" in
        "add element inet $TABLE yt4 "*) discover 0 ;;
      esac
    done < "$_fifo"
    kill "$_mp" 2>/dev/null
    rm -f "$_mpf"
    sleep 2
  done
}

daemon() {
  ensure_table
  log "daemon start"
  frontend_check
  _cleanup() {
    kill "$_watch" 2>/dev/null
    _mp=$(cat /tmp/ytsteer.$$.mon.pid 2>/dev/null)
    [ -n "$_mp" ] && kill "$_mp" 2>/dev/null
    _rp=$(cat /tmp/ytsteer.$$.refresh.pid 2>/dev/null)
    [ -n "$_rp" ] && kill "$_rp" 2>/dev/null
    lock_release disc
    lock_release front
    rm -f /tmp/ytsteer.$$.fifo /tmp/ytsteer.$$.mon.pid /tmp/ytsteer.$$.refresh.pid "$PENDFLAG"
    exit 0
  }
  trap _cleanup TERM INT EXIT
  watch_events &
  _watch=$!
  _wan=$(wanip)
  if [ -n "$_wan" ] && [ "$(usable_count)" -ge 1 ]; then
    restore_ipmap
    apply_rules "$_wan" && log "state loaded, no learn"
    refresh 0
  fi
  _tick=0
  while :; do
    _wan=$(wanip)
    if [ -z "$_wan" ]; then
      table_delete
      sleep "$LOOP_SECS"
      continue
    fi
    _n=$(usable_count)
    if [ "$_n" -lt 1 ] && [ "$(state_blocks)" -eq 0 ]; then
      learn_candidates
    fi
    if [ -f "$PENDFLAG" ]; then
      rm -f "$PENDFLAG"
      sleep 0.3
    elif [ "${PENDING:-0}" = 1 ]; then
      sleep 0.3
    else
      sleep "$LOOP_SECS"
    fi
    _wan=$(wanip)
    if [ -z "$_wan" ]; then
      table_delete
      continue
    fi
    _tick=$((_tick + 1))
    if [ $((_tick % REFRESH_TICKS)) -eq 0 ]; then
      bg_refresh $(( (_tick / REFRESH_TICKS) % 4 ))
    fi
    if snapshot_load; then
      SNAP_FRESH=1
    else
      ensure_table
      log "table recreated"
      restore_ipmap
      _w=$(wanip)
      [ -n "$_w" ] && [ "$(usable_count)" -ge 1 ] && apply_rules "$_w"
      if snapshot_load; then SNAP_FRESH=1; else SNAP_FRESH=0; fi
    fi
    discover "$_tick"
    SNAP_FRESH=0
  done
}

cmd_status() {
  nft list table inet "$TABLE" 2>&1 || true
  echo "--- sets"
  for s in yt4 ytui ytp0 ytp1 ytbad ytui_pin; do
    echo "$s: $(set_ips "$s" | wc -l)"
  done
  echo "--- frontend"
  frontend_current
  echo "--- state"
  cat "$STATE" 2>/dev/null
  echo "--- log"
  tail -n 20 "$LOG" 2>/dev/null
}

install_self() {
  if [ "$0" = "$SELF" ]; then
    chmod 755 "$SELF" || return 1
    return 0
  fi
  cp "$0" "$SELF.tmp" || return 1
  chmod 755 "$SELF.tmp" || return 1
  mv -f "$SELF.tmp" "$SELF" || return 1
}

install_init() {
  cat > "$INIT" <<'EOF'
#!/bin/sh /etc/rc.common

START=99
STOP=10
USE_PROCD=1

start_service() {
	procd_open_instance ytsteer
	procd_set_param command /usr/bin/ytsteer daemon
	procd_set_param respawn 3600 10 0
	procd_set_param stdout 1
	procd_set_param stderr 1
	procd_close_instance
	procd_open_instance dnsdelay
	procd_set_param command /usr/bin/nfqws2 \
		--qnum=301 --filter-udp=* --payload=dns_response \
		--lua-init=@/etc/nfqws2/lua/zapret-lib.lua \
		--lua-init=@/etc/nfqws2/lua/zapret-antidpi.lua \
		--lua-init=@/etc/nfqws2/lua/zapret-auto.lua \
		--lua-desync=condition:iff=cond_payload_str:pattern=googlevideo \
		--lua-desync=send:delay=400 --lua-desync=drop \
		--user=nobody --chdir=/tmp
	procd_set_param respawn 3600 10 0
	procd_close_instance
}

stop_service() {
	/usr/bin/ytsteer table-delete
}
EOF
  chmod 755 "$INIT" || return 1
}

cmd_install() {
  _host=${1:-}
  install_self || { echo "install failed: cannot install $SELF" >&2; exit 1; }
  install_init || { echo "install failed: cannot write $INIT" >&2; exit 1; }
  ensure_table
  dnsmasq_on
  seed "$_host"
  "$INIT" enable
  "$INIT" restart
  rm -f /root/ytsteer.sh
  log "install host=${_host:-none}"
  echo "installed"
}

cmd_remove() {
  "$INIT" stop 2>/dev/null || true
  "$INIT" disable 2>/dev/null || true
  table_delete
  dnsmasq_off
  log "removed (service disabled, table deleted, dnsmasq line removed)"
  echo "removed"
}

cmd_uninstall() {
  cmd_remove
  rm -f "$SELF" "$INIT" /root/ytsteer.sh "$STATE" "$IPMAP" "$FRONTEND_STATE" "$FRONTEND_FAILS" "$FRONTEND_LEGACY_CONF"
  log "uninstalled"
  echo "uninstalled"
}

cmd_refresh() {
  refresh
  frontend_check
  cmd_status >/dev/null 2>&1 || true
}

cmd_frontend() {
  ensure_table
  frontend_check
}

case "${1:-}" in
  daemon) daemon ;;
  install) shift; cmd_install "${1:-}" ;;
  remove) cmd_remove ;;
  uninstall) cmd_uninstall ;;
  refresh) cmd_refresh ;;
  frontend) cmd_frontend ;;
  status) cmd_status ;;
  table-delete) table_delete ;;
  *) echo "usage: $0 install [host]|remove|uninstall|status|refresh|frontend|table-delete|daemon" >&2; exit 2 ;;
esac
