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
	luci.template.render("clientmanager/overview", {
		devices = devices,
		total_devices = #devices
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
	luci.http.write_json({
		success = true,
		devices = devices,
		total = #devices
	})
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

	-- Protection for management computer and gateways
	local mac_upper = mac:upper()
	if mac_upper == "A0:36:BC:D2:36:0F" then
		http.write_json({ success = false, error = "Cannot block management computer (A0:36:BC:D2:36:0F)" })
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

	local mac = http.formvalue("mac")
	local download = http.formvalue("download") or "0"
	local upload = http.formvalue("upload") or "0"

	if not mac or not validate_mac(mac) then
		http.write_json({ success = false, error = "Invalid MAC address" })
		return
	end

	if not download:match("^%d+$") or not upload:match("^%d+$") then
		http.write_json({ success = false, error = "Invalid speed value" })
		return
	end

	local sys = require("luci.sys")
	local result = sys.exec("/usr/libexec/clientmanager-speedlimit.sh %s %s %s 2>&1" % {
		mac_quote(mac), download, upload
	})
	local success = (result:find("applied") ~= nil or result:find("removed") ~= nil)

	http.write_json({
		success = success,
		message = success and "Speed limit saved" or "Failed to save speed limit"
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
				http.write(string.format('%s,%s,%s,%s,%d,%d,%d,%s\n',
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

function api_realtime_speed()
	local http = require("luci.http")
	http.prepare_content("application/json")

	local sys = require("luci.sys")
	local result = sys.exec("/usr/libexec/clientmanager-traffic.sh realtime 2>/dev/null") or ""

	local devices = {}
	local timestamp = os.time()
	if result ~= "" then
		local json = require("luci.jsonc")
		local data = json.parse(result)
		if data and data.devices then
			devices = data.devices
		end
		if data and data.timestamp then
			timestamp = data.timestamp
		end
	end

	http.write_json({
		success = true,
		devices = devices,
		timestamp = timestamp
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

function get_connected_devices()
	local devices = {}
	local sys = require("luci.sys")
	local uci = require("luci.model.uci").cursor()

	local mode = uci:get("clientmanager", "global", "mode") or "blacklist"

	-- 1. DHCP leases
	local leases_file = sys.exec("cat /tmp/dhcp.leases 2>/dev/null") or ""
	local dhcp_leases = {}
	for line in leases_file:gmatch("[^\r\n]+") do
		local timestamp, mac, ip, name, id = line:match("^(%d+) (%S+) (%S+) (%S+) (%S+)")
		if mac and ip then
			dhcp_leases[mac:lower()] = {
				ip = ip,
				name = (name ~= "*" and name) or nil,
				expires = tonumber(timestamp) or 0
			}
		end
	end

	-- 2. IPv6 neighbors
	local ipv6_neighs = {}
	local neigh_out = sys.exec("ip -6 neigh show dev br-lan 2>/dev/null") or ""
	for line in neigh_out:gmatch("[^\r\n]+") do
		if not line:find("FAILED") then
			local ip6, mac = line:match("^(%S+)%s+.*lladdr%s+(%S+)")
			if ip6 and mac then
				local mac_l = mac:lower()
				-- Prefer global unicast over link-local
				if not ipv6_neighs[mac_l] or (ip6:match("^[23]") and not ipv6_neighs[mac_l]:match("^[23]")) then
					ipv6_neighs[mac_l] = ip6
				end
			end
		end
	end

	-- 3. Device aliases
	local aliases = {}
	uci:foreach("clientmanager", "device", function(s)
		if s.mac and s.alias and s.alias ~= "" then
			aliases[s.mac:lower()] = s.alias
		end
	end)

	-- 4. Speed limits
	local limits = {}
	uci:foreach("clientmanager", "limit", function(s)
		if s.mac and s.mac ~= "" then
			limits[s.mac:lower()] = {
				download = tonumber(s.download) or 0,
				upload = tonumber(s.upload) or 0
			}
		end
	end)

	-- 5. Blocked / Allowed lists
	local blocked_set = {}
	local blocked_list = uci:get_list("clientmanager", "global", "blocked") or {}
	for _, bmac in ipairs(blocked_list) do
		if bmac and bmac ~= "" then
			blocked_set[bmac:lower()] = true
		end
	end

	local allowed_set = {}
	local allowed_list = uci:get_list("clientmanager", "global", "allowed") or {}
	for _, amac in ipairs(allowed_list) do
		if amac and amac ~= "" then
			allowed_set[amac:lower()] = true
		end
	end

	-- 6. Traffic database
	local traffic_db = {}
	local tf = io.open("/etc/clientmanager/traffic.db", "r")
	if tf then
		for line in tf:lines() do
			if not line:match("^#") and line:match("%S") then
				local mac, ip, hname, dl, ul = line:match("^(%S+)|(%S+)|(%S+)|(%d+)|(%d+)")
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

	-- 7. Parse ARP table
	local arp_table = sys.exec("cat /proc/net/arp 2>/dev/null") or ""

	for line in arp_table:gmatch("[^\r\n]+") do
		local ip, hw_type, flags, mac, mask, device = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
		if mac and mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and mac ~= "00:00:00:00:00:00" then
			local mac_lower = mac:lower()
			local dhcp_info = dhcp_leases[mac_lower] or {}

			local is_online = (flags == "0x2" or flags == "0x6")

			local hostname = aliases[mac_lower] or dhcp_info.name
			if not hostname then
				if validate_ip(ip) then
					hostname = sys.exec("nslookup %s 127.0.0.1 2>/dev/null | grep 'name =' | head -1 | awk '{print $4}' | sed 's/\\.$//'" % { ip }) or ""
					if hostname == "" then hostname = nil end
				end
			end

			local oui = mac:sub(1, 8):gsub(":", "-"):upper()
			local vendor = get_vendor_by_oui(oui, mac_lower)

			local is_blocked = false
			if mode == "whitelist" then
				is_blocked = not allowed_set[mac_lower]
			else
				is_blocked = blocked_set[mac_lower] or false
			end

			local limit_info = limits[mac_lower]
			local limit_str = "未限速"
			if limit_info and (limit_info.download > 0 or limit_info.upload > 0) then
				limit_str = string.format("限速: ↓%dkbps ↑%dkbps", limit_info.download, limit_info.upload)
			end

			local tdata = traffic_db[mac_lower] or { download = 0, upload = 0 }
			local ipv6_addr = ipv6_neighs[mac_lower] or "-"

			table.insert(devices, {
				mac = mac_lower,
				ip = ip,
				ipv6 = ipv6_addr,
				hostname = hostname or "Unknown",
				vendor = vendor,
				interface = device or "br-lan",
				online = is_online,
				blocked = is_blocked,
				limit_str = limit_str,
				total_download = tdata.download,
				total_upload = tdata.upload,
				download_speed = 0,
				upload_speed = 0,
				last_seen = dhcp_info.expires and os.date("%Y-%m-%d %H:%M:%S", dhcp_info.expires) or "Unknown",
				type = guess_device_type(vendor, hostname or ""),
				mode = mode
			})
		end
	end

	table.sort(devices, function(a, b)
		if a.online ~= b.online then
			return a.online and not b.online
		end
		if a.blocked ~= b.blocked then
			return not a.blocked
		end
		return a.ip < b.ip
	end)

	return devices
end

function get_vendor_by_oui(oui, mac)
	if is_randomized_mac(mac) then
		return "随机 MAC / 无法可靠判断厂商"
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
				return v
			end
		end
		return vendor
	end

	return "未知厂商"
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
		local timestamp, event, entry_mac, name = line:match("^(%S+ %S+)|(%S+)|(%S+)|(.*)$")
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
