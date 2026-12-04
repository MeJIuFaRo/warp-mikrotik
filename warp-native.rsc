# MikroTik RouterOS 7.25+. Import with: /import file-name=warp-native.rsc
# Enrolls one free consumer WARP device with Cloudflare's terms. Uses RouterOS fetch.
# Requires WAN HTTPS, DNS, a correct clock, trusted public CAs and outbound WireGuard UDP.
# wg-warp and its encrypted UDP socket use main. WARP defaults use the ordinary FIB to-warp.
# WARP uses IPv4 only: 172.16.0.2/30 and a default via 172.16.0.1 in to-warp.
# No LAN, NAT, DNS, firewall or main default routes are configured.
# Test from this router: /tool fetch url="https://1.1.1.1/cdn-cgi/trace" src-address=<WARP IPv4> check-certificate=yes output=user
# The account JSON is a secret. The WireGuard private key stays in the interface.
# If an enrollment response was lost, inspect the pending interface before retrying.
{
    :local wgName "wg-warp"
    :local legacyVrf "vrf-warp"
    :local tableName "to-warp"
    :local listenPort 52870
    :local tag "warp-native"
    :local pendingTag ($tag . " pending registration")
    :local fibTag ($tag . " FIB " . $tableName)
    :local api "https://api.cloudflareclient.com/v0a5641/reg"
    :local apiVersionHeader "CF-Client-Version: a-6.38.9-5641"
    :local accountFile ($wgName . "-account.json")
    :if ([:len [/file find where name="flash"]] > 0) do={
        :set accountFile ("flash/" . $accountFile)
    }

    :local wi [/interface wireguard find where name=$wgName]
    :local vi [/ip vrf find where name=$legacyVrf]
    :local fi [/routing table find where name=$tableName]
    :local af [/file find where name=$accountFile]
    :if (($tableName = "main") || ($legacyVrf = "main") || ($tableName = $legacyVrf) || ($wgName = $tableName) || ($wgName = $legacyVrf)) do={ :error "WARP: invalid interface or table names" }
    :if (([:len [/ip vrf find where name=$tableName]] > 0) || ([:len [/interface find where name=$tableName]] > 0)) do={ :error "WARP: target table name is used by a VRF or interface" }
    :local owner ""
    :if ([:len $wi] > 0) do={ :set owner [/interface wireguard get $wi comment] }
    :if ([:len $fi] > 0) do={
        :if (($owner != $fibTag) || ([/routing table get $fi dynamic]) || ([/routing table get $fi disabled]) || (![/routing table get $fi fib])) do={ :error "WARP: target table is not the owned, enabled FIB" }
    }
    :if ([:len $vi] > 0) do={
        :if (([/ip vrf get $vi comment] != $tag) || ([:tostr [/ip vrf get $vi interfaces]] != $wgName)) do={
            :error "WARP: legacy VRF exists with another owner or other interfaces"
        }
    } else={
        :if (([:len [/routing table find where name=$legacyVrf]] > 0) || ([:len [/interface find where name=$legacyVrf]] > 0)) do={
            :error "WARP: legacy VRF name is still in use; retry after it disappears"
        }
    }

    # The IPv4 subnet is fixed, so conflicts can be checked before enrollment.
    :local addr4 172.16.0.2
    :local source4 ($addr4 . "/32")
    :local a4 ($addr4 . "/30")
    :local subnet4 "172.16.0.0/30"
    :local network4 172.16.0.0
    :local gateway4 "172.16.0.1"
    # Protect the new /30 before changing the interface.
    :local overlaps do={
        :local prefix [:tostr $2]
        :local slash [:find $prefix "/"]
        :local bits [:tonum [:pick $prefix ($slash + 1) [:len $prefix]]]
        :if ($bits > 30) do={ :set bits 30 }
        :if ($bits = 0) do={ :return true }
        :local host [:pick $prefix 0 $slash]
        :local shift (32 - $bits)
        :return (($1 >> $shift) = ([:toip $host] >> $shift))
    }
    :foreach a in=[/ip address find where interface!=$wgName] do={
        :local prefix [:tostr [/ip address get $a address]]
        :local mask [:pick $prefix [:find $prefix "/"] [:len $prefix]]
        :local otherNetwork ([:tostr [/ip address get $a network]] . $mask)
        :if ([$overlaps $addr4 $prefix] || [$overlaps $addr4 $otherNetwork]) do={ :error "WARP: 172.16.0.0/30 overlaps another interface network" }
    }
    :local tunnelGateway ($wgName . "@main")
    # An equal or more-specific route inside this /30 would conflict in main.
    :foreach prefix in={$subnet4;"172.16.0.0/31";"172.16.0.2/31";"172.16.0.0/32";"172.16.0.1/32";$source4;"172.16.0.3/32"} do={
        :foreach r in=[/ip route find where routing-table=main and dst-address=$prefix] do={
            :local gw [:tostr [/ip route get $r gateway]]
            :if ((![/ip route get $r connect]) || (($gw != $wgName) && ($gw != $tunnelGateway)) || (($prefix != $subnet4) && ($prefix != $source4))) do={ :error "WARP: conflicting IPv4 route within 172.16.0.0/30 in main" }
        }
    }

    :if ([:len $wi] = 0) do={
        :if (([:len $af] > 0) || ([:len $vi] > 0) || ([:len [/interface find where name=$wgName]] > 0)) do={
            :error "WARP: account, VRF or interface exists without its original WireGuard key"
        }
        :while ([:len [/interface wireguard find where listen-port=$listenPort]] > 0) do={
            :set listenPort ($listenPort + 1)
            :if ($listenPort > 65535) do={ :error "WARP: no free WireGuard listen port in range" }
        }
        :local pad do={ :if ($1 < 10) do={ :return ("0" . $1) }; :return [:tostr $1] }
        :local offset [/system clock get gmt-offset]
        :if ($offset > 2147483647) do={ :set offset ($offset - 4294967296) }
        :local sign "+"
        :if ($offset < 0) do={ :set sign "-"; :set offset (0 - $offset) }
        :local zone ($sign . [$pad ($offset / 3600)] . ":" . [$pad (($offset % 3600) / 60)])
        :local stamp ([/system clock get date] . "T" . [/system clock get time] . $zone)
        /interface wireguard add name=$wgName listen-port=$listenPort mtu=1280 vrf=main disabled=yes comment=$pendingTag
        :set wi [/interface wireguard find where name=$wgName]
        :local pub [/interface wireguard get $wi public-key]
        :local form {"key"=$pub;"key_type"="curve25519";"tunnel_type"="wireguard";"tos"=$stamp;"locale"="en_US";"model"="MikroTik RouterOS";"os_version"=([/system resource get version]);"fcm_token"="";"install_id"="";"serial_number"=""}
        :local reply
        :onerror err in={
            :set reply [/tool fetch url=$api http-method=post ip-type=ipv4 check-certificate=yes http-max-redirect-count=0 http-header-field=("Content-Type: application/json," . $apiVersionHeader) http-data=[:serialize to=json value=$form options=json.no-string-conversion] output=user as-value duration=30s]
        } do={ :error ("WARP: registration POST failed; key retained, no automatic second POST. " . $err) }
        :local device [:deserialize from=json value=($reply->"data") options=json.no-string-conversion]
        :local id ($device->"id")
        :local token ($device->"token")
        :if (([:len $id] = 0) || ([:len $token] = 0)) do={ :error "WARP: registration reply missing id/token; key retained" }
        :local account {"device_id"=$id;"access_token"=$token;"public_key"=$pub}
        /file add name=$accountFile type=file contents=[:serialize to=json value=$account options=json.no-string-conversion]
        :set af [/file find where name=$accountFile]
        :put "WARP: registered new device"
    } else={
        :if (($owner != $tag) && ($owner != $pendingTag) && ($owner != $fibTag)) do={ :error "WARP: WireGuard interface belongs to another configuration" }
        :if ([:len $af] = 0) do={ :error "WARP: existing key has no account file; inspect registration before retrying" }
        :put "WARP: reusing saved registration"
    }

    :local saved [:deserialize from=json value=[/file get $af contents] options=json.no-string-conversion]
    :local pub [/interface wireguard get $wi public-key]
    :local id ($saved->"device_id")
    :local token ($saved->"access_token")
    :if (([:len $id] = 0) || ([:len $token] = 0) || (($saved->"public_key") != $pub)) do={ :error "WARP: stored account does not match local key" }
    :local profile [/tool fetch url=($api . "/" . $id) http-method=get ip-type=ipv4 check-certificate=yes http-max-redirect-count=0 http-header-field=($apiVersionHeader . ",Authorization: Bearer " . $token) output=user as-value duration=30s]
    :local device [:deserialize from=json value=($profile->"data") options=json.no-string-conversion]
    :if ((($device->"id") != $id) || (([:len ($device->"key")] > 0) && (($device->"key") != $pub))) do={ :error "WARP: Cloudflare returned a different device" }
    :if ([:toip ($device->"config"->"interface"->"addresses"->"v4")] != $addr4) do={ :error "WARP: this IPv4 gateway requires Cloudflare to assign 172.16.0.2" }
    :local peerData ($device->"config"->"peers"->0)
    :local serverKey ($peerData->"public_key")
    :local endpoint ($peerData->"endpoint")
    :if ([:len $serverKey] != 44) do={ :error "WARP: incomplete WireGuard profile" }
    :local epPort [:tonum ($endpoint->"ports"->0)]
    :if (([:typeof $epPort] != "num") || ($epPort < 1) || ($epPort > 65535)) do={ :set epPort 2408 }
    :local host ($endpoint->"host")
    :local hostPort $epPort
    :local ep4
    :if ([:len $host] > 0) do={
        :local colon [:find $host ":"]
        :if ([:typeof $colon] = "num") do={
            :set hostPort [:tonum [:pick $host ($colon + 1) [:len $host]]]
            :set host [:pick $host 0 $colon]
        }
        :if (([:len $host] > 0) && ([:typeof $hostPort] = "num") && ($hostPort > 0) && ($hostPort <= 65535)) do={
            :set ep4 [:toip $host]
            :if ([:typeof $ep4] != "ip") do={
                :onerror err in={ :set ep4 [:resolve domain-name=$host type=ipv4] } do={ :set ep4 [:toip ""] }
            }
        }
    }
    :if ([:typeof $ep4] = "ip") do={
        :set epPort $hostPort
    } else={
        # The API's v4 field can carry a placeholder port such as :0.
        :local fallback ($endpoint->"v4")
        :local colon [:find $fallback ":"]
        :if ([:typeof $colon] = "num") do={ :set fallback [:pick $fallback 0 $colon] }
        :set ep4 [:toip $fallback]
    }
    :if ([:typeof $ep4] != "ip") do={ :error "WARP: no usable IPv4 endpoint in the Cloudflare profile" }
    :local epHost [:tostr $ep4]

    :local peer [/interface wireguard peers find where interface=$wgName]
    :if ([:len $peer] > 0) do={
        :if ([:len $peer] != 1) do={ :error "WARP: unexpected additional peers" }
        :if ([/interface wireguard peers get $peer comment] != $tag) do={ :error "WARP: foreign peer on interface" }
    }
    :local address4 [/ip address find where interface=$wgName]
    :if ([:len $address4] > 1) do={ :error "WARP: unexpected additional IPv4 addresses on interface" }
    :foreach a in=$address4 do={
        :local prefix [:tostr [/ip address get $a address]]
        :if (([/ip address get $a dynamic]) || ([/ip address get $a comment] != $tag) || (($prefix != $a4) && ($prefix != $source4))) do={ :error "WARP: unexpected IPv4 address on interface" }
    }
    :local isHost6 do={
        :local prefix [:tostr $1]
        :local slash [:find $prefix "/"]
        :if (([:typeof $slash] != "num") || ([:pick $prefix $slash [:len $prefix]] != "/128")) do={ :return false }
        :return ([:typeof [:toip6 [:pick $prefix 0 $slash]]] = "ip6")
    }
    :local address6 [/ipv6 address find where interface=$wgName and dynamic=no]
    :local source6 ""
    :if ([:len $address6] > 1) do={ :error "WARP: unexpected additional IPv6 addresses on interface" }
    :foreach a in=$address6 do={
        :set source6 [:tostr [/ipv6 address get $a address]]
        :if (([/ipv6 address get $a comment] != $tag) || (![$isHost6 $source6])) do={ :error "WARP: foreign static IPv6 address on interface" }
    }
    # A preceding VRF must not claim wg-warp after the owned legacy VRF is removed.
    :local seenMain false
    :foreach v in=[/ip vrf find where disabled=no] do={
        :local name [/ip vrf get $v name]
        :local interfaces [:tostr [/ip vrf get $v interfaces]]
        :if ($name = "main") do={
            :if ($interfaces != "all") do={ :error "WARP: main VRF does not use interfaces=all" }
            :set seenMain true
        }
        :if ((!$seenMain) && ($name != $legacyVrf)) do={
            # RouterOS prints lists with either separator, depending on the value type.
            :local selectors ($interfaces . ",")
            :while ([:len $selectors] > 0) do={
                :local stop [:find $selectors ","]
                :local semi [:find $selectors ";"]
                :if (([:typeof $semi] = "num") && ($semi < $stop)) do={ :set stop $semi }
                :local item [:pick $selectors 0 $stop]
                :set selectors [:pick $selectors ($stop + 1) [:len $selectors]]
                :if (($item = "all") || ($item = "static") || ($item = $wgName)) do={ :error "WARP: another VRF would claim WireGuard" }
                :if (($item != "none") && ($item != "dynamic") && ($item != "") && ([:len [/interface list find where name=$item]] > 0)) do={
                    # Included or excluded lists can hide a match to the link. Do not remove the legacy VRF in that case.
                    :error "WARP: another VRF uses an interface list before main; inspect its membership"
                }
            }
        }
    }
    :if (!$seenMain) do={ :error "WARP: main VRF is unavailable" }

    :local old4 [:toarray ""]
    :local old6 [:toarray ""]
    :if ([:len $vi] > 0) do={
        :local oldGateway ($wgName . "@" . $legacyVrf)
        :set old4 [/ip route find where routing-table=$legacyVrf and dynamic=no]
        :set old6 [/ipv6 route find where routing-table=$legacyVrf and dynamic=no]
        :if (([:len $old4] > 1) || ([:len $old6] > 1)) do={ :error "WARP: legacy VRF contains other static routes" }
        :foreach r in=$old4 do={
            :local gw [:tostr [/ip route get $r gateway]]
            :if (([:tostr [/ip route get $r routing-table]] != $legacyVrf) || ([:tostr [/ip route get $r dst-address]] != "0.0.0.0/0") || ([/ip route get $r comment] != $tag) || (($gw != $oldGateway) && ($gw != $wgName))) do={ :error "WARP: foreign IPv4 route in legacy VRF" }
        }
        :foreach r in=$old6 do={
            :local gw [:tostr [/ipv6 route get $r gateway]]
            :if (([:tostr [/ipv6 route get $r routing-table]] != $legacyVrf) || ([:tostr [/ipv6 route get $r dst-address]] != "::/0") || ([/ipv6 route get $r comment] != $tag) || (($gw != $oldGateway) && ($gw != $wgName))) do={ :error "WARP: foreign IPv6 route in legacy VRF" }
        }
        :foreach r in=[/routing route find where routing-table=$legacyVrf] do={
            :local dst [:tostr [/routing route get $r dst-address]]
            :local gw [:tostr [/routing route get $r gateway]]
            :local afi [:tostr [/routing route get $r afi]]
            :local origin [/routing route get $r belongs-to]
            :local ownLink (($afi = "link") && (($dst = $wgName) || ($dst = $legacyVrf)))
            :local ownDefault (((([:len $old4] = 1) && ($dst = "0.0.0.0/0")) || (([:len $old6] = 1) && ($dst = "::/0"))) && (($origin = "static") || ($origin = "Static route")))
            :local ownConnected (($origin = "connected") && (($gw = $wgName) || ($gw = $oldGateway)))
            :if (([:tostr [/routing route get $r routing-table]] != $legacyVrf) || ((!$ownLink) && (!$ownDefault) && (!$ownConnected))) do={ :error "WARP: legacy VRF contains another route or routing dependency" }
        }

        # A non-sensitive terse export also covers stored policy, services and scripts.
        # The completion marker and counts make an incomplete or unfamiliar export fail closed.
        :local exported [:execute {/export terse; :put "WARP-dependency-scan-complete"} as-string]
        :if (([:typeof [:find $exported "WARP-dependency-scan-complete"]] != "num") || ([:typeof [:find $exported "#error exporting"]] = "num")) do={ :error "WARP: could not audit dependencies on the legacy VRF" }
        :local vrfLines 0
        :local route4Lines 0
        :local route6Lines 0
        :set exported ($exported . "\n")
        :local offset 0
        :local exportLength [:len $exported]
        :while ($offset < $exportLength) do={
            :local end [:find $exported "\n" $offset]
            :local line [:pick $exported $offset $end]
            :set offset ($end + 1)
            :if (([:pick $line 0 1] != "#") && ([:typeof [:find $line $legacyVrf]] = "num")) do={
                :local menu ""
                :if (([:pick $line 0 12] = "/ip vrf add ") || ([:pick $line 0 12] = "/ip/vrf add ")) do={ :set menu "vrf" }
                :if (([:pick $line 0 14] = "/ip route add ") || ([:pick $line 0 14] = "/ip/route add ")) do={ :set menu "ipv4" }
                :if (([:pick $line 0 16] = "/ipv6 route add ") || ([:pick $line 0 16] = "/ipv6/route add ")) do={ :set menu "ipv6" }
                :if (([:typeof [:find $line (" comment=" . $tag)]] != "num") && ([:typeof [:find $line (" comment=\"" . $tag . "\"")]] != "num")) do={ :error "WARP: configuration still references the legacy VRF" }
                :if ($menu = "vrf") do={ :set vrfLines ($vrfLines + 1) }
                :if ($menu = "ipv4") do={ :set route4Lines ($route4Lines + 1) }
                :if ($menu = "ipv6") do={ :set route6Lines ($route6Lines + 1) }
                :if ($menu = "") do={ :error "WARP: configuration still references the legacy VRF" }
            }
        }
        :if (($vrfLines != 1) || ($route4Lines != [:len $old4]) || ($route6Lines != [:len $old6])) do={ :error "WARP: unexpected stored references to the legacy VRF" }
    }

    :local route4Tag ($fibTag . " IPv4 default")
    :local route6Tag ($fibTag . " IPv6 default")
    :local rule4Tag ($fibTag . " IPv4 source")
    :local rule6Tag ($fibTag . " IPv6 source")
    :local r4 [/ip route find where comment=$route4Tag]
    :local r6 [/ipv6 route find where comment=$route6Tag]
    :local s4 [/routing rule find where comment=$rule4Tag]
    :local s6 [/routing rule find where comment=$rule6Tag]
    :if (([:len $r4] > 1) || ([:len $r6] > 1) || ([:len $s4] > 1) || ([:len $s6] > 1)) do={ :error "WARP: duplicate ownership tag in FIB configuration" }
    :if ([:len $fi] > 0) do={
        :local found4 [/ip route find where routing-table=$tableName and dst-address=0.0.0.0/0]
        :local found6 [/ipv6 route find where routing-table=$tableName and dst-address=::/0]
        :if (([:tostr $found4] != [:tostr $r4]) || ([:tostr $found6] != [:tostr $r6])) do={ :error "WARP: conflicting default in the target FIB" }
    } else={
        :if (([:len $r4] > 0) || ([:len $r6] > 0) || ([:len $s4] > 0) || ([:len $s6] > 0)) do={ :error "WARP: managed route or rule exists without its FIB" }
    }
    :foreach r in=$r6 do={
        :local gw [:tostr [/ipv6 route get $r gateway]]
        :if (([/ipv6 route get $r dynamic]) || ([:tostr [/ipv6 route get $r routing-table]] != $tableName) || ([:tostr [/ipv6 route get $r dst-address]] != "::/0") || (($gw != $wgName) && ($gw != $tunnelGateway))) do={ :error "WARP: managed IPv6 default has unexpected settings" }
    }
    :foreach r in=[/ipv6 route find where dynamic=no] do={
        :if (($r != [:pick $old6 0]) && ($r != [:pick $r6 0])) do={
            :local gw [:tostr [/ipv6 route get $r gateway]]
            :local scope ("%" . $wgName)
            :local zone [:find ($gw . ",") ($scope . ",")]
            :if (([:tostr [/ipv6 route get $r routing-table]] = $tableName) || ($gw = $wgName) || ($gw = $tunnelGateway) || ([:typeof $zone] = "num") || ([:typeof [:find $gw ($scope . "@")]] = "num")) do={ :error "WARP: foreign static IPv6 route depends on the tunnel" }
        }
    }
    :foreach rule in=[/routing rule find] do={
        :local source [:tostr [/routing rule get $rule src-address]]
        :if ((($source = $source4) && ($rule != [:pick $s4 0])) || (($source6 != "") && ($source = $source6) && ($rule != [:pick $s6 0]))) do={ :error "WARP: a foreign routing rule matches the WARP source address" }
        :if (($rule != [:pick $s6 0]) && ([:tostr [/routing rule get $rule table]] = $tableName)) do={
            :local dst [:tostr [/routing rule get $rule dst-address]]
            :if (([:typeof [:find $source ":"]] = "num") || ([:typeof [:find $dst ":"]] = "num")) do={ :error "WARP: a foreign IPv6 routing rule uses the tunnel table" }
        }
    }
    :foreach rule in=$s4 do={
        :if (([:tostr [/routing rule get $rule table]] != $tableName) || ([:tostr [/routing rule get $rule src-address]] != $source4) || ([/routing rule get $rule action] != "lookup-only-in-table")) do={ :error "WARP: managed IPv4 source rule has unexpected settings" }
    }
    :foreach rule in=$s6 do={
        :local source [:tostr [/routing rule get $rule src-address]]
        :if (([:tostr [/routing rule get $rule table]] != $tableName) || (![$isHost6 $source]) || (($source6 != "") && ($source != $source6)) || ([/routing rule get $rule action] != "lookup-only-in-table")) do={ :error "WARP: managed IPv6 source rule has unexpected settings" }
    }

    :if ([:len $fi] = 0) do={
        /interface wireguard set $wi comment=$fibTag
        /routing table add name=$tableName fib
    }
    :local stable 0
    :for tick from=1 to=20 do={
        :if ($stable < 3) do={
            :set fi [/routing table find where name=$tableName]
            :if (([:len $fi] = 1) && ([/routing table get $fi name] = $tableName) && ([/routing table get $fi fib]) && (![/routing table get $fi dynamic]) && (![/routing table get $fi disabled])) do={ :set stable ($stable + 1) } else={ :set stable 0 }
            :if ($stable < 3) do={ :delay 250ms }
        }
    }
    :if ($stable < 3) do={ :error "WARP: target FIB not ready; re-import to resume" }

    # Stage new routes disabled. An unexpected table resolution must never activate a main default.
    :if ([:len $r4] = 0) do={
        /ip route add dst-address=0.0.0.0/0 gateway=$gateway4 check-gateway=none routing-table=$tableName disabled=yes comment=$route4Tag
        :set r4 [/ip route find where comment=$route4Tag]
        :if (([:len $r4] = 1) && ([:tostr [/ip route get $r4 routing-table]] != $tableName) && ([/ip route get $r4 disabled])) do={ /ip route remove $r4; :error "WARP: IPv4 route resolved to another table; re-import to resume" }
    }
    :if (([:len $r4] != 1) || ([:tostr [/ip route get $r4 routing-table]] != $tableName) || ([:tostr [/ip route get $r4 dst-address]] != "0.0.0.0/0")) do={ :error "WARP: could not verify the staged IPv4 route" }
    # These rules select only packets explicitly sourced from the tunnel's own addresses.
    :if ([:len $s4] = 0) do={
        /routing rule add src-address=$source4 action=lookup-only-in-table table=$tableName disabled=yes comment=$rule4Tag
        :set s4 [/routing rule find where comment=$rule4Tag]
    }
    :if (([:len $s4] != 1) || ([:tostr [/routing rule get $s4 table]] != $tableName) || ([:tostr [/routing rule get $s4 src-address]] != $source4)) do={ :error "WARP: could not verify the staged IPv4 source rule" }
    :if ([:len $vi] > 0) do={
        :if ([:len $old4] > 0) do={ /ip route remove $old4 }
        :if ([:len $old6] > 0) do={ /ipv6 route remove $old6 }
        /ip vrf remove $vi
        :put "WARP: migrated the legacy VRF using the saved registration"
    }
    # A disabled interface may not yet have a link RIB entry. Enable only our verified interface.
    :if (([/interface wireguard get $wi disabled]) || ([/interface wireguard get $wi comment] != $fibTag) || ([/interface wireguard get $wi mtu] != 1280) || ([:tostr [/interface wireguard get $wi vrf]] != "main")) do={
        /interface wireguard set $wi disabled=no mtu=1280 vrf=main comment=$fibTag
    }
    :local inMain false
    :for tick from=1 to=20 do={
        :if (!$inMain) do={
            :foreach link in=[/routing route find where afi=link and routing-table=main] do={
                :if (([:tostr [/routing route get $link dst-address]] = $wgName) && ([:tostr [/routing route get $link routing-table]] = "main")) do={ :set inMain true }
            }
            :if (!$inMain) do={ :delay 250ms }
        }
    }
    :if (!$inMain) do={ :error "WARP: WireGuard link is not ready in main; re-import to resume" }
    :if ([:len $address4] = 0) do={
        /ip address add interface=$wgName address=$a4 network=$network4 comment=$tag
    } else={
        :if (([:tostr [/ip address get $address4 address]] != $a4) || ([:tostr [/ip address get $address4 network]] != [:tostr $network4]) || ([/ip address get $address4 disabled])) do={
            /ip address set $address4 address=$a4 network=$network4 disabled=no
        }
    }
    :local allowed "0.0.0.0/0"
    :if ([:len $peer] = 0) do={
        /interface wireguard peers add interface=$wgName public-key=$serverKey endpoint-address=$epHost endpoint-port=$epPort allowed-address=$allowed persistent-keepalive=25s comment=$tag
    } else={
        :local oldAllowed [:tostr [/interface wireguard peers get $peer allowed-address]]
        :local allowedOK (($oldAllowed = $allowed) || ($oldAllowed = [:tostr [:toarray $allowed]]))
        :if ((!$allowedOK) || ([/interface wireguard peers get $peer disabled]) || ([/interface wireguard peers get $peer persistent-keepalive] != 25s) || ([/interface wireguard peers get $peer public-key] != $serverKey) || ([:tostr [/interface wireguard peers get $peer endpoint-address]] != $epHost) || ([/interface wireguard peers get $peer endpoint-port] != $epPort)) do={
            /interface wireguard peers set $peer disabled=no public-key=$serverKey endpoint-address=$epHost endpoint-port=$epPort allowed-address=$allowed persistent-keepalive=25s
        }
    }
    :local connected4 false
    :for tick from=1 to=20 do={
        :if (!$connected4) do={
            :foreach r in=[/ip route find where routing-table=main and dst-address=$subnet4 and active and connect] do={
                :local gw [:tostr [/ip route get $r gateway]]
                :if (($gw = $wgName) || ($gw = $tunnelGateway)) do={ :set connected4 true }
            }
            :if (!$connected4) do={ :delay 250ms }
        }
    }
    :if (!$connected4) do={ :error "WARP: connected IPv4 subnet is not ready in main; re-import to resume" }
    :local currentGateway4 [:tostr [/ip route get $r4 gateway]]
    :local check4 [:tostr [/ip route get $r4 check-gateway]]
    :if ((($currentGateway4 != $gateway4) && ($currentGateway4 != ($gateway4 . "@main"))) || (($check4 != "") && ($check4 != "none")) || ([/ip route get $r4 disabled])) do={
        /ip route set $r4 gateway=$gateway4 check-gateway=none disabled=no
    }
    :if ([/routing rule get $s4 disabled]) do={ /routing rule set $s4 disabled=no }
    # Remove only the preflighted legacy IPv6 objects. Dynamic link-local stays with RouterOS.
    :if ([:len $s6] > 0) do={ /routing rule remove $s6 }
    :if ([:len $r6] > 0) do={ /ipv6 route remove $r6 }
    :if ([:len $address6] > 0) do={ /ipv6 address remove $address6 }
    :put ("WARP: " . $wgName . " in main, FIB=" . $tableName . ", IPv4=" . $a4 . ", IPv4 gateway=" . $gateway4 . ", endpoint=" . $epHost . ":" . $epPort)
}
