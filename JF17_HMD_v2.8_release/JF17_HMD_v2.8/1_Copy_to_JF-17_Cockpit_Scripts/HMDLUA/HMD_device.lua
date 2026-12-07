-- HMDLUA / HMD_device.lua
-- JF-17 helmet-mounted display, pure Lua. Runs as an avLuaDevice (id devices.HMDBOX).
--
--   * toggles on the AAP "HMD" button (reads the button's animation argument, so the C++ AAP device is untouched)
--   * reads flight data from get_base_data()
--   * optionally receives head direction from the Export hook (HMDBridge.lua) over UDP loopback
--   * publishes everything as HMDL_* parameters; the indicator page (HMD_page.lua) only draws them
--
-- Nothing in here is allowed to throw: update() is wrapped in pcall and reports a given error once.

local dev = GetSelf()
local update_time_step = 0.02
make_default_activity(update_time_step)

---------------------------------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------------------------------
local function say(msg)
    pcall(function() log.write("HMDLUA", log.INFO, msg) end)
end

local function now()
    local ok, t = pcall(get_model_time)
    if ok and type(t) == "number" then return t end
    return 0
end

local CFG = {}
do
    local ok, res = pcall(dofile, LockOn_Options.script_path .. "HMDLUA/HMD_config.lua")
    if ok and type(res) == "table" then
        CFG = res
    else
        say("HMD_config.lua could not be loaded, using built-in defaults: " .. tostring(res))
    end
end

local function c(key, default)
    local v = CFG[key]
    if v == nil then return default end
    return v
end

local MS_TO_KT, M_TO_FT = 1.943844, 3.28084
local DEG, RAD = 180.0 / math.pi, math.pi / 180.0

---------------------------------------------------------------------------------------------------
-- parameters (the indicator page reads these by name)
---------------------------------------------------------------------------------------------------
local params, last = {}, {}
local function P(name)
    local h = params[name]
    if not h then
        h = get_param_handle(name)
        params[name] = h
    end
    return h
end
local function setp(name, value)
    if last[name] ~= value then          -- skip redundant writes
        last[name] = value
        P(name):set(value)
    end
end

local SLOTS = 7   -- heading tape slots, every 5 degrees: s = -3 .. +3

---------------------------------------------------------------------------------------------------
-- state
---------------------------------------------------------------------------------------------------
local clock = 0.0
local hmd_on, hid = false, false
local btn_prev = 0
local on_time = 0.0
local lamp_state = nil
local errors_seen = {}
local report_done = false
local next_stat = 10.0

local bd = nil                      -- get_base_data() object
local base_methods_missing = {}

---------------------------------------------------------------------------------------------------
-- flight data from get_base_data()
---------------------------------------------------------------------------------------------------
local function base(name)
    if bd == nil then
        local ok, v = pcall(get_base_data)
        if ok then bd = v else bd = false end
    end
    if not bd then return nil end
    local ok, f = pcall(function() return bd[name] end)
    if not ok or type(f) ~= "function" then
        base_methods_missing[name] = true
        return nil
    end
    local ok2, v = pcall(f)
    if ok2 and type(v) == "number" then return v end
    return nil
end

---------------------------------------------------------------------------------------------------
-- head data (optional): native Export function, or UDP from HMDBridge.lua
---------------------------------------------------------------------------------------------------
local head = { valid = false, src = "none", rec = nil, last_rx = -1e9, packets = 0, age = 0 }
local udp, socket_state = nil, "untried"      -- "untried" | "ok" | "failed"
local next_socket_try = 0.0

local function open_socket()
    local ok, res = pcall(function()
        package.path  = package.path  .. ";" .. lfs.currentdir() .. "/LuaSocket/?.lua"
        package.cpath = package.cpath .. ";" .. lfs.currentdir() .. "/LuaSocket/?.dll"
        local socket = require("socket")
        local u = socket.udp()
        u:settimeout(0)
        local okb, errb = u:setsockname("127.0.0.1", c("bridge_port", 7790))
        if not okb then
            u:close()
            error("bind failed: " .. tostring(errb))
        end
        return u
    end)
    if ok and res then
        udp, socket_state = res, "ok"
        say("UDP head-data socket open on 127.0.0.1:" .. tostring(c("bridge_port", 7790)))
    else
        udp, socket_state = nil, "failed"
        say("UDP head-data socket not available: " .. tostring(res))
    end
end

local function parse_packet(s)
    local n, v = 0, {}
    for w in s:gmatch("%S+") do
        n = n + 1
        v[n] = tonumber(w)
        if not v[n] then return nil end
    end
    if n < 12 then return nil end
    local function g(i) return v[i] or 0 end
    return {
        frame = v[1], t = v[2],
        fx = v[3], fy = v[4], fz = v[5],
        ux = v[6], uy = v[7], uz = v[8],
        rx = v[9], ry = v[10], rz = v[11],
        hd = v[12],
        pitch = v[13], bank = v[14],
        dist = v[15], agl = v[16],
        lk = g(17), lkx = g(18), lky = g(19), lkz = g(20), lkr = g(21),    -- locked aircraft (world direction)
        ms = g(22), msx = g(23), msy = g(24), msz = g(25), msr = g(26),    -- incoming missile
        sp = g(27), spx = g(28), spy = g(29), spz = g(30), spr = g(31),    -- active steerpoint
    }
end

local function native_head()
    if type(LoGetCameraPosition) ~= "function" then return nil end
    local ok, cp = pcall(LoGetCameraPosition)
    if not ok or type(cp) ~= "table" or not cp.x then return nil end
    return { frame = 0, t = now(),
             fx = cp.x.x, fy = cp.x.y, fz = cp.x.z,
             ux = cp.y.x, uy = cp.y.y, uz = cp.y.z,
             rx = cp.z.x, ry = cp.z.y, rz = cp.z.z,
             hd = nil, pitch = nil, bank = nil, dist = nil }
end

local function poll_head()
    local rec = native_head()
    if rec then
        head.src = "native"
        head.last_rx = clock
        head.rec = rec
        head.packets = head.packets + 1
    else
        if socket_state == "untried" or (socket_state == "failed" and clock >= next_socket_try) then
            open_socket()
            next_socket_try = clock + 2.0
        end
        if udp then
            local newest
            for _ = 1, 64 do
                local d = udp:receive()
                if not d then break end
                local r = parse_packet(d)
                if r then newest = r end
            end
            if newest then
                head.src = "udp"
                head.last_rx = clock
                head.rec = newest
                head.packets = head.packets + 1
            end
        end
    end

    local rec2 = head.rec
    local was_valid = head.valid
    head.valid = false
    if rec2 and (clock - head.last_rx) <= c("stale_s", 0.5) then
        head.age = now() - (rec2.t or 0)
        local in_cockpit = (rec2.dist == nil) or (rec2.dist < 0) or (rec2.dist <= c("cockpit_max_dist", 7.0))
        local len = math.sqrt(rec2.fx * rec2.fx + rec2.fy * rec2.fy + rec2.fz * rec2.fz)
        if in_cockpit and len > 0.5 then head.valid = true end
    end
    if head.valid ~= was_valid and (head.flips or 0) < 60 then
        head.flips = (head.flips or 0) + 1
        say(string.format("head data %s: t=%.1f src=%s dist=%s since_rx=%.2f",
            head.valid and "VALID" or "LOST", clock, head.src, tostring(rec2 and rec2.dist), clock - head.last_rx))
    end
end

-- head direction relative to the jet's nose (needs aircraft attitude): yaw right+, pitch up+, degrees
local function head_vs_nose()
    local r = head.rec
    if not (head.valid and r and r.hd and r.pitch and r.bank) then return nil end
    local h, p, b = r.hd, r.pitch, r.bank * c("bank_sign", 1)
    local ch, sh = math.cos(h), math.sin(h)
    local cp, sp = math.cos(p), math.sin(p)
    local cb, sb = math.cos(b), math.sin(b)
    local f  = { cp * ch, sp, cp * sh }
    local r0 = { -sh, 0.0, ch }
    local u0 = { -sp * ch, cp, -sp * sh }
    local rr, uu = {}, {}
    for i = 1, 3 do
        rr[i] = r0[i] * cb - u0[i] * sb
        uu[i] = u0[i] * cb + r0[i] * sb
    end
    local cam = { r.fx, r.fy, r.fz }
    local af, ar, au = 0, 0, 0
    for i = 1, 3 do
        af = af + cam[i] * f[i]
        ar = ar + cam[i] * rr[i]
        au = au + cam[i] * uu[i]
    end
    local yaw   = math.atan2(ar, af) * DEG
    local pitch = math.asin(math.max(-1.0, math.min(1.0, au))) * DEG
    return yaw, pitch
end

---------------------------------------------------------------------------------------------------
-- automatic blanking by head direction (zones ported from the earlier overlay prototype)
---------------------------------------------------------------------------------------------------
local function edge_pitches_at(poly, yaw)
    local ys, n = {}, #poly
    for i = 1, n do
        local x1, y1 = poly[i][1], poly[i][2]
        local j = (i % n) + 1
        local x2, y2 = poly[j][1], poly[j][2]
        if x1 == x2 then
            if math.abs(yaw - x1) < 1e-9 then ys[#ys + 1] = y1; ys[#ys + 1] = y2 end
        elseif math.min(x1, x2) <= yaw and yaw <= math.max(x1, x2) then
            ys[#ys + 1] = y1 + (yaw - x1) * (y2 - y1) / (x2 - x1)
        end
    end
    return ys
end

local function mfd_hit(yaw, pit, poly, hidden_now)
    local lo, hi = 1e9, -1e9
    for i = 1, #poly do
        lo = math.min(lo, poly[i][1]); hi = math.max(hi, poly[i][1])
    end
    local m = hidden_now and c("hyst_deg", 2.0) or 0.0
    if not (lo - m <= yaw and yaw <= hi + m) then return nil end
    local ys = edge_pitches_at(poly, math.min(math.max(yaw, lo), hi))
    if #ys == 0 then return nil end
    local top, bottom = -1e9, 1e9
    for i = 1, #ys do top = math.max(top, ys[i]); bottom = math.min(bottom, ys[i]) end
    if c("mfd_extend_down", true) then
        if pit < top + m then return (pit >= bottom) and "MFD" or "DOWN" end
    elseif bottom - m <= pit and pit <= top + m then
        return "MFD"
    end
    return nil
end

local zone = "OUT"
local blank_logged = 0
local function update_blanking()
    if (not c("autoblank", true)) or c("calibrate", false) then hid = false; zone = "OFF"; return end
    local yaw, pit = head_vs_nose()
    if not yaw then hid = false; zone = "NOHEAD"; return end

    local hy = c("hyst_deg", 2.0)
    local m = hid and hy or -hy
    local hud  = c("hide_looking_at_hud", true) and math.abs(yaw) < c("hud_yaw_half", 12.0) + m
                 and pit < c("hud_pitch_max", 14.0) + m
    local down = c("hide_looking_down", true) and pit < c("down_pitch", -22.0) + m
    local mfd
    if c("hide_mfd_zones", true) then
        local zones = c("mfd_zones", {})
        for _, poly in pairs(zones) do
            local r = mfd_hit(yaw, pit, poly, hid)
            if r and (mfd == nil or r == "MFD") then mfd = r end
        end
    end
    local was_hid = hid
    hid = (hud or down or mfd) and true or false
    zone = hud and "HUD" or (mfd or (down and "DOWN" or "OUT"))
    if hid ~= was_hid and (blank_logged or 0) < 60 then
        blank_logged = (blank_logged or 0) + 1
        say(string.format("HMD %s: zone=%s head yaw=%.1f pitch=%.1f (relative to nose)", hid and "BLANKED" or "SHOWN", zone, yaw, pit))
    end
end

---------------------------------------------------------------------------------------------------
-- what the jet shows on its own displays (list_indication; no Export needed, works on any server)
---------------------------------------------------------------------------------------------------
local DISP = { ok = false, lock = false, rng = nil, vc = nil, msl_t = -1e9,
               stp_num = nil, stp_brg = nil, stp_nm = nil, rwr_t = {}, rwr_n = 0 }
local next_disp = 0.0
local DSEP = "\n-----------------------------------------\n"

local function parse_display(text)
    local map = {}
    if type(text) ~= "string" then return map end
    local s, idx = "\n" .. text, 1
    while true do
        local a, b = s:find(DSEP, idx, true)
        local chunk = s:sub(idx, (a and a - 1) or #s)
        if #chunk > 0 then
            local lines = {}
            for line in (chunk .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
            local name = lines[1]
            if name and name ~= "" then
                local vals = {}
                for i = 2, #lines do
                    if lines[i]:find("^children are") then break end
                    if lines[i] ~= "" then vals[#vals + 1] = lines[i] end
                end
                map[name] = table.concat(vals, "|")
            end
        end
        if not a then break end
        idx = b + 1
    end
    return map
end

local function read_displays()
    if type(list_indication) ~= "function" then DISP.ok = false; return end

    local okh, text = pcall(list_indication, c("display_hud", 2))
    if okh and type(text) == "string" then
        local hud = parse_display(text)
        DISP.ok = true
        DISP.lock = hud["hpt_designator"] ~= nil
        local rng, vc, num, msl
        for _, v in pairs(hud) do
            if not rng then
                local r = v:match("^%s*RNG%s+([%d%.]+)%s+NM")
                if r then rng = tonumber(r) end
            end
            if not vc then
                local k = v:match("^%s*([%+%-]%d+)%s+KTS")
                if k then vc = tonumber(k) end
            end
            if v:match("^%s*MSL LCH%s*$") then msl = true end
            local n = v:match("^%a(%d%d) [%d%.]+$")
            if n then num = tonumber(n) end
        end
        DISP.rng, DISP.vc, DISP.stp_num = rng, vc, num
        if msl then DISP.msl_t = clock end
    end

    local oks, text2 = pcall(list_indication, c("display_hsd", 10))
    if oks and type(text2) == "string" then
        local hsd = parse_display(text2)
        DISP.stp_nm, DISP.stp_brg = nil, nil
        local rt = hsd["route_text_poly"]
        if rt then
            local d, b = rt:match("([%d%.]+)%s*NM|(%d+)")
            if d and b then DISP.stp_nm, DISP.stp_brg = tonumber(d), tonumber(b) end
        end
        for name in pairs(hsd) do
            local i = name:match("^rwr_contact_(%d+)_%d+$")
            if i then DISP.rwr_t[i] = clock end
        end
        local n = 0
        for _, t in pairs(DISP.rwr_t) do
            if clock - t <= 2.5 then n = n + 1 end
        end
        DISP.rwr_n = n
    end
end

---------------------------------------------------------------------------------------------------
-- world directions -> position in the head's view (milliradians)
---------------------------------------------------------------------------------------------------
local dbg = {}

-- Projects a world direction into the head's view. Publishes HMDL_<pfx>V/X/Y (the box) unless nopub, and returns the
-- geometry { xc, yc, zc, mx, my } (nil when there is no usable head or target data) so the caller can decide about
-- pointers. The box is drawn wherever the target really is, out to box_far_mrad; the screen clips what is off-screen,
-- so the box can never vanish while the target is still in view.
local function track(pfx, flag, dx, dy, dz, nopub)
    local rec = head.rec
    local vis, x, y = 0, 9999, 9999
    local g = nil
    if head.valid and rec and flag and flag > 0.5 then
        local xc = dx * rec.rx + dy * rec.ry + dz * rec.rz        -- right
        local yc = dx * rec.ux + dy * rec.uy + dz * rec.uz        -- up
        local zc = dx * rec.fx + dy * rec.fy + dz * rec.fz        -- forward
        local mx, my
        if zc > 0.05 then
            if c("projection", "tan") == "tan" then
                mx, my = 1000 * xc / zc, 1000 * yc / zc
            else
                mx, my = 1000 * math.atan2(xc, zc), 1000 * math.atan2(yc, zc)
            end
            local sc = c("unit_scale", 1.0)                       -- indicator units per real milliradian
            mx, my = mx * sc, my * sc
        end
        g = { xc = xc, yc = yc, zc = zc, mx = mx, my = my }
        local lim = c("box_far_mrad", 1200)
        if mx and math.abs(mx) <= lim and math.abs(my) <= lim then
            vis, x, y = 1, mx, my
        end
        if c("debug_log", true) then
            local d = dbg[pfx]
            if not d then d = { n = 0, t = -1e9 }; dbg[pfx] = d end
            if d.n < 40 and clock - d.t >= 2.0 then
                d.t, d.n = clock, d.n + 1
                say(string.format("proj %s: right=%.3f up=%.3f fwd=%.3f -> mx=%s my=%s vis=%d | head fwd=%.3f,%.3f,%.3f",
                    pfx, xc, yc, zc, mx and string.format("%.1f", mx) or "-", my and string.format("%.1f", my) or "-",
                    vis, rec.fx, rec.fy, rec.fz))
            end
        end
    end
    if not nopub then
        setp("HMDL_" .. pfx .. "V", vis)
        setp("HMDL_" .. pfx .. "X", x)
        setp("HMDL_" .. pfx .. "Y", y)
    end
    return g
end

-- pointer direction: 1..24 in 15 degree steps, 1 = right, 7 = up (angle of the target around the view centre)
local function ring_index(xc, yc)
    local a = math.atan2(yc, xc) * DEG
    if a < 0 then a = a + 360 end
    return (math.floor(a / 15 + 0.5) % 24) + 1
end

-- is the target outside the visible window? (hysteresis: leaving at the edge, coming back a little inside it)
local function outside_window(g, was_out)
    if not g then return false end
    if not g.mx then return true end                              -- behind the head
    local m = was_out and c("fov_hysteresis", 0.92) or 1.0
    return math.abs(g.mx) > c("fov_half_x_mrad", 300) * m or math.abs(g.my) > c("fov_half_y_mrad", 165) * m
end

---------------------------------------------------------------------------------------------------
-- cockpit inputs
---------------------------------------------------------------------------------------------------
local function arg(n)
    local ok, v = pcall(get_cockpit_draw_argument_value, n)
    if ok and type(v) == "number" then return v end
    return nil
end

local function powered()
    local list = c("power_args", {904})
    if #list == 0 then return true end
    for i = 1, #list do
        local v = arg(list[i])
        if v and v > 0.5 then return true end
    end
    return false
end

local btn_base, btn_logged = nil, 0
local function handle_button()
    local v = arg(c("button_arg", 915))
    if v == nil then return end
    if btn_base == nil then                 -- first sample = resting value, never a press
        btn_base = v
        btn_prev = v
        say("button arg " .. tostring(c("button_arg", 915)) .. " resting value = " .. tostring(v))
        return
    end
    -- a press is a move away from the resting value (works whichever polarity the button has)
    local pressed = math.abs(v - btn_base) > 0.5
    local was     = math.abs(btn_prev - btn_base) > 0.5
    if v ~= btn_prev and btn_logged < 20 then
        btn_logged = btn_logged + 1
        say("button arg changed " .. tostring(btn_prev) .. " -> " .. tostring(v))
    end
    btn_prev = v
    if pressed and not was then
        if not hmd_on then
            if powered() then
                hmd_on = true
                on_time = clock
                say("HMD ON (button)")
            else
                say("HMD button pressed but power check failed (power_args = {" ..
                    table.concat(c("power_args", {904}), ",") ..
                    "}, first value " .. tostring(arg((c("power_args", {904}))[1] or 904)) ..
                    "). Set power_args = {} in HMD_config.lua to switch the check off.")
            end
        else
            hmd_on = false
            say("HMD OFF (button)")
        end
    end
    if hmd_on and not powered() then
        hmd_on = false
        say("HMD OFF (power lost)")
    end
end

---------------------------------------------------------------------------------------------------
-- outputs
---------------------------------------------------------------------------------------------------
local function fmt_int(v)
    if v == nil then return "---" end
    return string.format("%d", math.floor(v + 0.5))
end

local function wrap360(d)
    d = d % 360
    if d < 0 then d = d + 360 end
    return d
end

-- NOTE: every parameter the page prints is a NUMBER. text_using_parameter feeds the number through a
-- printf-style format; a string parameter with a %s format crashes DCS. Words are static elements in the
-- page that are shown/hidden by small integer "selector" parameters.
-- the jet's own nose heading in degrees, never the head direction. Prefers the Export value (LoGetSelfData.Heading,
-- same source the head maths already relies on), falls back to get_base_data().getHeading.
local function aircraft_heading()
    local r = head.rec
    if r and r.hd and (clock - head.last_rx) <= c("stale_s", 0.5) then return wrap360(r.hd * DEG), 1 end
    local h = base("getHeading")
    -- measured in game (dcs.log): getHeading is mirrored, base + Export heading = 360 exactly, so un-mirror it
    if h ~= nil then return wrap360(360 - h * DEG), 2 end
    return nil, 0
end

local lock_was_out = false

-- switch-on brightness, F-16 style: starts very dim and brightens while flickering (irregular dropouts and quick
-- flashes) that die away as it warms up, then holds full brightness. Deterministic, restarts at every switch-on.
local function brightness()
    if not c("startup_fade", true) then return 1 end
    local ramp = c("startup_ramp_s", 4.0)
    if ramp <= 0 then return 1 end
    local t = clock - on_time
    local u = t / ramp
    if u >= 1 then return 1 end
    if u < 0 then u = 0 end
    local d = c("startup_dim", 0.06)
    local base = d + (1 - d) * (u * u * (3 - 2 * u))              -- steady underlying rise
    local s = math.sin(t * 23.0) + math.sin(t * 37.7 + 1.3) + 0.5 * math.sin(t * 11.1 + 0.4)
    local k = 1 - u                                               -- flicker strength: strong at first, gone at the end
    if s > 0.8 then
        return base * (1 - 0.85 * k)                              -- dropout
    elseif s < -0.8 then
        return math.min(1, base + 0.55 * k)                       -- quick flash up
    end
    return base
end

local function publish()
    local show = hmd_on and (not hid)
    setp("HMDL_BRT", hmd_on and brightness() or c("startup_dim", 0.06))   -- set before SHOW so the first frame is already dim
    setp("HMDL_SHOW", show and 1 or 0)
    if not show then return end

    local ias = base("getIndicatedAirSpeed")
    local alt = base("getBarometricAltitude")
    local g   = base("getVerticalAcceleration")
    setp("HMDL_CAS",  ias and math.floor(ias * MS_TO_KT + 0.5) or 0)
    setp("HMDL_CASV", ias and 1 or 0)
    setp("HMDL_ALT",  alt and math.floor(alt * M_TO_FT + 0.5) or 0)
    setp("HMDL_ALTV", alt and 1 or 0)
    setp("HMDL_G",    g and (g * c("g_scale", 1.0)) or 0)
    setp("HMDL_GV",   g and 1 or 0)

    local arm = arg(c("master_arm_arg", 509))
    local armv = 0
    if arm then
        if math.abs(arm - c("arm_value", 1.0)) < 0.3 then armv = 1
        elseif math.abs(arm - c("sim_value", -1.0)) < 0.3 then armv = 2 end
    end
    setp("HMDL_ARMV", armv)

    -- aircraft (nose) heading: shown at the top, independent of where the head looks
    local ahdg, asrc = aircraft_heading()
    if ahdg then
        setp("HMDL_AHDG", math.floor(ahdg + 0.5) % 360)
        setp("HMDL_AHV", 1)
    else
        setp("HMDL_AHV", 0)
    end

    -- heading scale: head line of sight when head data is live, otherwise aircraft heading
    local hdg, srcv = nil, 0
    local r = head.rec
    if head.valid then
        hdg = wrap360(math.atan2(r.fz, r.fx) * DEG)
        srcv = 1                                   -- LOS (head)
    elseif ahdg then
        hdg = ahdg
        srcv = 2                                   -- ACFT
    end
    setp("HMDL_SRCV", srcv)
    if hdg then
        setp("HMDL_HDG",  math.floor(hdg + 0.5) % 360)
        setp("HMDL_HDGV", 1)
        local base5 = math.floor(hdg / 5.0) * 5
        local k = c("tape_mrad_per_deg", 5.6)
        for i = 1, SLOTS do
            local tick = base5 + 5 * (i - 4)
            setp("HMDL_HX" .. i, (tick - hdg) * k)
            setp("HMDL_HL" .. i, (tick % 10 == 0) and 1 or 0)
            setp("HMDL_HT" .. i, math.floor(wrap360(tick) + 0.5) % 360)
        end
    else
        setp("HMDL_HDGV", 0)
        for i = 1, SLOTS do
            setp("HMDL_HX" .. i, 9999)
            setp("HMDL_HL" .. i, 0)
            setp("HMDL_HT" .. i, 0)
        end
    end

    -- jet display data
    setp("HMDL_LKD",  DISP.lock and 1 or 0)
    setp("HMDL_LRNG", DISP.rng or 0)
    setp("HMDL_LRV",  (DISP.lock and DISP.rng) and 1 or 0)
    local warn = (clock - DISP.msl_t) <= 2.5
    setp("HMDL_MSLW", (warn and (math.floor(clock * 4) % 2 == 0)) and 1 or 0)
    setp("HMDL_RWRN", DISP.rwr_n)
    setp("HMDL_SPNUM", DISP.stp_num or 0)
    setp("HMDL_SPNV",  DISP.stp_num and 1 or 0)

    -- steerpoint marker on the heading scale (bearing only: needs no Export data)
    local tv, tx = 0, 9999
    if hdg and DISP.stp_brg then
        local dd = ((DISP.stp_brg - hdg + 540) % 360) - 180
        local xx = dd * c("tape_mrad_per_deg", 5.6)
        if math.abs(xx) <= c("tape_mrad_per_deg", 5.6) * 15.2 then tv, tx = 1, xx end
    end
    setp("HMDL_SPTV", tv)
    setp("HMDL_SPTX", tx)

    -- conformal markers (need head data + the Export bridge)
    local r = head.rec
    local gl
    if r then
        gl = track("LK", r.lk, r.lkx, r.lky, r.lkz)                -- locked aircraft: box
        track("SP", r.sp, r.spx, r.spy, r.spz)                     -- steerpoint: box
    else
        for _, pf in ipairs({ "LK", "SP" }) do track(pf, 0, 0, 0, 0) end
    end

    -- pointing line: only for a radar-locked aircraft that has left the visible window.
    -- (Incoming missiles have no box and no line; the HUD's MSL LCH warning is all there is.)
    local lock_out = outside_window(gl, lock_was_out)
    lock_was_out = lock_out
    local lk_k = lock_out and ring_index(gl.xc, gl.yc) or 0
    setp("HMDL_LKK", lk_k)

    -- calibration overlay (HMD_config.lua: calibrate = true)
    local cal = c("calibrate", false)
    setp("HMDL_CAL", cal and 1 or 0)
    setp("HMDL_CALX", 100)
    setp("HMDL_CALY", 20)
    if cal and r and head.valid then
        if r.hd and r.pitch then
            local cp = math.cos(r.pitch)
            track("NB", 1, cp * math.cos(r.hd), math.sin(r.pitch), cp * math.sin(r.hd), false)   -- nose direction
        else
            track("NB", 0, 0, 0, 0, false)
        end
        local hl = math.sqrt(r.fx * r.fx + r.fz * r.fz)
        if hl > 0.1 then
            track("HB", 1, r.fx / hl, 0, r.fz / hl, false)                                          -- horizon straight ahead
        else
            track("HB", 0, 0, 0, 0, false)
        end
    else
        track("NB", 0, 0, 0, 0, false)
        track("HB", 0, 0, 0, 0, false)
    end
end

local function drive_lamp()
    if not c("drive_lamp", false) then return end
    local want = hmd_on and 1 or 0
    if lamp_state ~= want then
        lamp_state = want
        pcall(set_aircraft_draw_argument_value, c("lamp_arg", 264), want)
    end
end

---------------------------------------------------------------------------------------------------
-- diagnostics
---------------------------------------------------------------------------------------------------
local function capability_report()
    say("---- capability report ----")
    for _, name in ipairs({ "get_base_data", "get_cockpit_draw_argument_value", "get_param_handle", "list_indication",
                            "list_cockpit_params", "LoGetCameraPosition", "LoGetSelfData", "get_model_time",
                            "set_aircraft_draw_argument_value" }) do
        say(name .. ": " .. type(_G[name]))
    end
    local ok, b = pcall(get_base_data)
    if ok and b then
        local names = {}
        local okm, mt = pcall(getmetatable, b)
        if okm and type(mt) == "table" and type(mt.__index) == "table" then
            for k in pairs(mt.__index) do names[#names + 1] = tostring(k) end
            table.sort(names)
            say("get_base_data methods: " .. table.concat(names, ", "))
        end
        for _, nme in ipairs({ "getIndicatedAirSpeed", "getBarometricAltitude", "getVerticalAcceleration",
                               "getHeading", "getMachNumber" }) do
            local v = base(nme)
            say("  " .. nme .. " = " .. tostring(v))
        end
    end
    say("button arg " .. tostring(c("button_arg", 915)) .. " now = " .. tostring(arg(c("button_arg", 915))))
    say("master arm arg " .. tostring(c("master_arm_arg", 509)) .. " = " .. tostring(arg(c("master_arm_arg", 509))))
    for _, a in ipairs(c("power_args", {904})) do
        say("power arg " .. tostring(a) .. " = " .. tostring(arg(a)))
    end
    say("head source: " .. head.src .. ", socket: " .. socket_state)
    say("---- end of report ----")
end

local function stat_line()
    local r = head.rec
    say(string.format("on=%s hidden=%s zone=%s | head: src=%s valid=%s packets=%d age=%.3f socket=%s",
        tostring(hmd_on), tostring(hid), zone, head.src, tostring(head.valid), head.packets,
        head.age or 0, socket_state))
    say(string.format("displays ok=%s lock=%s rng=%s msl_age=%.1f rwr=%d stp=%s | export: lock=%s msl=%s stp=%s",
        tostring(DISP.ok), tostring(DISP.lock), tostring(DISP.rng), clock - DISP.msl_t, DISP.rwr_n,
        tostring(DISP.stp_num), tostring(r and r.lk), tostring(r and r.ms), tostring(r and r.sp)))
    local bh = base("getHeading")
    say(string.format("aircraft heading: base(un-mirrored)=%s export=%s (these should agree)",
        bh and string.format("%.1f", wrap360(360 - bh * DEG)) or "n/a",
        (r and r.hd) and string.format("%.1f", wrap360(r.hd * DEG)) or "n/a"))
    local miss = {}
    for k in pairs(base_methods_missing) do miss[#miss + 1] = k end
    if #miss > 0 then
        table.sort(miss)
        say("get_base_data methods not available: " .. table.concat(miss, ", "))
    end
end

---------------------------------------------------------------------------------------------------
-- device callbacks
---------------------------------------------------------------------------------------------------
function post_initialize()
    setp("HMDL_SHOW", 0)
    setp("HMDL_BRT", c("startup_dim", 0.06))
    for i = 1, SLOTS do
        setp("HMDL_HX" .. i, 9999)
        setp("HMDL_HL" .. i, 0)
        setp("HMDL_HT" .. i, 0)
    end
    for _, n in ipairs({ "HMDL_CAS", "HMDL_CASV", "HMDL_ALT", "HMDL_ALTV", "HMDL_G", "HMDL_GV", "HMDL_ARMV",
                         "HMDL_HDG", "HMDL_HDGV", "HMDL_SRCV", "HMDL_AHDG", "HMDL_AHV" }) do
        setp(n, 0)
    end
    for _, n in ipairs({ "HMDL_LKD", "HMDL_LRNG", "HMDL_LRV", "HMDL_MSLW", "HMDL_RWRN",
                         "HMDL_SPNUM", "HMDL_SPNV", "HMDL_SPTV", "HMDL_LKV", "HMDL_LKK",
                         "HMDL_SPV" }) do
        setp(n, 0)
    end
    for _, n in ipairs({ "HMDL_CAL", "HMDL_NBV", "HMDL_NBK", "HMDL_HBV", "HMDL_HBK" }) do setp(n, 0) end
    for _, n in ipairs({ "HMDL_NBX", "HMDL_NBY", "HMDL_HBX", "HMDL_HBY" }) do setp(n, 9999) end
    setp("HMDL_CALX", 100); setp("HMDL_CALY", 20)
    for _, n in ipairs({ "HMDL_SPTX", "HMDL_LKX", "HMDL_LKY", "HMDL_SPX", "HMDL_SPY" }) do
        setp(n, 9999)
    end
    say("Lua HMD device initialised")
end

function SetCommand(command, value)
end

local function guarded(name, fn)
    local ok, err = pcall(fn)
    if not ok and not errors_seen[name .. tostring(err)] then
        errors_seen[name .. tostring(err)] = true
        say("ERROR in " .. name .. ": " .. tostring(err))
    end
end

function update()
    clock = clock + update_time_step
    guarded("button",  handle_button)
    guarded("head",    poll_head)
    if hmd_on and clock >= next_disp then
        next_disp = clock + c("display_period", 0.1)
        guarded("displays", read_displays)
    end
    guarded("blank",   update_blanking)
    guarded("publish", publish)
    guarded("lamp",    drive_lamp)
    if clock >= 3.0 and not report_done then
        report_done = true
        guarded("report", capability_report)
    end
    if clock >= next_stat then
        next_stat = clock + ((clock < 60.0) and 10.0 or 120.0)   -- chatty at first, quiet later
        guarded("stat", stat_line)
    end
end

need_to_be_closed = false
