# MikroTik RouterOS 7.25+. Import with: /import file-name=warp-native.rsc
# Enrolls one free consumer WARP device with Cloudflare's terms. Uses RouterOS fetch.
# Requires WAN HTTPS, DNS, a correct clock, trusted public CAs and outbound WireGuard UDP.
# wg-warp carries the tunnel in vrf-warp. Its encrypted UDP socket uses main.
# No LAN, NAT, DNS, firewall or main-table routes are configured.
# Test from this router: :put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" address=@vrf-warp check-certificate=yes output=user as-value]->"data")
# The account JSON is a secret. The WireGuard private key stays in the interface.
# If an enrollment response was lost, inspect the pending interface before retrying.
{
    :local wgName "wg-warp"
    :local vrfName "vrf-warp"
    :local listenPort 52870
    :local tag "warp-native"
    :local pendingTag ($tag . " pending registration")
    :local api "https://api.cloudflareclient.com/v0a5641/reg"
    :local apiVersionHeader "CF-Client-Version: a-6.38.9-5641"
    :local accountFile ($wgName . "-account.json")
    :if ([:len [/file find where name="flash"]] > 0) do={
        :set accountFile ("flash/" . $accountFile)
    }

    :local wi [/interface wireguard find where name=$wgName]
    :local vi [/ip vrf find where name=$vrfName]
    :local af [/file find where name=$accountFile]
    :if (($vrfName = "main") || ($wgName = $vrfName)) do={ :error "WARP: invalid interface/VRF names" }
    :if ([:len $vi] > 0) do={
        :if (([/ip vrf get $vi comment] != $tag) || ([:tostr [/ip vrf get $vi interfaces]] != $wgName)) do={
            :error "WARP: VRF exists with another owner or other interfaces"
        }
    } else={
        :if (([:len [/routing table find where name=$vrfName]] > 0) || ([:len [/interface find where name=$vrfName]] > 0)) do={
            :error "WARP: target VRF name is already in use"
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
            :set reply [/tool fetch url=$api http-method=post check-certificate=yes http-max-redirect-count=0 http-header-field=("Content-Type: application/json," . $apiVersionHeader) http-data=[:serialize to=json value=$form options=json.no-string-conversion] output=user as-value duration=30s]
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
        :local owner [/interface wireguard get $wi comment]
        :if (($owner != $tag) && ($owner != $pendingTag)) do={ :error "WARP: WireGuard interface belongs to another configuration" }
        :if ([:len $af] = 0) do={ :error "WARP: existing key has no account file; inspect registration before retrying" }
        :put "WARP: reusing saved registration"
    }

    :local saved [:deserialize from=json value=[/file get $af contents] options=json.no-string-conversion]
    :local pub [/interface wireguard get $wi public-key]
    :local id ($saved->"device_id")
    :local token ($saved->"access_token")
    :if (([:len $id] = 0) || ([:len $token] = 0) || (($saved->"public_key") != $pub)) do={ :error "WARP: stored account does not match local key" }
    :local profile [/tool fetch url=($api . "/" . $id) http-method=get check-certificate=yes http-max-redirect-count=0 http-header-field=($apiVersionHeader . ",Authorization: Bearer " . $token) output=user as-value duration=30s]
    :local device [:deserialize from=json value=($profile->"data") options=json.no-string-conversion]
    :if ((($device->"id") != $id) || (([:len ($device->"key")] > 0) && (($device->"key") != $pub))) do={ :error "WARP: Cloudflare returned a different device" }
    :local addr4 [:toip ($device->"config"->"interface"->"addresses"->"v4")]
    :local addr6 [:toip6 ($device->"config"->"interface"->"addresses"->"v6")]
    :local use6 (([:typeof $addr6] = "ip6") && (![/ipv6 settings get disable-ipv6]))
    :local peerData ($device->"config"->"peers"->0)
    :local serverKey ($peerData->"public_key")
    :local endpoint ($peerData->"endpoint")
    :if (([:typeof $addr4] != "ip") || ([:len $serverKey] != 44)) do={ :error "WARP: incomplete WireGuard profile" }
    :local epHost ($endpoint->"host")
    :local useHost ([:len $epHost] > 0)
    :if (!$useHost) do={ :set epHost ($endpoint->"v4") }
    :if ([:len $epHost] = 0) do={ :set epHost ($endpoint->"v6") }
    :local epPort ($endpoint->"ports"->0)
    :if ([:len [:tostr $epPort]] = 0) do={ :set epPort 2408 }
    :local colon
    :if ([:pick $epHost 0 1] = "[") do={
        :local close [:find $epHost "]"]
        :if ([:typeof $close] != "num") do={ :error "WARP: invalid bracketed endpoint" }
        :if (($close + 1) < [:len $epHost]) do={ :set colon ($close + 1) }
        :if ([:typeof $colon] = "num") do={
            :if ([:pick $epHost $colon ($colon + 1)] != ":") do={ :error "WARP: invalid endpoint port separator" }
            :if ($useHost) do={ :set epPort [:tonum [:pick $epHost ($colon + 1) [:len $epHost]]] }
        }
        :set epHost [:pick $epHost 1 $close]
    } else={
        :if ([:typeof [:toip6 $epHost]] != "ip6") do={
            :set colon [:find $epHost ":"]
            :if ([:typeof $colon] = "num") do={
                :if ($useHost) do={ :set epPort [:tonum [:pick $epHost ($colon + 1) [:len $epHost]]] }
                :set epHost [:pick $epHost 0 $colon]
            }
        }
    }
    :set epPort [:tonum $epPort]
    :if (([:len $epHost] = 0) || ([:typeof $epPort] != "num") || ($epPort < 1) || ($epPort > 65535)) do={ :error "WARP: invalid endpoint" }

    :local peer [/interface wireguard peers find where interface=$wgName]
    :if ([:len $peer] > 0) do={
        :if ([:len $peer] != 1) do={ :error "WARP: unexpected additional peers" }
        :if ([/interface wireguard peers get $peer comment] != $tag) do={ :error "WARP: foreign peer on interface" }
    }
    :if ([:len $vi] = 0) do={
        /ip vrf add name=$vrfName interfaces=$wgName comment=$tag place-before=[:pick [/ip vrf find] 0]
        :set vi [/ip vrf find where name=$vrfName]
    }
    :if ([:pick $vi 0] != [:pick [/ip vrf find] 0]) do={
        # This owned VRF contains only wg-warp. Match it before any catch-all VRF.
        /ip vrf move $vi destination=[:pick [/ip vrf find] 0]
    }
    :local ready false
    :for tick from=1 to=20 do={
        :if (!$ready) do={
            # During creation the name can temporarily resolve to main. Check the returned table.
            :local links [/routing route find where afi=link and routing-table=$vrfName]
            :if ([:len $links] > 0) do={
                :set ready true
                :foreach link in=$links do={
                    :if ([:tostr [/routing route get $link routing-table]] != $vrfName) do={ :set ready false }
                }
            }
            :if (!$ready) do={ :delay 250ms }
        }
    }
    :if (!$ready) do={ :error "WARP: VRF routing table not ready; re-import to resume" }
    :local a4 ($addr4 . "/32")
    :local a6 ($addr6 . "/128")
    :foreach a in=[/ip address find where interface=$wgName and dynamic=no] do={
        :if (([/ip address get $a comment] != $tag) || ([/ip address get $a address] != $a4)) do={ :error "WARP: unexpected IPv4 address on interface" }
    }
    :foreach a in=[/ipv6 address find where interface=$wgName and dynamic=no] do={
        :if (([/ipv6 address get $a comment] != $tag) || ([:tostr [/ipv6 address get $a address]] != $a6)) do={ :error "WARP: unexpected IPv6 address on interface" }
    }
    :local tunnelGateway ($wgName . "@" . $vrfName)
    :local r4 [/ip route find where routing-table=$vrfName and dst-address=0.0.0.0/0]
    :local r6 [/ipv6 route find where routing-table=$vrfName and dst-address=::/0]
    :if ([:len $r4] > 0) do={
        :if (([:len $r4] != 1) || ([:tostr [/ip route get $r4 routing-table]] != $vrfName) || ([/ip route get $r4 comment] != $tag)) do={ :error "WARP: conflicting IPv4 default in dedicated VRF" }
    }
    :if ([:len $r6] > 0) do={
        :if (([:len $r6] != 1) || ([:tostr [/ipv6 route get $r6 routing-table]] != $vrfName) || ([/ipv6 route get $r6 comment] != $tag)) do={ :error "WARP: conflicting IPv6 default in dedicated VRF" }
    }
    :if ([:len [/ip address find where interface=$wgName and address=$a4]] = 0) do={ /ip address add interface=$wgName address=$a4 comment=$tag }
    :if ($use6 && ([:len [/ipv6 address find where interface=$wgName and address=$a6]] = 0)) do={
        /ipv6 address add interface=$wgName address=$a6 advertise=no comment=$tag
    }
    :local allowed "0.0.0.0/0"
    :if ($use6) do={ :set allowed "0.0.0.0/0,::/0" }
    :if ([:len $peer] = 0) do={
        /interface wireguard peers add interface=$wgName public-key=$serverKey endpoint-address=$epHost endpoint-port=$epPort allowed-address=$allowed persistent-keepalive=25s comment=$tag
    } else={
        :local oldAllowed [:tostr [/interface wireguard peers get $peer allowed-address]]
        :local allowedOK (($oldAllowed = $allowed) || ($oldAllowed = [:tostr [:toarray $allowed]]))
        :if ((!$allowedOK) || ([/interface wireguard peers get $peer disabled]) || ([/interface wireguard peers get $peer persistent-keepalive] != 25s) || ([/interface wireguard peers get $peer public-key] != $serverKey) || ([:tostr [/interface wireguard peers get $peer endpoint-address]] != $epHost) || ([/interface wireguard peers get $peer endpoint-port] != $epPort)) do={
            /interface wireguard peers set $peer disabled=no public-key=$serverKey endpoint-address=$epHost endpoint-port=$epPort allowed-address=$allowed persistent-keepalive=25s
        }
    }
    :if ([:len $r4] = 0) do={
        /ip route add dst-address=0.0.0.0/0 gateway=$tunnelGateway routing-table=$vrfName comment=$tag
    } else={
        :if (([:tostr [/ip route get $r4 gateway]] != $tunnelGateway) || ([/ip route get $r4 disabled])) do={ /ip route set $r4 gateway=$tunnelGateway disabled=no }
    }
    :if ($use6) do={
        :if ([:len $r6] = 0) do={
            /ipv6 route add dst-address=::/0 gateway=$tunnelGateway routing-table=$vrfName comment=$tag
        } else={
            :if (([:tostr [/ipv6 route get $r6 gateway]] != $tunnelGateway) || ([/ipv6 route get $r6 disabled])) do={ /ipv6 route set $r6 gateway=$tunnelGateway disabled=no }
        }
    }
    :if (([/interface wireguard get $wi disabled]) || ([/interface wireguard get $wi comment] != $tag) || ([/interface wireguard get $wi mtu] != 1280) || ([:tostr [/interface wireguard get $wi vrf]] != "main")) do={
        /interface wireguard set $wi disabled=no mtu=1280 vrf=main comment=$tag
    }
    :put ("WARP: " . $wgName . " in " . $vrfName . ", IPv4=" . $addr4 . ", IPv6=" . $addr6 . ", IPv6 configured=" . $use6 . ", endpoint=" . $epHost . ":" . $epPort)
}
