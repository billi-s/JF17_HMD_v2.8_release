-- HMDBridge.lua  (v3.1: directions from the head camera; missile follows the HUD warning)  --  Saved Games\DCS\Scripts\HMDBridge.lua
-- Export-side helper for the JF-17 Lua HMD. Sends ONE UDP packet per frame to the HMD device:
--   * head (camera) direction                                  needs Ownship export  (LoGetCameraPosition / LoGetSelfData)
--   * direction of the radar-locked aircraft                   needs Object export   (LoGetWorldObjects / LoGetObjectById)
--   * direction of an incoming missile when MSL LCH is shown   needs Object export
--   * averaged position of the active steerpoint               needs Ownship export
-- Which aircraft is "the locked one" is decided from what the jet itself displays (HUD range, radar-page altitude),
-- so only the target the radar already holds is ever marked.
-- On servers that switch these export groups off, the affected parts simply stay empty and the HMD falls back.
--
-- Load it from Export.lua (see README).

do
    ------------------------------------------------------------------ settings
    local PORT, HOST      = 7790, "127.0.0.1"    -- PORT must match bridge_port in HMD_config.lua
    local DISPLAY_HUD     = 2                    -- indicator numbers as seen in HMDProbe.log
    local DISPLAY_RADAR   = 9
    local DISPLAY_HSD     = 10
    local LOCK_ALT_ELEMENT = "#48#"              -- radar-page element holding the locked target's altitude (ft)
    local DISPLAY_PERIOD  = 0.1                  -- seconds between reads of the jet's displays
    local MATCH_TOL_NM    = 0.35                 -- displayed range vs real range
    local MATCH_TOL_FT    = 400                  -- displayed altitude vs real altitude
    local VERIFY_PERIOD   = 1.0
    local MSL_HOLD        = 1.6                  -- MSL LCH blinks; keep it "on" this long after the last sighting (then the missile is dropped)
    local MSL_MAX_KM      = 150
    local STP_RANGE_IS_SLANT = false             -- the HSD distance behaved like a horizontal distance in the probe

    ------------------------------------------------------------------ socket
    local ok, socket = pcall(function()
        package.path  = package.path  .. ";" .. lfs.currentdir() .. "/LuaSocket/?.lua"
        package.cpath = package.cpath .. ";" .. lfs.currentdir() .. "/LuaSocket/?.dll"
        return require("socket")
    end)
    if not ok or not socket then return end
    local udp = socket.udp()
    udp:settimeout(0)

    ------------------------------------------------------------------ helpers
    local FT, NM = 3.28084, 1852.0
    local SEP = "\n-----------------------------------------\n"

    -- list_indication text -> { element name = "value|value" }
    local function parse_display(text)
        local map = {}
        if type(text) ~= "string" then return map end
        local s, idx = "\n" .. text, 1
        while true do
            local a, b = s:find(SEP, idx, true)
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

    local function read_display(n)
        if type(list_indication) ~= "function" then return {} end
        local okd, text = pcall(list_indication, n)
        if okd then return parse_display(text) end
        return {}
    end

    local function unit(dx, dy, dz)
        local l = math.sqrt(dx * dx + dy * dy + dz * dz)
        if l < 1e-6 then return nil end
        return dx / l, dy / l, dz / l, l
    end

    ------------------------------------------------------------------ what the jet displays
    local disp = { t = -1e9, lock = false, rng_nm = nil, alt_ft = nil, msl = false,
                   stp_key = nil, stp_nm = nil, stp_brg = nil }

    local function refresh_displays(t)
        local hud = read_display(DISPLAY_HUD)
        disp.lock = hud["hpt_designator"] ~= nil
        disp.rng_nm, disp.msl, disp.stp_key = nil, false, nil
        for _, v in pairs(hud) do
            if not disp.rng_nm then
                local r = v:match("^%s*RNG%s+([%d%.]+)%s+NM")
                if r then disp.rng_nm = tonumber(r) end
            end
            if v:match("^%s*MSL LCH%s*$") then disp.msl = true end
            local key = v:match("^(%a%d%d) [%d%.]+$")
            if key then disp.stp_key = key end
        end
        disp.alt_ft = nil
        if disp.lock then
            local radar = read_display(DISPLAY_RADAR)
            local a = radar[LOCK_ALT_ELEMENT]
            if a then disp.alt_ft = tonumber(a:match("^%s*(%d+)%s*$")) end
        end
        local hsd = read_display(DISPLAY_HSD)
        disp.stp_nm, disp.stp_brg = nil, nil
        local rt = hsd["route_text_poly"]
        if rt then
            local d, b = rt:match("([%d%.]+)%s*NM|(%d+)")
            if d and b then disp.stp_nm, disp.stp_brg = tonumber(d), tonumber(b) end
        end
        disp.t = t
    end

    ------------------------------------------------------------------ world lookups
    local function obj_by_id(id)
        if not id then return nil end
        local okk, o = pcall(LoGetObjectById, id)
        if okk and type(o) == "table" and o.Position then return o end
        return nil
    end

    local function world()
        local okk, objs = pcall(LoGetWorldObjects)
        if okk and type(objs) == "table" then return objs end
        return {}
    end

    -- the aircraft whose range / altitude best fit the jet's lock readout
    local function match_lock(me)
        if not disp.rng_nm then return nil end
        local best, best_score
        for id, o in pairs(world()) do
            local ty = o.Type
            if ty and ty.level1 == 1 and o.Position then
                local dx, dy, dz = o.Position.x - me.Position.x, o.Position.y - me.Position.y, o.Position.z - me.Position.z
                local rng = math.sqrt(dx * dx + dy * dy + dz * dz)
                if rng > 50 then
                    local dr = math.abs(rng / NM - disp.rng_nm)
                    if dr <= MATCH_TOL_NM then
                        local score = dr / MATCH_TOL_NM
                        local good = true
                        if disp.alt_ft then
                            local da = math.abs(o.Position.y * FT - disp.alt_ft)
                            if da > MATCH_TOL_FT then good = false else score = score + da / MATCH_TOL_FT end
                        end
                        if good and (not best_score or score < best_score) then best, best_score = id, score end
                    end
                end
            end
        end
        return best
    end

    local function find_missile(me)
        local best, best_r
        for id, o in pairs(world()) do
            local ty = o.Type
            if ty and ty.level1 == 4 and o.Position and (o.Coalition ~= me.Coalition) then
                local dx, dy, dz = o.Position.x - me.Position.x, o.Position.y - me.Position.y, o.Position.z - me.Position.z
                local r = math.sqrt(dx * dx + dy * dy + dz * dz)
                if r < MSL_MAX_KM * 1000 and (not best_r or r < best_r) then best, best_r = id, r end
            end
        end
        return best
    end

    ------------------------------------------------------------------ steerpoint estimate
    -- The HSD gives distance and TRUE bearing, rounded. Every new reading gives one estimate of the steerpoint
    -- position; averaging them as the jet moves makes the box steady.
    local stp = { key = nil, n = 0, x = 0, y = 0, z = 0, last_nm = nil, last_brg = nil }

    local function update_steerpoint(me, agl)
        if not (disp.stp_nm and disp.stp_brg and disp.stp_key) then return end
        if disp.stp_key ~= stp.key then
            stp.key, stp.n, stp.last_nm, stp.last_brg = disp.stp_key, 0, nil, nil
        end
        if disp.stp_nm == stp.last_nm and disp.stp_brg == stp.last_brg then return end   -- not a new reading
        stp.last_nm, stp.last_brg = disp.stp_nm, disp.stp_brg
        local r = disp.stp_nm * NM
        local gy = me.Position.y - (agl or me.Position.y)         -- ground under the jet (steerpoint assumed at that height)
        if STP_RANGE_IS_SLANT then
            local dh = me.Position.y - gy
            r = math.sqrt(math.max(r * r - dh * dh, 0))
        end
        local b = math.rad(disp.stp_brg)
        local sx, sz = me.Position.x + r * math.cos(b), me.Position.z + r * math.sin(b)
        stp.n = stp.n + 1
        if stp.n == 1 then
            stp.x, stp.y, stp.z = sx, gy, sz
        else
            local a = math.max(1.0 / stp.n, 0.02)
            stp.x, stp.y, stp.z = stp.x + (sx - stp.x) * a, stp.y + (gy - stp.y) * a, stp.z + (sz - stp.z) * a
        end
    end

    ------------------------------------------------------------------ per frame
    local lock_id, lock_verified = nil, -1e9
    local msl_id, msl_seen = nil, -1e9
    local next_disp, frame = 0, 0
    local previous = LuaExportAfterNextFrame

    function LuaExportAfterNextFrame()
        if previous then previous() end
        pcall(function()
            local cp = LoGetCameraPosition()
            if not cp then return end
            local t = LoGetModelTime()
            local sd = LoGetSelfData()
            local h, p, b, dist, agl = 0, 0, 0, -1, nil
            if sd then
                h, p, b = sd.Heading or 0, sd.Pitch or 0, sd.Bank or 0
                if sd.Position and cp.p then
                    local dx, dy, dz = cp.p.x - sd.Position.x, cp.p.y - sd.Position.y, cp.p.z - sd.Position.z
                    dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                end
                local oka, a = pcall(LoGetAltitudeAboveGroundLevel)
                if oka and type(a) == "number" then agl = a end
            end

            -- what the jet shows (10 Hz)
            if t < next_disp - 5 then next_disp = 0 end
            if t >= next_disp then
                next_disp = t + DISPLAY_PERIOD
                local okr = pcall(refresh_displays, t)
                if not okr then disp.lock, disp.msl = false, false end
                if sd and sd.Position then pcall(update_steerpoint, sd, agl) end
            end

            local lk, ld, lr = 0, { 0, 0, 0 }, 0
            local ms, md, mr = 0, { 0, 0, 0 }, 0
            local sp, spd, spr = 0, { 0, 0, 0 }, 0

            if sd and sd.Position then
                local px, py, pz = sd.Position.x, sd.Position.y, sd.Position.z
                -- directions are measured from the head camera (a few metres from the jet's reference point),
                -- so a close target does not sit off its box; ranges / verification still use the jet's position
                local ox, oy, oz = px, py, pz
                if cp.p and cp.p.x then ox, oy, oz = cp.p.x, cp.p.y, cp.p.z end

                -- locked aircraft
                if disp.lock then
                    if (not lock_id) or (t - lock_verified) > VERIFY_PERIOD then
                        local cur = obj_by_id(lock_id)
                        local ok_still = false
                        if cur and disp.rng_nm then
                            local dx, dy, dz = cur.Position.x - px, cur.Position.y - py, cur.Position.z - pz
                            ok_still = math.abs(math.sqrt(dx * dx + dy * dy + dz * dz) / NM - disp.rng_nm) < 0.6
                        end
                        if not ok_still then lock_id = match_lock(sd) end
                        lock_verified = t
                    end
                else
                    lock_id = nil
                end
                if lock_id then
                    local o = obj_by_id(lock_id)
                    if o then
                        local ux, uy, uz, l = unit(o.Position.x - ox, o.Position.y - oy, o.Position.z - oz)
                        if ux then lk, ld, lr = 1, { ux, uy, uz }, l end
                    else
                        lock_id = nil
                    end
                end

                -- missile launch warning
                if disp.msl then msl_seen = t end
                if t - msl_seen <= MSL_HOLD then
                    if not obj_by_id(msl_id) then msl_id = find_missile(sd) end
                else
                    msl_id = nil                 -- HUD warning has stopped: stop pointing at the missile
                end
                if msl_id then
                    local o = obj_by_id(msl_id)
                    if o then
                        local ux, uy, uz, l = unit(o.Position.x - ox, o.Position.y - oy, o.Position.z - oz)
                        if ux then ms, md, mr = 1, { ux, uy, uz }, l end
                    else
                        msl_id = nil
                    end
                end

                -- steerpoint
                if stp.key and stp.n > 0 and disp.stp_key == stp.key then
                    local ux, uy, uz, l = unit(stp.x - ox, stp.y - oy, stp.z - oz)
                    if ux then sp, spd, spr = 1, { ux, uy, uz }, l end
                end
            end

            frame = frame + 1
            local v = { frame, t,
                cp.x.x, cp.x.y, cp.x.z, cp.y.x, cp.y.y, cp.y.z, cp.z.x, cp.z.y, cp.z.z,
                h, p, b, dist, agl or -1,
                lk, ld[1], ld[2], ld[3], lr,
                ms, md[1], md[2], md[3], mr,
                sp, spd[1], spd[2], spd[3], spr }
            local parts = {}
            for i = 1, #v do parts[i] = string.format("%.7g", v[i]) end
            udp:sendto(table.concat(parts, " "), HOST, PORT)
        end)
    end
end
