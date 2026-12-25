module("luci.controller.clientmanager", package.seeall)

function index()
	local page = entry({"admin", "services", "clientmanager"},
		firstchild(),
		_("客户端管理"),
		60)
	page.dependent = false

	entry({"admin", "services", "clientmanager", "overview"},
		call("action_overview"),
		_("设备概览"),
		1)

	entry({"admin", "services", "clientmanager", "control"},
		call("action_control"),
		_("访问控制"),
		2)

	entry({"admin", "services", "clientmanager", "statistics"},
		call("action_statistics"),
		_("流量统计"),
		3)

	entry({"admin", "services", "clientmanager", "settings"},
		cbi("clientmanager/settings"),
		_("设置"),
		4)

	-- Services API routes
	entry({"admin", "services", "clientmanager", "api", "devices"},
		call("api_devices")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "block"},
		call("api_block_device")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "unblock"},
		call("api_unblock_device")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "limit"},
		call("api_limit_speed")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "traffic"},
		call("api_traffic_data")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "reset"},
		call("api_reset_stats")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "export"},
		call("api_export_traffic")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "alias"},
		call("api_set_alias")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "schedule"},
		call("api_schedule")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "history"},
		call("api_connection_history")).leaf = true

	entry({"admin", "services", "clientmanager", "api", "realtime"},
		call("api_realtime_speed")).leaf = true

	-- Network compatibility aliases
	entry({"admin", "network", "clientmanager", "api", "devices"},
		call("api_devices")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "block"},
		call("api_block_device")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "unblock"},
		call("api_unblock_device")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "limit"},
		call("api_limit_speed")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "traffic"},
		call("api_traffic_data")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "reset"},
		call("api_reset_stats")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "export"},
		call("api_export_traffic")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "alias"},
		call("api_set_alias")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "schedule"},
		call("api_schedule")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "history"},
		call("api_connection_history")).leaf = true

	entry({"admin", "network", "clientmanager", "api", "realtime"},
		call("api_realtime_speed")).leaf = true
end

function action_overview()
	local devices = get_connected_devices()
	local online_count = 0
	local offline_count = 0
	local blocked_count = 0
	for _, dev in ipairs(devices) do
		if dev.online then
			online_count = online_count + 1
		else
			offline_count = offline_count + 1
		end
		if dev.blocked then
			blocked_count = blocked_count + 1
		end
	end

	luci.template.render("clientmanager/overview", {
		devices = devices,
		total_devices = #devices,
		online_devices = online_count,
		offline_devices = offline_count,
		blocked_devices = blocked_count
	})
end

function action_control()
	local uci = require("luci.model.uci").cursor()
	local blocked_devices = uci:get_list("clientmanager", "global", "blocked") or {}
	local allowed_devices = uci:get_list("clientmanager", "global", "allowed") or {}
	local mode = uci:get("clientmanager", "global", "mode") or "blacklist"
	local limited_devices = {}
	local scheduled_devices = {}

	uci:foreach("clientmanager", "limit", function(s)
		if s.mac and s.mac ~= "" then
			limited_devices[s.mac:lower()] = {
				download = s.download or "0",
				upload = s.upload or "0"
			}
		end
	end)

	uci:foreach("clientmanager", "schedule", function(s)
		if s.mac and s.mac ~= "" then
			table.insert(scheduled_devices, {
				mac = s.mac,
				name = s.name or s.mac,
				action = s.action or "block",
				mon = format_schedule_range(s.mon_start, s.mon_end),
				tue = format_schedule_range(s.tue_start, s.tue_end),
				wed = format_schedule_range(s.wed_start, s.wed_end),
				thu = format_schedule_range(s.thu_start, s.thu_end),
				fri = format_schedule_range(s.fri_start, s.fri_end),
				sat = format_schedule_range(s.sat_start, s.sat_end),
				sun = format_schedule_range(s.sun_start, s.sun_end),
			})
		end
	end)

	luci.template.render("clientmanager/control", {
		blocked_devices = blocked_devices,
		allowed_devices = allowed_devices,
		limited_devices = limited_devices,
		scheduled_devices = scheduled_devices,
		mode = mode
	})
end

function action_statistics()
	local stats = get_traffic_statistics()
	luci.template.render("clientmanager/statistics", {
		statistics = stats
	})
end

function format_schedule_range(start_time, end_time)
	if not start_time or start_time == "" then
		return "-"
	end
	return (start_time or "?") .. "-" .. (end_time or "?")
end

function api_devices()
	luci.http.prepare_content("application/json")
	local devices = get_connected_devices()
	local online_count = 0
	local offline_count = 0
	local blocked_count = 0
	for _, dev in ipairs(devices) do
		if dev.online then online_count = online_count + 1 else offline_count = offline_count + 1 end
		if dev.blocked then blocked_count = blocked_count + 1 end
	end
	luci.http.write_json({
		success = true,
		devices = devices,
		total = #devices,
		online = online_count,
		offline = offline_count,
		blocked = blocked_count
	})
end

-- Match the authenticated request to the LAN neighbor, including IPv6 peers.
local function is_management_client(mac)
	local peer = require("luci.http").getenv("REMOTE_ADDR")
	if not peer then return false end
	peer = peer:lower():gsub("^::ffff:", "")
	local neighbors = require("luci.sys").exec("ip neigh show dev br-lan 2>/dev/null") or ""
	for line in neighbors:gmatch("[^\r\n]+") do
		local ip, addr = line:match("^(%S+)%s+.*lladdr%s+([%x:]+)")
		if ip and ip:lower() == peer and addr:lower() == mac:lower() then return true end
	end
	return false
end

function api_block_device()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local mac = http.formvalue("mac")
	local name = http.formvalue("name") or "Unknown"

	if not mac or not validate_mac(mac) then
		http.write_json({ success = false, error = "Invalid MAC address" })
		return
	end

	if is_management_client(mac) then
		http.write_json({ success = false, error = "无法阻断当前管理设备" })
		return
	end

	local sys = require("luci.sys")
	local result = sys.exec("/usr/libexec/clientmanager-block.sh %s block 2>&1" % { mac_quote(mac) })
	local success = (result:find("successfully") ~= nil or result:find("already") ~= nil)

	if success then
		log_event("block", mac, name)
	end

	http.write_json({
		success = success,
		message = success and "Device blocked successfully" or (result or "Failed to block device")
	})
end

function api_unblock_device()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local mac = http.formvalue("mac")

	if not mac or not validate_mac(mac) then
		http.write_json({ success = false, error = "Invalid MAC address" })
		return
	end

	local sys = require("luci.sys")
	local result = sys.exec("/usr/libexec/clientmanager-block.sh %s unblock 2>&1" % { mac_quote(mac) })
	local success = (result:find("successfully") ~= nil)

	if success then
		log_event("unblock", mac, "")
	end

	http.write_json({
		success = success,
		message = success and "Device unblocked successfully" or "Failed to unblock device"
	})
end

function api_limit_speed()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local action = http.formvalue("action") or "apply"
	local mac = http.formvalue("mac")

	if not mac or not validate_mac(mac) then
		http.write_json({ success = false, error = "Invalid MAC address" })
		return
	end

	local sys = require("luci.sys")
	local qmac = mac_quote(mac)

	if action == "remove" or action == "delete" or action == "cancel" then
		local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh remove %s 2>&1" % { qmac })
		http.write_json({
			success = true,
			active = false,
			message = "已取消限速，恢复千兆线速与硬件加速直转"
		})
		return
	elseif action == "enable" then
		if is_management_client(mac) then
			http.write_json({ success = false, error = "无法限制当前管理设备的网速" })
			return
		end
		local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh enable %s 2>&1" % { qmac })
		local success = (result:find("enabled") ~= nil or result:find("active") ~= nil)
		http.write_json({
			success = success,
			active = success,
			message = success and "限速规则已激活（tc HTB 已生效，硬件流卸载已排除）" or (result or "启用限速失败")
		})
		return
	elseif action == "disable" then
		local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh disable %s 2>&1" % { qmac })
		local success = (result:find("disabled") ~= nil)
		http.write_json({
			success = success,
			active = false,
			message = success and "限速规则已停用（保留配置，恢复硬件加速直转）" or (result or "停用限速失败")
		})
		return
	elseif action == "status" then
		local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh status %s 2>&1" % { qmac })
		http.write_json({
			success = true,
			output = result
		})
		return
	end

	-- Default: apply
	if is_management_client(mac) then
		http.write_json({ success = false, error = "无法限制当前管理设备的网速" })
		return
	end
	local download = http.formvalue("download") or "0"
	local upload = http.formvalue("upload") or "0"
	local enabled = http.formvalue("enabled")
	if not enabled or enabled == "" then
		enabled = (download ~= "0" or upload ~= "0") and "1" or "0"
	end

	if not download:match("^%d+$") or not upload:match("^%d+$") then
		http.write_json({ success = false, error = "Invalid speed value" })
		return
	end

	local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh apply %s %s %s %s 2>&1" % {
		qmac, download, upload, enabled
	})
	if result:find("^Error:") then
		http.write_json({ success = false, active = false, error = result })
		return
	end
	local is_active = (result:find("active") ~= nil or enabled == "1")
	local success = (result:find("active") ~= nil or result:find("saved") ~= nil or result:find("removed") ~= nil)

	local msg = "限速配置已保存"
	if is_active then
		msg = string.format("限速已生效：↓%skbps ↑%skbps (tc HTB 整形已就绪，硬件流卸载已选择性排除)", download, upload)
	else
		msg = "限速配置已保存（未激活：保留生产网络拓扑稳定）"
	end

	http.write_json({
		success = success,
		active = is_active,
		message = msg
	})
end

function api_traffic_data()
	luci.http.prepare_content("application/json")
	local stats = get_traffic_statistics()
	luci.http.write_json({
		success = true,
		data = stats
	})
end

function api_reset_stats()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local sys = require("luci.sys")
	sys.exec("/usr/libexec/clientmanager-traffic.sh reset 2>&1")

	http.write_json({
		success = true,
		message = "Statistics reset successfully"
	})
end

function api_export_traffic()
	local http = require("luci.http")
	local sys = require("luci.sys")
	local format = http.formvalue("format") or "csv"

	local stats = get_traffic_statistics()

	if format == "json" then
		http.prepare_content("application/json")
		http.header("Content-Disposition", 'attachment; filename="traffic_stats.json"')
		http.write_json(stats)
	else
		http.prepare_content("text/csv")
		http.header("Content-Disposition", 'attachment; filename="traffic_stats.csv"')
		http.write("Device Name,MAC Address,IPv4 Address,IPv6 Address,Download (bytes),Upload (bytes),Total (bytes),Last Seen\n")
		if stats and stats.devices then
			for _, dev in ipairs(stats.devices) do
				http.write(string.format('%s,%s,%s,%s,%.0f,%.0f,%.0f,%s\n',
					dev.hostname or "Unknown",
					dev.mac or "",
					dev.ip or "",
					dev.ipv6 or "-",
					tonumber(dev.download) or 0,
					tonumber(dev.upload) or 0,
					(tonumber(dev.download) or 0) + (tonumber(dev.upload) or 0),
					dev.last_seen or ""
				))
			end
		end
	end
end

function api_set_alias()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local mac = http.formvalue("mac")
	local alias = http.formvalue("alias") or ""

	if not mac or not validate_mac(mac) then
		http.write_json({ success = false, error = "Invalid MAC address" })
		return
	end

	local uci = require("luci.model.uci").cursor()
	local found = false

	uci:foreach("clientmanager", "device", function(s)
		if s.mac and s.mac:lower() == mac:lower() then
			uci:set("clientmanager", s[".name"], "alias", alias)
			found = true
		end
	end)

	if not found then
		local section = uci:add("clientmanager", "device")
		uci:set("clientmanager", section, "mac", mac:lower())
		uci:set("clientmanager", section, "alias", alias)
	end

	uci:commit("clientmanager")

	http.write_json({
		success = true,
		message = "Alias saved"
	})
end

function api_schedule()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local action_type = http.formvalue("action_type")

	if action_type == "add" then
		local mac = http.formvalue("mac")
		local name = http.formvalue("name") or ""
		local sched_action = http.formvalue("sched_action") or "block"
		local days = {"mon", "tue", "wed", "thu", "fri", "sat", "sun"}

		if not mac or not validate_mac(mac) then
			http.write_json({ success = false, error = "Invalid MAC address" })
			return
		end

		if is_management_client(mac) then
			http.write_json({ success = false, error = "无法为当前管理设备设置定时阻断" })
			return
		end
		local uci = require("luci.model.uci").cursor()
		local section = uci:add("clientmanager", "schedule")
		uci:set("clientmanager", section, "mac", mac:lower())
		uci:set("clientmanager", section, "name", name)
		uci:set("clientmanager", section, "action", sched_action)

		for _, day in ipairs(days) do
			local start_val = http.formvalue(day .. "_start") or ""
			local end_val = http.formvalue(day .. "_end") or ""
			if start_val ~= "" then
				uci:set("clientmanager", section, day .. "_start", start_val)
			end
			if end_val ~= "" then
				uci:set("clientmanager", section, day .. "_end", end_val)
			end
		end

		uci:commit("clientmanager")
		http.write_json({ success = true, message = "Schedule added" })

	elseif action_type == "delete" then
		local mac = http.formvalue("mac")
		if not mac then
			http.write_json({ success = false, error = "MAC required" })
			return
		end

		local uci = require("luci.model.uci").cursor()
		uci:foreach("clientmanager", "schedule", function(s)
			if s.mac and s.mac:lower() == mac:lower() then
				uci:delete("clientmanager", s[".name"])
			end
		end)
		uci:commit("clientmanager")
		http.write_json({ success = true, message = "Schedule removed" })

	else
		local uci = require("luci.model.uci").cursor()
		local schedules = {}
		uci:foreach("clientmanager", "schedule", function(s)
			if s.mac and s.mac ~= "" then
				table.insert(schedules, {
					mac = s.mac,
					name = s.name or s.mac,
					action = s.action or "block",
					mon = format_schedule_range(s.mon_start, s.mon_end),
					tue = format_schedule_range(s.tue_start, s.tue_end),
					wed = format_schedule_range(s.wed_start, s.wed_end),
					thu = format_schedule_range(s.thu_start, s.thu_end),
					fri = format_schedule_range(s.fri_start, s.fri_end),
					sat = format_schedule_range(s.sat_start, s.sat_end),
					sun = format_schedule_range(s.sun_start, s.sun_end),
				})
			end
		end)
		http.write_json({ success = true, schedules = schedules })
	end
end

function api_connection_history()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local mac = http.formvalue("mac")
	local limit = tonumber(http.formvalue("limit")) or 50

	local history = read_connection_history(mac, limit)

	http.write_json({
		success = true,
		history = history
	})
end

-- Helper to dynamically query wireless interfaces (supports mac80211 and mtk proprietary drivers)
local function get_wireless_interfaces()
	local wlan_set = {}
	local wlans = {}
	local nixio = require("nixio")
	local fs = nixio.fs

	-- 1. Check bridge members in br-lan with wireless attributes (e.g. ra0, rax0, wlan0)
	local brif = fs.dir("/sys/class/net/br-lan/brif")
	if brif then
		for ifn in brif do
			if fs.stat("/sys/class/net/" .. ifn .. "/wireless") or fs.stat("/sys/class/net/" .. ifn .. "/phy80211") then
				if not wlan_set[ifn] and not ifn:match("^apcli") and not ifn:match("^mon") then
					wlan_set[ifn] = true
					table.insert(wlans, ifn)
				end
			end
		end
	end

	-- 2. Check iw dev (mac80211 / nl80211)
	local p = io.popen("iw dev 2>/dev/null | grep Interface | awk '{print $2}'")
	if p then
		for line in p:lines() do
			local w = line:match("%S+")
			if w and not wlan_set[w] then
				wlan_set[w] = true
				table.insert(wlans, w)
			end
		end
		p:close()
	end

	-- 3. Check ubus network.wireless as fallback
	if #wlans == 0 then
		local ubus = require("ubus").connect()
		if ubus then
			local wst = ubus:call("network.wireless", "status", {})
			if wst then
				for radio, rdata in pairs(wst) do
					if type(rdata) == "table" and rdata.interfaces then
						for _, iface in ipairs(rdata.interfaces) do
							if iface.ifname and not wlan_set[iface.ifname] then
								wlan_set[iface.ifname] = true
								table.insert(wlans, iface.ifname)
							end
						end
					end
				end
			end
			ubus:close()
		end
	end

	if #wlans == 0 then wlans = {"wlan0", "wlan1"} end
	return wlans
end

-- Helper to collect Wi-Fi stations across drivers (iwinfo + iw dev fallback)
local function collect_wifi_stations(wlan_list)
	local stations = {}
	local nixio = require("nixio")
	local has_iwinfo = nixio.fs.access("/usr/bin/iwinfo")

	for _, wlan in ipairs(wlan_list) do
		-- 1. Try iwinfo first (supports mtk proprietary and standard nl80211)
		if has_iwinfo then
			local p = io.popen("/usr/bin/iwinfo " .. wlan .. " assoclist 2>/dev/null")
			if p then
				for line in p:lines() do
					local mac, sig, inact = line:match("^([%x:]+)%s+([-%d]+)%s+dBm.*%s+(%d+)%s+ms")
					if mac and #mac == 17 then
						local ml = mac:lower()
						local inact_ms = tonumber(inact) or 0
						stations[ml] = {
							mac = ml,
							interface = wlan,
							signal = tonumber(sig) or 0,
							inact_ms = inact_ms,
							online = (inact_ms < 180000)
						}
					end
				end
			p:close()
			end
		end

		-- 2. Fall back to iw dev station dump
		local p_iw = io.popen("iw dev " .. wlan .. " station dump 2>/dev/null")
		if p_iw then
			local cur_mac, cur_inact, cur_rx, cur_tx
			for line in p_iw:lines() do
				local st = line:match("^Station%s+(%S+)")
				if st then
					if cur_mac then
						local ml = cur_mac:lower()
						if not stations[ml] then
							stations[ml] = {
								mac = ml,
								interface = wlan,
								inact_ms = cur_inact or 0,
								rx = cur_rx or 0,
								tx = cur_tx or 0,
								online = (not cur_inact or cur_inact < 180000)
							}
						else
							if cur_rx then stations[ml].rx = cur_rx end
							if cur_tx then stations[ml].tx = cur_tx end
						end
					end
					cur_mac = st
					cur_inact = nil
					cur_rx = 0
					cur_tx = 0
				else
					local inact = line:match("inactive time:%s+(%d+)%s+ms")
					if inact then cur_inact = tonumber(inact) end
					local rx = line:match("rx bytes:%s+(%d+)")
					if rx then cur_rx = tonumber(rx) end
					local tx = line:match("tx bytes:%s+(%d+)")
					if tx then cur_tx = tonumber(tx) end
				end
			end
			if cur_mac then
				local ml = cur_mac:lower()
				if not stations[ml] then
					stations[ml] = {
						mac = ml,
						interface = wlan,
						inact_ms = cur_inact or 0,
						rx = cur_rx or 0,
						tx = cur_tx or 0,
						online = (not cur_inact or cur_inact < 180000)
					}
				else
					if cur_rx then stations[ml].rx = cur_rx end
					if cur_tx then stations[ml].tx = cur_tx end
				end
			end
			p_iw:close()
		end
	end
	return stations
end

-- Helper to collect Bridge Forwarding Database (FDB) ports
local function get_bridge_fdb()
	local fdb_ports = {}
	local p = io.popen("bridge fdb show 2>/dev/null")
	if p then
		for line in p:lines() do
			local mac, dev = line:match("^([%x:]+)%s+dev%s+(%S+)")
			if mac and dev and #mac == 17 and dev ~= "self" and not line:match("permanent") then
				fdb_ports[mac:lower()] = dev
			end
		end
		p:close()
	end
	return fdb_ports
end

-- Helper to dynamically identify LAN bridge members and WAN exclusions
local function get_network_topology()
	local nixio = require("nixio")
	local fs = nixio.fs
	local lan_devs = { ["br-lan"] = true }
	local brif = fs.dir("/sys/class/net/br-lan/brif")
	if brif then
		for iface in brif do
			lan_devs[iface] = true
		end
	end

	local wan_ips = { ["127.0.0.1"] = true }
	local ubus = require("ubus").connect()
	if ubus then
		local wan_st = ubus:call("network.interface.wan", "status", {})
		if wan_st then
			if wan_st.route then
				for _, r in ipairs(wan_st.route) do
					if r.nexthop and r.nexthop ~= "0.0.0.0" then wan_ips[r.nexthop] = true end
				end
			end
			if wan_st["ipv4-address"] then
				for _, a in ipairs(wan_st["ipv4-address"]) do wan_ips[a.address] = true end
			end
			if wan_st.data and wan_st.data.dhcpserver then
				wan_ips[wan_st.data.dhcpserver] = true
			end
		end
		local lan_st = ubus:call("network.interface.lan", "status", {})
		if lan_st and lan_st["ipv4-address"] then
			for _, a in ipairs(lan_st["ipv4-address"]) do wan_ips[a.address] = true end
		end
		ubus:close()
	end

	return lan_devs, wan_ips
end

function api_realtime_speed()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local nixio = require("nixio")
	local fs = nixio.fs
	local cur_ts = os.time()
	if nixio.gettimeofday then
		local sec, usec = nixio.gettimeofday()
		cur_ts = sec + (usec / 1000000)
	end
	local prev_file = "/tmp/.clientmanager_speed_prev"

	-- Read previous samples from RAM
	local prev_data = {}
	local pf = io.open(prev_file, "r")
	if pf then
		for line in pf:lines() do
			local mac, dl, ul, ts, source = line:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)|(.+)$")
			if mac then
				prev_data[mac:lower()] = {
					dl = tonumber(dl) or 0,
					ul = tonumber(ul) or 0,
					ts = tonumber(ts) or 0,
					source = source
				}
			end
		end
		pf:close()
	end

	local lan_devs, wan_ips = get_network_topology()

	-- Read DHCP leases
	local dhcp_info = {}
	local df = io.open("/tmp/dhcp.leases", "r")
	if df then
		for line in df:lines() do
			local ts, mac, ip, name = line:match("^(%d+)%s+(%S+)%s+(%S+)%s+(%S+)")
			if mac and ip and not wan_ips[ip] then
				dhcp_info[mac:lower()] = {
					ip = ip,
					hostname = (name ~= "*" and name) or "Unknown",
					expires = tonumber(ts) or 0
				}
			end
		end
		df:close()
	end

	-- Read Wi-Fi stations & bridge ports (immune to flow offload)
	local wlan_list = get_wireless_interfaces()
	local wifi_stats = collect_wifi_stations(wlan_list)
	local fdb_ports = get_bridge_fdb()

	-- Read Netfilter counters for wired devices
	local ipt_bytes = {}
	local p_ipt = io.popen("iptables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null; ip6tables -L CLIENTMGR_ACCT -v -n -x 2>/dev/null")
	if p_ipt then
		for line in p_ipt:lines() do
			local bytes, comment = line:match("^%s*%d+%s+(%d+).*/%*%s*(CM6?_[DU]L_%S+)%s*%*/")
			if comment and bytes then
				local b = tonumber(bytes) or 0
				local dir, mac = comment:match("^CM6?_([DU]L)_(%S+)$")
				if dir and mac then
					local ml = mac:lower()
					if not ipt_bytes[ml] then ipt_bytes[ml] = { dl = 0, ul = 0 } end
					if dir == "DL" then
						ipt_bytes[ml].dl = ipt_bytes[ml].dl + b
					elseif dir == "UL" then
						ipt_bytes[ml].ul = ipt_bytes[ml].ul + b
					end
				end
			end
		end
		p_ipt:close()
	end

	local port_bytes = {}
	local ports = io.popen("/usr/libexec/clientmanager-air6-ports.sh")
	if ports then
		for line in ports:lines() do
			local mac, ul, dl, source = line:match("^([%x:]+)|(%d+)|(%d+)|(.+)$")
			if mac then port_bytes[mac:lower()] = { dl = tonumber(dl), ul = tonumber(ul), source = source } end
		end
		ports:close()
	end

	-- Read cumulative database
	local cumulative_db = {}
	local tf = io.open("/etc/clientmanager/traffic.db", "r")
	if tf then
		for line in tf:lines() do
			if not line:match("^#") and line:match("%S") then
				local mac, ip, hname, dl, ul = line:match("^([^|]+)|([^|]+)|([^|]+)|(%d+)|(%d+)")
				if mac then
					cumulative_db[mac:lower()] = {
						download = tonumber(dl) or 0,
						upload = tonumber(ul) or 0
					}
				end
			end
		end
		tf:close()
	end

	local devices = {}
	local cur_samples = {}
	local peers = {}
	local af = io.open("/proc/net/arp", "r")
	if af then
		for line in af:lines() do
			local ip, hw, flags, mac, mask, dev = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
			if mac and lan_devs[dev] and not wan_ips[ip] and mac ~= "00:00:00:00:00:00" then
				local ml = mac:lower()
				if not peers[ml] or peers[ml]:match("^169%.254") then peers[ml] = ip end
			end
		end
		af:close()
	end
	for ml in pairs(port_bytes) do
		peers[ml] = peers[ml] or "-"
	end
	for ml, ip in pairs(peers) do
		local dinfo = dhcp_info[ml] or {}
		local host = dinfo.hostname or "Unknown"
		local pref_ip = dinfo.ip or ip
		if pref_ip:match("^169%.254") and ip ~= "-" and not ip:match("^169%.254") then pref_ip = ip end
		-- Pick one byte counter for each client.
		local cur_dl = 0
		local cur_ul = 0
		local is_wifi = false
		local conn_type = "unknown"
		local stat_source = "netfilter"
		if wifi_stats[ml] then
			cur_dl = wifi_stats[ml].tx or 0
			cur_ul = wifi_stats[ml].rx or 0
			is_wifi = true
			conn_type = "wifi"
			stat_source = (cur_dl > 0 or cur_ul > 0) and "wifi_hw" or "netfilter"
		end
		if cur_dl == 0 and cur_ul == 0 and ipt_bytes[ml] then
			cur_dl = ipt_bytes[ml].dl or 0
			cur_ul = ipt_bytes[ml].ul or 0
		end
		if not is_wifi then
			local fp = fdb_ports[ml]
			if fp == "ra0" or fp == "rax0" or (fp and fp:match("^wlan")) then
				is_wifi = true
				conn_type = "wifi"
			elseif fp == "eth1" or (fp and (fp:match("^eth") or fp:match("^lan"))) then
				conn_type = "wired"
			elseif fp then
				conn_type = "lan"
			end
		end

		local port = port_bytes[ml]
		if port then
			cur_dl, cur_ul, stat_source = port.dl, port.ul, port.source
			conn_type, is_wifi = "wired", false
		end

		-- Real-time speed calculation with reconnection/wrap protection
		local dl_speed = 0
		local ul_speed = 0
		local pentry = prev_data[ml]
		local sample_ts = cur_ts
		if pentry and pentry.source == stat_source and pentry.ts > 0 then
			local dt = cur_ts - pentry.ts
			if dt > 0.05 and dt < 60 then
				if cur_dl >= pentry.dl then
					dl_speed = math.floor((cur_dl - pentry.dl) / dt)
				else
					dl_speed = 0
				end
			if cur_ul >= pentry.ul then
					ul_speed = math.floor((cur_ul - pentry.ul) / dt)
				else
					ul_speed = 0
				end
			elseif dt <= 0.05 then
				-- Preserve previous baseline on too-frequent/concurrent queries
				cur_dl = pentry.dl
				cur_ul = pentry.ul
				sample_ts = pentry.ts
			end
		end

		cur_samples[ml] = { dl = cur_dl, ul = cur_ul, ts = sample_ts, source = stat_source }

		-- Cumulative traffic totals (monotonic from database)
		local c_entry = cumulative_db[ml] or { download = 0, upload = 0 }
		local tot_dl = c_entry.download
		local tot_ul = c_entry.upload

		table.insert(devices, {
			mac = ml,
			ip = pref_ip,
			hostname = host,
			download_speed = dl_speed,
			upload_speed = ul_speed,
			total_download = tot_dl,
			total_upload = tot_ul,
			is_wifi = is_wifi,
			conn_type = conn_type,
			stat_source = stat_source:match("^[^@]+")
		})
	end

	-- Save samples to RAM file safely and atomically
	local tmp_file = prev_file .. "." .. nixio.getpid() .. ".tmp"
	local cur_f = io.open(tmp_file, "w")
	if cur_f then
		for ml, s in pairs(cur_samples) do
			cur_f:write(string.format("%s|%.0f|%.0f|%.3f|%s\n", ml, s.dl or 0, s.ul or 0, s.ts or 0, s.source or ""))
		end
		cur_f:close()
		os.rename(tmp_file, prev_file)
	end

	http.write_json({
		success = true,
		devices = devices,
		timestamp = cur_ts
	})
end

function is_randomized_mac(mac)
	if not mac then return false end
	local clean = mac:gsub("[:-]", "")
	local first_byte = tonumber(clean:sub(1, 2), 16)
	if first_byte and (first_byte % 4 >= 2) then
		return true
	end
	return false
end

local function starts_with_brand(h, brand)
	local len = #brand
	if h:sub(1, len) ~= brand then
		return false
	end
	if #h == len then
		return true
	end
	local next_char = h:sub(len + 1, len + 1)
	return next_char:match("[-_%s%d]") ~= nil
end

local function starts_with_subbrand(h, brand, subbrand)
	if not starts_with_brand(h, brand) then return false end
	local rem = h:sub(#brand + 1)
	rem = rem:match("^[-_%s]*(.*)$") or ""
	return starts_with_brand(rem, subbrand)
end

function guess_vendor_by_hostname(hostname)
	if not hostname or hostname == "" or hostname == "Unknown" or hostname == "*" then
		return nil
	end
	local h = hostname:lower()

	-- 1. 小米 Redmi
	if starts_with_brand(h, "redmi") then
		return "小米 Redmi（设备名推测）"
	end

	-- 2. 小米 (Xiaomi / Mi)
	if starts_with_brand(h, "xiaomi") or
	   starts_with_subbrand(h, "mi", "pad") or
	   starts_with_subbrand(h, "mi", "mix") or
	   starts_with_subbrand(h, "mi", "note") or
	   (h:sub(1, 2) == "mi" and h:sub(3):match("^[-_%s]*%d+")) then
		return "小米（设备名推测）"
	end

	-- 3. 荣耀 (Honor)
	if starts_with_brand(h, "honor") then
		return "荣耀（设备名推测）"
	end

	-- 4. 苹果 (iPhone / iPad / MacBook / Apple)
	if starts_with_brand(h, "iphone") or
	   starts_with_brand(h, "ipad") or
	   starts_with_brand(h, "macbook") or
	   starts_with_brand(h, "apple") then
		return "苹果（设备名推测）"
	end

	-- 5. 华为 (Huawei / Mate / Nova)
	if starts_with_brand(h, "huawei") or
	   starts_with_brand(h, "mate") or
	   starts_with_brand(h, "nova") then
		return "华为（设备名推测）"
	end

	-- 6. OPPO / 一加 / Realme
	if starts_with_brand(h, "oppo") then
		return "OPPO（设备名推测）"
	elseif starts_with_brand(h, "oneplus") then
		return "一加（设备名推测）"
	elseif starts_with_brand(h, "realme") then
		return "realme（设备名推测）"
	end

	-- 7. vivo / iQOO
	if starts_with_brand(h, "vivo") then
		return "vivo（设备名推测）"
	elseif starts_with_brand(h, "iqoo") then
		return "iQOO（设备名推测）"
	end

	-- 8. 三星 (Samsung / Galaxy)
	if starts_with_brand(h, "samsung") or starts_with_brand(h, "galaxy") then
		return "三星（设备名推测）"
	end

	return nil
end

function get_connected_devices()
	local devices = {}
	local sys = require("luci.sys")
	local uci = require("luci.model.uci").cursor()
	local nixio = require("nixio")
	local fs = nixio.fs

	local mode = uci:get("clientmanager", "global", "mode") or "blacklist"
	local lan_devs, wan_ips = get_network_topology()

	-- 1. Device aliases
	local aliases = {}
	uci:foreach("clientmanager", "device", function(s)
		if s.mac and s.alias and s.alias ~= "" then
			aliases[s.mac:lower()] = s.alias
		end
	end)

	-- 2. Speed limits
	local limits = {}
	uci:foreach("clientmanager", "limit", function(s)
		if s.mac and s.mac ~= "" then
			limits[s.mac:lower()] = {
				download = tonumber(s.download) or 0,
				upload = tonumber(s.upload) or 0,
				enabled = (s.enabled == "1")
			}
		end
	end)

	-- 3. Blocked / Allowed lists
	local blocked_set = {}
	local blocked_list = uci:get_list("clientmanager", "global", "blocked") or {}
	for _, bmac in ipairs(blocked_list) do
		if bmac and bmac ~= "" then blocked_set[bmac:lower()] = true end
	end

	local allowed_set = {}
	local allowed_list = uci:get_list("clientmanager", "global", "allowed") or {}
	for _, admin in ipairs(uci:get_list("clientmanager", "global", "management_mac") or {}) do
		allowed_set[admin:lower()] = true
	end
	for _, amac in ipairs(allowed_list) do
		if amac and amac ~= "" then allowed_set[amac:lower()] = true end
	end

	-- 4. Traffic database
	local traffic_db = {}
	local tf = io.open("/etc/clientmanager/traffic.db", "r")
	if tf then
		for line in tf:lines() do
			if not line:match("^#") and line:match("%S") then
				local mac, ip, hname, dl, ul = line:match("^([^|]+)|([^|]+)|([^|]+)|(%d+)|(%d+)")
				if mac then
					traffic_db[mac:lower()] = {
						download = tonumber(dl) or 0,
						upload = tonumber(ul) or 0
					}
				end
			end
		end
		tf:close()
	end

	-- 5. Master device map keyed by MAC (ensures 100% deduplication)
	local dev_map = {}

	-- Add from DHCP leases
	local leases_file = sys.exec("cat /tmp/dhcp.leases 2>/dev/null") or ""
	for line in leases_file:gmatch("[^\r\n]+") do
		local timestamp, mac, ip, name, id = line:match("^(%d+)%s+(%S+)%s+(%S+)%s+(%S+)")
		if mac and ip and not wan_ips[ip] then
			local ml = mac:lower()
			dev_map[ml] = {
				mac = ml,
				ip = ip,
				hostname = (name ~= "*" and name) or nil,
				expires = tonumber(timestamp) or 0,
				online = false,
				ipv6 = "-"
			}
		end
	end

	local wlan_list = get_wireless_interfaces()
	local wifi_stas = collect_wifi_stations(wlan_list)
	local fdb_ports = get_bridge_fdb()

	-- Add from Wi-Fi station table
	for ml, sinfo in pairs(wifi_stas) do
		if not dev_map[ml] then
			dev_map[ml] = { mac = ml, online = false, ipv6 = "-", all_ipv6 = {} }
		end
		dev_map[ml].is_wifi = true
		dev_map[ml].conn_type = "wifi"
		dev_map[ml].interface = sinfo.interface
		if sinfo.online then
			dev_map[ml].online = true
		end
	end

	-- Add from IPv4 / IPv6 neighbors on br-lan (robust against iproute2 Linux 6.6 trailing format)
	local neigh_out = sys.exec("ip neigh show dev br-lan 2>/dev/null") or ""
	for line in neigh_out:gmatch("[^\r\n]+") do
		local ip = line:match("^(%S+)")
		local mac = line:match("lladdr%s+([%x:]+)")
		local state = line:match("(%u+)%s*$")
		if mac and ip and #mac == 17 and not wan_ips[ip] then
			local ml = mac:lower()
			if not dev_map[ml] then
				dev_map[ml] = { mac = ml, ip = ip, online = false, ipv6 = "-", all_ipv6 = {} }
			end
			if ip:find(":") then
				if not dev_map[ml].all_ipv6 then dev_map[ml].all_ipv6 = {} end
				table.insert(dev_map[ml].all_ipv6, ip)
				if not dev_map[ml].ipv6 or dev_map[ml].ipv6 == "-" or (ip:match("^[23]") and not dev_map[ml].ipv6:match("^[23]")) then
					dev_map[ml].ipv6 = ip
				end
			else
				if not dev_map[ml].ip or dev_map[ml].ip == "-" or (dev_map[ml].ip:match("^169%.254") and not ip:match("^169%.254")) then
					dev_map[ml].ip = ip
				end
			end
			if state == "REACHABLE" or state == "DELAY" or state == "PROBE" then
				dev_map[ml].online = true
			end
		end
	end

	-- Add from ARP table on br-lan
	local arp_table = sys.exec("cat /proc/net/arp 2>/dev/null") or ""
	for line in arp_table:gmatch("[^\r\n]+") do
		local ip, hw_type, flags, mac, mask, dev = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
		if mac and ip and lan_devs[dev] and not wan_ips[ip] and mac ~= "00:00:00:00:00:00" and #mac == 17 then
			local ml = mac:lower()
			if not dev_map[ml] then
				dev_map[ml] = { mac = ml, ip = ip, online = false, ipv6 = "-", all_ipv6 = {} }
			end
			if not dev_map[ml].ip or dev_map[ml].ip == "-" or (dev_map[ml].ip:match("^169%.254") and not ip:match("^169%.254")) then
				dev_map[ml].ip = ip
			end
			-- Online determination: active in wifi, active in neigh, or verified arp with bridge fdb presence
			if (flags == "0x2" or flags == "0x6") then
				if dev_map[ml].is_wifi or dev_map[ml].online or fdb_ports[ml] then
					dev_map[ml].online = true
				end
			end
		end
	end

	-- Format all devices into list
	for ml, d in pairs(dev_map) do
		local conn_type = d.conn_type or "unknown"
		local is_wifi = d.is_wifi or false
		if wifi_stas[ml] then
			conn_type = "wifi"
			is_wifi = true
			d.interface = wifi_stas[ml].interface or d.interface
		elseif fdb_ports[ml] then
			local fp = fdb_ports[ml]
			if fp == "ra0" or fp == "rax0" or fp:match("^wlan") then
				conn_type = "wifi"
				is_wifi = true
				d.interface = fp
			elseif fp == "eth1" or fp:match("^eth") or fp:match("^lan") then
				conn_type = "wired"
				is_wifi = false
				d.interface = fp
			else
				conn_type = "lan"
				is_wifi = false
				d.interface = fp
			end
		elseif is_wifi then
			conn_type = "wifi"
		end

		local host = aliases[ml] or d.hostname
		if not host and d.ip and d.ip ~= "-" and validate_ip(d.ip) then
			host = sys.exec("nslookup %s 127.0.0.1 2>/dev/null | grep 'name =' | head -1 | awk '{print $4}' | sed 's/\\.$//'" % { d.ip }) or ""
			if host == "" then host = nil end
		end

		local oui = ml:sub(1, 8):gsub(":", "-"):upper()
		local vendor, vendor_is_guess = get_vendor_by_oui(oui, ml, host or d.hostname)

		local is_blocked = false
		if mode == "whitelist" then
			is_blocked = next(allowed_set) ~= nil and not allowed_set[ml]
		else
			is_blocked = blocked_set[ml] or false
		end

		local limit_info = limits[ml]
		local limit_str = "未限速"
		local limit_status = "none"
		if limit_info and (limit_info.download > 0 or limit_info.upload > 0) then
			if limit_info.enabled then
				limit_str = string.format("已生效 (QoS): ↓%dkbps ↑%dkbps", limit_info.download, limit_info.upload)
				limit_status = "active"
			else
				limit_str = string.format("已保存 (未生效): ↓%dkbps ↑%dkbps", limit_info.download, limit_info.upload)
				limit_status = "saved"
			end
		end

		local tdata = traffic_db[ml] or { download = 0, upload = 0 }

		table.insert(devices, {
			mac = ml,
			ip = d.ip or "-",
			ipv6 = d.ipv6 or "-",
			all_ipv6 = d.all_ipv6 or {},
			hostname = host or "Unknown",
			vendor = vendor,
			vendor_is_guess = vendor_is_guess or false,
			interface = d.interface or "br-lan",
			is_wifi = is_wifi,
			conn_type = conn_type,
			online = d.online or false,
			blocked = is_blocked,
			limit_str = limit_str,
			limit_status = limit_status,
			limit_download = limit_info and limit_info.download or 0,
			limit_upload = limit_info and limit_info.upload or 0,
			total_download = tdata.download,
			total_upload = tdata.upload,
			download_speed = 0,
			upload_speed = 0,
			last_seen = d.expires and os.date("%Y-%m-%d %H:%M:%S", d.expires) or "Unknown",
			type = guess_device_type(vendor, host or ""),
			mode = mode
		})
	end

	table.sort(devices, function(a, b)
		if a.online ~= b.online then
			return a.online and not b.online
		end
		if a.blocked ~= b.blocked then
			return not a.blocked
		end
		return (a.ip or "") < (b.ip or "")
	end)

	return devices
end

function get_vendor_by_oui(oui, mac, hostname)
	if is_randomized_mac(mac) then
		local guessed = guess_vendor_by_hostname(hostname)
		if guessed then
			return guessed, true
		end
		return "随机 MAC / 无法可靠判断厂商", false
	end

	local db_path = "/usr/share/clientmanager/oui.txt"
	local fs = require("nixio").fs
	local vendor = nil

	if fs.access(db_path) then
		local f = io.open(db_path, "r")
		if f then
			for line in f:lines() do
				line = line:match("^%s*(.-)%s*$")
				if line ~= "" and line:sub(1, 1) ~= "#" then
					local prefix, v = line:match("^(%S+)%s+(.+)$")
					if prefix == oui then
						vendor = v
						break
					end
				end
			end
			f:close()
		end
	end

	if vendor then
		local brand_map = {
			["Apple"] = "苹果 (Apple)",
			["Huawei"] = "华为 (Huawei)",
			["Xiaomi"] = "小米 (Xiaomi)",
			["Honor"] = "荣耀 (Honor)",
			["Samsung"] = "三星 (Samsung)",
			["OPPO"] = "OPPO",
			["vivo"] = "vivo",
			["Lenovo"] = "联想 (Lenovo)",
			["Intel"] = "英特尔 (Intel)",
			["TP-Link"] = "普联 (TP-Link)",
			["ASUSTek"] = "华硕 (ASUS)",
			["Cisco"] = "思科 (Cisco)",
			["ZTE"] = "中兴 (ZTE)",
			["MediaTek"] = "联发科 (MediaTek)",
			["Espressif"] = "乐鑫 (Espressif)",
			["Tuya"] = "涂鸦智能 (Tuya)",
			["Realtek"] = "瑞昱 (Realtek)",
			["VMware"] = "VMware",
			["Tenda"] = "腾达 (Tenda)",
			["Mercusys"] = "水星 (MERCUSYS)",
			["H3C"] = "新华三 (H3C)"
		}
		for k, v in pairs(brand_map) do
			if vendor:lower():find(k:lower(), 1, true) then
				return v, false
			end
		end
		return vendor, false
	end

	return "未知厂商", false
end

function guess_device_type(vendor, hostname)
	vendor = vendor or ""
	hostname = hostname or ""

	local v = vendor:lower()
	local h = hostname:lower()

	if h:match("iphone") or h:match("android") or h:match("galaxy") or h:match("pixel") or h:match("huawei") or h:match("redmi") or h:match("al00") or h:match("an00") then
		return "手机 (Mobile)"
	end
	if h:match("ipad") or h:match("tablet") or h:match("pad") then
		return "平板 (Tablet)"
	end
	if h:match("tv") or h:match("roku") or h:match("chromecast") or h:match("box") then
		return "电视/盒子 (TV)"
	end
	if h:match("nas") or h:match("server") then
		return "服务器 (Server/NAS)"
	end
	if v:match("apple") then
		return "苹果设备"
	end
	if v:match("huawei") or v:match("xiaomi") or v:match("samsung") or v:match("oppo") or v:match("vivo") then
		return "移动设备"
	end
	if v:match("intel") then
		return "电脑 (PC)"
	end

	return "终端设备"
end

function get_traffic_statistics()
	local sys = require("luci.sys")
	local result = sys.exec("/usr/libexec/clientmanager-traffic.sh stats json 2>/dev/null") or ""

	if result == "" then
		return { devices = {} }
	end

	local json = require("luci.jsonc")
	local data = json.parse(result)

	if not data or not data.devices then
		return { devices = {} }
	end

	return data
end

function log_event(event_type, mac, name)
	local log_dir = "/etc/clientmanager"
	local log_file = log_dir .. "/events.log"

	require("nixio").fs.mkdir(log_dir)

	local f = io.open(log_file, "a")
	if f then
		f:write(string.format("%s|%s|%s|%s\n",
			os.date("%Y-%m-%d %H:%M:%S"),
			event_type,
			mac or "",
			name or ""))
		f:close()
	end
end

function read_connection_history(mac, limit)
	local sys = require("luci.sys")
	local history = {}
	local history_file = "/etc/clientmanager/events.log"

	if not nixio.fs.access(history_file) then
		return history
	end

	limit = limit or 50

	local f = io.open(history_file, "r")
	if not f then return history end

	local lines = {}
	for line in f:lines() do
		table.insert(lines, line)
	end
	f:close()

	local start_idx = math.max(1, #lines - limit + 1)
	for i = start_idx, #lines do
		local line = lines[i]
		local timestamp, event, entry_mac, name = line:match("^([^|]+)|([^|]+)|([^|]+)|(.*)$")
		if timestamp then
			if not mac or (entry_mac and entry_mac:lower() == mac:lower()) then
				table.insert(history, {
					timestamp = timestamp,
					event = event,
					mac = entry_mac or "",
					name = name or ""
				})
			end
		end
	end

	return history
end

function validate_mac(mac)
	if not mac then return false end
	return mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil
end

function validate_ip(ip)
	if not ip then return false end
	local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then return false end
	a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
	return a and b and c and d and
		a >= 0 and a <= 255 and
		b >= 0 and b <= 255 and
		c >= 0 and c <= 255 and
		d >= 0 and d <= 255
end

function mac_quote(mac)
	return "'" .. mac:gsub("'", "'\\''") .. "'"
end
