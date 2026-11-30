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
    rules_count++; next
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
    if (source_count!=1 || rules_count!=1 || start_count!=1) {
        print "Unsupported sing-box driver; no changes installed" > "/dev/stderr"; exit 65
    }
}
