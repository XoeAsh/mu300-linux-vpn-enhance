# Match rules to the TUN inbound that the stock driver creates for complete JSON profiles.
$0 == "| with_entries(select(.key | mu_in($keep)))" {
    print "| [.inbounds | arrays | .[] | objects | select(.type == \"tun\")] as $source_tuns"
    print "| (if ($source_tuns | length) == 1 then $source_tuns[0].tag"
    print "   elif .inbounds == null or .inbounds == [] then \"tun\" else null end) as $source_tun"
    source_count++
}
$0 == "    | .route = (.route // {})" {
    print
    print "    | .inbounds[0].tag as $runtime_tun"
    print "    | if ($source_tun | type) == \"string\" and $source_tun != \"\" and $source_tun != $runtime_tun"
    print "         and all($eps[] | objects; .tag != $source_tun)"
    print "      then ((.dns, .route) | objects | .rules | arrays | .. | objects | select(has(\"inbound\")) | .inbound) |="
    print "           (if type == \"array\" then map(if . == $source_tun then $runtime_tun else . end)"
    print "            elif . == $source_tun then $runtime_tun else . end)"
    print "      else . end"
    print "    | if $cache_profile != \"\" and any(.dns.servers[]?; .type == \"fakeip\")"
    print "      then .experimental.cache_file = {\"enabled\": true, \"store_fakeip\": true,"
    print "               \"path\": (\"/root/.mu300-linux-vpn-enhance/sing-box-fakeip-\" + $cache_profile + \".db\")}"
    print "      else . end"
    rules_count++; next
}

# Keep mappings across service restarts, outside the transient /run directory.
$0 == "        --arg names \"$SING_BOX_JSON_NAMES\"" {
    print $0 " --arg cache_profile \"${2:-}\""
    cache_arg_count++; next
}
$0 == "    singbox_json_rebuild \"$RUN/config.json\" || exit 1" {
    print "    _cache_profile="
    print "    if [ -z \"${SB_ASK:-}\" ] && valid_id \"${ACTIVE:-}\"; then _cache_profile=$ACTIVE; fi"
    print "    singbox_json_rebuild \"$RUN/config.json\" \"$_cache_profile\" || exit 1"
    cache_runtime_count++; next
}

# Enable node selection only at runtime, after stock config generation and validation.
$0 == "drv_start() { exec \"$BIN\" run -c \"$RUN/config.json\" --disable-color; }" {
    print "drv_start() {"
    print "    if singbox_raw && [ -n \"${ACTIVE:-}\" ] &&"
    print "       /usr/libexec/mu300-mihomo-selector prepare-sing-box \"$RUN\" \"$ACTIVE\" \"$$\" \"$BIN\"; then"
    print "        exec \"$BIN\" run -c \"$RUN/sing-box-controlled.json\" --disable-color"
    print "    fi"
    print "    exec \"$BIN\" run -c \"$RUN/config.json\" --disable-color"
    print "}"
    start_count++; next
}
{ print }
END {
    if (source_count!=1 || rules_count!=1 || start_count!=1 || cache_arg_count!=1 || cache_runtime_count!=1) {
        print "Unsupported sing-box driver; no changes installed" > "/dev/stderr"; exit 65
    }
}
