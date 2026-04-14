#!/bin/bash
# Unit tests for coredns_config_cut_plugin_block and coredns_config_plugin_block_insert_option

set -E

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
source "$mydir/logging.sh"
source "$mydir/misc.sh"

setup_stacktrace_trap

PASS=0 FAIL=0

assert_eq()
{
    local label=$1 expected=$2 actual=$3
    if [[ "$expected" == "$actual" ]]; then
        log_info "PASS: $label"
        ((++PASS))
    else
        log_error "FAIL: $label"
        log_error "  Expected:"
        echo "$expected" | sed 's/^/    /'
        log_error "  Actual:"
        echo "$actual" | sed 's/^/    /'
        ((++FAIL))
    fi
}

assert_rc()
{
    local label=$1 expected_rc=$2; shift 2
    local rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" == "$expected_rc" ]]; then
        log_info "PASS: $label (rc=$rc)"
        ((PASS++))
    else
        log_error "FAIL: $label (expected rc=$expected_rc, got rc=$rc)"
        ((FAIL++))
    fi
}

# ============================================================
log_notify "Testing coredns_config_cut_plugin_block"
# ============================================================

# --- Test 1: Cut a braced block ---
cf1='.:53 {
    errors
    health
    kubernetes cluster.local in-addr.arpa ip6.arpa {
        pods insecure
        fallthrough in-addr.arpa ip6.arpa
    }
    forward . /etc/resolv.conf {
        max_concurrent 1000
    }
    cache 30
    loop
}'
blk1=""
coredns_config_cut_plugin_block forward cf1 blk1

assert_eq "cut braced block: text has placeholder" "true" \
    "$(grep -q 'CONTENT DELETED BY VITRUM: forward' <<<"$cf1" && echo true || echo false)"
assert_eq "cut braced block: text has no forward" "false" \
    "$(grep -q '^\s*forward' <<<"$cf1" && echo true || echo false)"
assert_eq "cut braced block: block extracted" \
    '    forward . /etc/resolv.conf {
        max_concurrent 1000
    }' \
    "$blk1"

# --- Test 2: Cut a non-braced (single-line) block ---
cf2='.:53 {
    errors
    health
    forward . /etc/resolv.conf
    cache 30
}'
blk2=""
coredns_config_cut_plugin_block forward cf2 blk2

assert_eq "cut single-line: text has placeholder" "true" \
    "$(grep -q 'CONTENT DELETED BY VITRUM: forward' <<<"$cf2" && echo true || echo false)"
assert_eq "cut single-line: block gets braces" \
    '    forward . /etc/resolv.conf {
}' \
    "$blk2"

# --- Test 3: Cut non-existent plugin ---
cf3='.:53 {
    errors
    cache 30
}'
blk3=""
coredns_config_cut_plugin_block forward cf3 blk3

assert_eq "cut missing plugin: text unchanged" "true" \
    "$(grep -q 'cache 30' <<<"$cf3" && echo true || echo false)"
assert_eq "cut missing plugin: block empty" "" "$blk3"

# --- Test 4: Cut kubernetes block (multi-line with nested options) ---
cf4='.:53 {
    kubernetes cluster.local in-addr.arpa ip6.arpa {
        pods insecure
        fallthrough in-addr.arpa ip6.arpa
    }
    forward . /etc/resolv.conf
    cache 30
}'
blk4=""
coredns_config_cut_plugin_block kubernetes cf4 blk4

assert_eq "cut kubernetes: text has placeholder" "true" \
    "$(grep -q 'CONTENT DELETED BY VITRUM: kubernetes' <<<"$cf4" && echo true || echo false)"
assert_eq "cut kubernetes: forward still present" "true" \
    "$(grep -q 'forward' <<<"$cf4" && echo true || echo false)"
assert_eq "cut kubernetes: block has pods insecure" "true" \
    "$(grep -q 'pods insecure' <<<"$blk4" && echo true || echo false)"

# --- Test 5: Invalid plugin name ---
cf5='.:53 { forward . 8.8.8.8 }'
blk5=""
assert_rc "cut invalid plugin name returns error" 1 \
    coredns_config_cut_plugin_block "invalid name!" cf5 blk5

# ============================================================
log_notify "Testing coredns_config_plugin_block_insert_option"
# ============================================================

# --- Test 6: Insert option into block ---
blk6='    forward . /etc/resolv.conf {
        max_concurrent 1000
    }'
coredns_config_plugin_block_insert_option blk6 failover SERVFAIL

assert_eq "insert option: failover added" "true" \
    "$(grep -q 'failover SERVFAIL' <<<"$blk6" && echo true || echo false)"
assert_eq "insert option: marked ADDED BY VITRUM" "true" \
    "$(grep -q 'ADDED BY VITRUM' <<<"$blk6" && echo true || echo false)"
assert_eq "insert option: max_concurrent still present" "true" \
    "$(grep -q 'max_concurrent 1000' <<<"$blk6" && echo true || echo false)"

# --- Test 7: Insert second option ---
coredns_config_plugin_block_insert_option blk6 policy sequential

assert_eq "insert second option: policy added" "true" \
    "$(grep -q 'policy sequential' <<<"$blk6" && echo true || echo false)"
assert_eq "insert second option: failover still present" "true" \
    "$(grep -q 'failover SERVFAIL' <<<"$blk6" && echo true || echo false)"

# --- Test 8: Insert duplicate option (same args) — no-op ---
blk6_before="$blk6"
coredns_config_plugin_block_insert_option blk6 policy sequential
assert_eq "insert duplicate: block unchanged" "$blk6_before" "$blk6"

# --- Test 9: Insert option with conflicting args — error ---
blk9='    forward . /etc/resolv.conf {
        policy random
    }'
assert_rc "insert conflicting option returns error" 1 \
    coredns_config_plugin_block_insert_option blk9 policy sequential

# --- Test 10: Insert into empty block ---
blk10='    forward . 10.0.0.1 {
    }'
coredns_config_plugin_block_insert_option blk10 failover SERVFAIL

assert_eq "insert into empty block: option added" "true" \
    "$(grep -q 'failover SERVFAIL' <<<"$blk10" && echo true || echo false)"

# ============================================================
log_notify "Integration: cut + modify + paste"
# ============================================================

# --- Test 11: Full round-trip — add VITRUM_SERVER to existing forward ---
VITRUM_SERVER="10.115.3.13"
cf11='.:53 {
    errors
    health
    kubernetes cluster.local in-addr.arpa ip6.arpa {
        pods insecure
        fallthrough in-addr.arpa ip6.arpa
    }
    forward . /etc/resolv.conf {
        max_concurrent 1000
    }
    cache 30
    loop
}'

fwd11=""
coredns_config_cut_plugin_block forward cf11 fwd11

# Prepend VITRUM_SERVER to forward line
fwd11=$(sed "s|\(forward \. \)|\1$VITRUM_SERVER |" <<<"$fwd11")
coredns_config_plugin_block_insert_option fwd11 failover SERVFAIL
coredns_config_plugin_block_insert_option fwd11 policy sequential

# Re-insert via paste
coredns_config_paste_plugin_block cf11 "$fwd11"

assert_eq "round-trip: has VITRUM_SERVER" "true" \
    "$(grep -q "forward.*$VITRUM_SERVER" <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: has /etc/resolv.conf" "true" \
    "$(grep -q '/etc/resolv.conf' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: has failover SERVFAIL" "true" \
    "$(grep -q 'failover SERVFAIL' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: has policy sequential" "true" \
    "$(grep -q 'policy sequential' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: has max_concurrent" "true" \
    "$(grep -q 'max_concurrent 1000' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: kubernetes still present" "true" \
    "$(grep -q 'kubernetes cluster.local' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: cache still present" "true" \
    "$(grep -q 'cache 30' <<<"$cf11" && echo true || echo false)"
assert_eq "round-trip: no placeholder left" "false" \
    "$(grep -q 'CONTENT DELETED' <<<"$cf11" && echo true || echo false)"

# --- Test 12: Paste with empty block removes placeholder ---
cf12='.:53 {
    errors
    forward . /etc/resolv.conf
    cache 30
}'
blk12=""
coredns_config_cut_plugin_block forward cf12 blk12
coredns_config_paste_plugin_block cf12 ""

assert_eq "paste empty: no placeholder" "false" \
    "$(grep -q 'CONTENT DELETED' <<<"$cf12" && echo true || echo false)"
assert_eq "paste empty: no forward" "false" \
    "$(grep -q 'forward' <<<"$cf12" && echo true || echo false)"

# --- Test 13: Paste without placeholder appends before closing brace ---
cf13='.:53 {
    errors
    cache 30
}'
new_fwd13="    forward . 10.0.0.1 {
    }"
coredns_config_paste_plugin_block cf13 "$new_fwd13"

assert_eq "paste append: has forward" "true" \
    "$(grep -q 'forward . 10.0.0.1' <<<"$cf13" && echo true || echo false)"
assert_eq "paste append: errors still present" "true" \
    "$(grep -q 'errors' <<<"$cf13" && echo true || echo false)"

# --- Test 14: Segregate round-trip using paste ---
cf14='.:53 {
    errors
    kubernetes cluster.local {
        pods insecure
    }
    forward . /etc/resolv.conf {
        max_concurrent 1000
    }
    cache 30
}'
# Integrate
fwd14=""
coredns_config_cut_plugin_block forward cf14 fwd14
fwd14=$(sed -r "s|(forward +[^ ]+ +)(.*)$|\1$VITRUM_SERVER \2 # ADDED BY VITRUM: $VITRUM_SERVER|" <<<"$fwd14")
coredns_config_plugin_block_insert_option fwd14 failover SERVFAIL
coredns_config_plugin_block_insert_option fwd14 policy sequential
coredns_config_paste_plugin_block cf14 "$fwd14"

# Segregate
seg14="$cf14"
fwd14_seg=""
coredns_config_cut_plugin_block forward seg14 fwd14_seg
vitrum_ip=$(head -1 <<<"$fwd14_seg" | grep -oP '# ADDED BY VITRUM: \K\S+' || true)
fwd14_seg=$(sed -r "1s| *$vitrum_ip||; 1s| *# ADDED BY VITRUM.*||" <<<"$fwd14_seg")
fwd14_seg=$(grep -v '# ADDED BY VITRUM' <<<"$fwd14_seg")
coredns_config_paste_plugin_block seg14 "$fwd14_seg"

assert_eq "segregate round-trip: no VITRUM_SERVER" "false" \
    "$(grep -q "$VITRUM_SERVER" <<<"$seg14" && echo true || echo false)"
assert_eq "segregate round-trip: forward has /etc/resolv.conf" "true" \
    "$(grep -q 'forward . /etc/resolv.conf' <<<"$seg14" && echo true || echo false)"
assert_eq "segregate round-trip: max_concurrent preserved" "true" \
    "$(grep -q 'max_concurrent 1000' <<<"$seg14" && echo true || echo false)"
assert_eq "segregate round-trip: no ADDED BY VITRUM" "false" \
    "$(grep -q 'ADDED BY VITRUM' <<<"$seg14" && echo true || echo false)"

# ============================================================
# Summary
# ============================================================
echo ""
log_notify "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] || exit 1
