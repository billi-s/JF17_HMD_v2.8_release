-- HMDLUA / Indicator / HMD_page.lua
-- Symbology laid out after the F-16 HMD (milliradians, relative to the head line of sight):
--   left   : G, airspeed box, ARM status          right : altitude box
--   centre : aiming cross                          below : heading scale + heading readout box
-- All values come from HMDL_* parameters published by HMD_device.lua.
dofile(LockOn_Options.script_path .. "HMDLUA/Indicator/HMD_defs.lua")

local ROOT = "HMDL_ROOT"
hmd_group(ROOT, 0, 0, nil, nil, nil)

---------------------------------------------------------------- aiming cross (head boresight)
do
    local gap, len = 3.0, 8.0
    hmd_lines("HMDL_CROSS", {
        {  gap, 0,  gap + len, 0 },
        { -gap, 0, -(gap + len), 0 },
        { 0,  gap, 0,  gap + len },
        { 0, -gap, 0, -(gap + len) },
    }, 0, 0, nil, nil, ROOT, hmd_cfg("cross_width", 1.8))   -- thicker than other lines: stays visible when zoomed out
end

---------------------------------------------------------------- airspeed (left) and altitude (right) boxes
-- F-16 HMD: CAS box 36 x 13.5 right edge at x = -100.44; altitude box 45 x 13.5 right edge at x = 145
local BOX_H = 13.5
local function valid(idx) return { "parameter_in_range", idx, 0.5, 1.5 } end

hmd_box("HMDL_CAS_BOX", -100.44 - 18, 0, 36, BOX_H, 0, 0, nil, nil, ROOT)
hmd_number("HMDL_CAS_TXT", "HMDL_CAS", "%.0f", "RightCenter", -101.94, 0, false, { "HMDL_CASV" }, { valid(1) }, ROOT)

hmd_box("HMDL_ALT_BOX", 145 - 22.5, 0, 45, BOX_H, 0, 0, nil, nil, ROOT)
hmd_number("HMDL_ALT_TXT", "HMDL_ALT", "%.0f", "RightCenter", 143.5, 0, false, { "HMDL_ALTV" }, { valid(1) }, ROOT)

---------------------------------------------------------------- G, ARM status
hmd_number("HMDL_G_TXT", "HMDL_G", "%.1f", "RightBottom", -80, 12, false, { "HMDL_GV" }, { valid(1) }, ROOT)
hmd_word("HMDL_ARM_TXT", "ARM", "RightBottom", -80, -40, false, { "HMDL_ARMV" }, { { "parameter_in_range", 0, 0.5, 1.5 } }, ROOT)
hmd_word("HMDL_SIM_TXT", "SIM", "RightBottom", -80, -40, false, { "HMDL_ARMV" }, { { "parameter_in_range", 0, 1.5, 2.5 } }, ROOT)

---------------------------------------------------------------- heading scale
local TAPE_Y = hmd_cfg("tape_y", -124)
local TICK_LONG, TICK_SHORT = 5, 3
local HALF = hmd_cfg("tape_mrad_per_deg", 5.6) * 15.2       -- ticks beyond +-15 degrees are hidden

hmd_lines("HMDL_HDG_INDEX", { { 0, 2, 0, 2 + TICK_LONG } }, 0, TAPE_Y, nil, nil, ROOT)

for i = 1, 7 do
    local px, pl, pt = "HMDL_HX" .. i, "HMDL_HL" .. i, "HMDL_HT" .. i
    local inrange = { "parameter_in_range", 0, -HALF, HALF }
    local move    = { "move_left_right_using_parameter", 0, HMD_MOVE_GAIN }

    hmd_lines("HMDL_HDG_TL" .. i, { { 0, -TICK_SHORT, 0, 2 } }, 0, TAPE_Y,
              { px, pl }, { inrange, move, { "parameter_in_range", 1, 0.5, 1.5 } }, ROOT)
    hmd_lines("HMDL_HDG_TS" .. i, { { 0, -TICK_SHORT, 0, 0 } }, 0, TAPE_Y,
              { px, pl }, { inrange, move, { "parameter_in_range", 1, -0.5, 0.5 } }, ROOT)
    -- decade number below the long ticks: params = text, x, long-flag
    hmd_number("HMDL_HDG_N" .. i, pt, "%03.0f", "CenterTop", 0, TAPE_Y - TICK_SHORT - 2, true,
               { px, pl },
               { { "parameter_in_range", 1, -HALF, HALF }, { "move_left_right_using_parameter", 1, HMD_MOVE_GAIN },
                 { "parameter_in_range", 2, 0.5, 1.5 } }, ROOT)
end

local RB_Y = TAPE_Y - 25
hmd_box("HMDL_HDG_BOX", 0, 0, 32, 14, 0, RB_Y, nil, nil, ROOT)
hmd_number("HMDL_HDG_TXT", "HMDL_HDG", "%03.0f", "CenterCenter", 0, RB_Y, false, { "HMDL_HDGV" }, { valid(1) }, ROOT)
-- the scale shows where the head is pointing; with no head data it shows aircraft heading and is tagged ACFT
hmd_word("HMDL_ACFT_TXT", "ACFT", "CenterTop", 0, RB_Y - 10, true, { "HMDL_SRCV" }, { { "parameter_in_range", 0, 1.5, 2.5 } }, ROOT)

---------------------------------------------------------------- aircraft heading (top)
-- The jet's own nose heading, boxed at the top (just the number). The scale underneath is where the head points.
local AH_Y = hmd_cfg("acft_hdg_y", 110)
hmd_box("HMDL_AHDG_BOX", 0, 0, 32, 14, 0, AH_Y, nil, nil, ROOT)
hmd_number("HMDL_AHDG_TXT", "HMDL_AHDG", "%03.0f", "CenterCenter", 0, AH_Y, false, { "HMDL_AHV" }, { valid(1) }, ROOT)

---------------------------------------------------------------- radar-locked aircraft
-- Box on the target (head data + Export bridge needed), pointing line (24 fixed directions, 15 degrees apart)
-- and range (only) from the jet's own HUD readout (works without the bridge).
local function move_xy(ix, iy) return { "move_left_right_using_parameter", ix, HMD_MOVE_GAIN }, { "move_up_down_using_parameter", iy, HMD_MOVE_GAIN } end

do
    local mx, my = move_xy(0, 1)
    hmd_box("HMDL_LK_BOX", 0, 0, 16, 16, 0, 0, { "HMDL_LKX", "HMDL_LKY", "HMDL_LKV" }, { mx, my, valid(2) }, ROOT)
end

for k = 1, 24 do
    local a = math.rad((k - 1) * 15)
    local c, s = math.cos(a), math.sin(a)
    hmd_lines("HMDL_LK_TLL" .. k, { { 28 * c, 28 * s, 62 * c, 62 * s } }, 0, 0,
              { "HMDL_LKK" }, { { "parameter_in_range", 0, k - 0.5, k + 0.5 } }, ROOT, 1.4)
end

hmd_word("HMDL_LRNG_W", "RNG", "LeftCenter", 100, -22, true, { "HMDL_LRV" }, { valid(0) }, ROOT)
hmd_number("HMDL_LRNG_TXT", "HMDL_LRNG", "%.1f", "RightCenter", 143.5, -22, true, { "HMDL_LRV" }, { valid(1) }, ROOT)

---------------------------------------------------------------- steerpoint
-- small box with the steerpoint number (needs the bridge), and a marker on the heading scale (needs nothing)
do
    local mx, my = move_xy(1, 2)
    hmd_box("HMDL_SP_BOX", 0, 0, 9, 9, 0, 0, { "HMDL_SPX", "HMDL_SPY", "HMDL_SPV" },
            { { "move_left_right_using_parameter", 0, HMD_MOVE_GAIN }, { "move_up_down_using_parameter", 1, HMD_MOVE_GAIN }, valid(2) }, ROOT)
    hmd_number("HMDL_SP_NUM", "HMDL_SPNUM", "%02.0f", "LeftCenter", 9, 0, true,
               { "HMDL_SPX", "HMDL_SPY", "HMDL_SPV", "HMDL_SPNV" },
               { { "move_left_right_using_parameter", 1, HMD_MOVE_GAIN }, { "move_up_down_using_parameter", 2, HMD_MOVE_GAIN }, valid(3), valid(4) }, ROOT)
end
hmd_box("HMDL_SP_CARET", 0, 0, 5, 5, 0, TAPE_Y + 10, { "HMDL_SPTX", "HMDL_SPTV" },
        { { "move_left_right_using_parameter", 0, HMD_MOVE_GAIN }, valid(1) }, ROOT)

---------------------------------------------------------------- warnings
-- MSL LCH is copied from the HUD (flashing). That is the whole missile indication: no box, no pointer.
hmd_word("HMDL_MSL_TXT", "MSL LCH", "CenterCenter", 0, 70, false, { "HMDL_MSLW" }, { valid(0) }, ROOT)

-- RWR contacts on the HSD (count)
hmd_word("HMDL_RWR_W", "RWR", "RightCenter", -101.94, 50, true, { "HMDL_RWRN" }, { { "parameter_in_range", 0, 0.5, 99 } }, ROOT)
hmd_number("HMDL_RWR_N", "HMDL_RWRN", "%.0f", "LeftCenter", -98, 50, true, { "HMDL_RWRN" }, { { "parameter_in_range", 1, 0.5, 99 } }, ROOT)

---------------------------------------------------------------- calibration overlay (HMD_config.lua: calibrate = true)
-- Top row  (y=95): three fixed reference boxes at x = -100, 0, +100 (100 milliradians apart).
-- "MOVE" row (y=80): a box moved by parameter = 100: must sit directly under the right-hand reference box.
-- Right (x=80): reference box at y=20, and a box moved up by parameter = 20: the two must coincide (one box visible).
-- NOSE box = where the aircraft nose points (compare with the HUD centre cross); HZN diamond = horizon straight ahead.
do
    local function cal_on(idx) return { "parameter_in_range", idx, 0.5, 1.5 } end
    hmd_word("HMDL_CAL_T", "CAL", "CenterCenter", 0, 122, true, { "HMDL_CAL" }, { cal_on(0) }, ROOT)
    for _, x in ipairs({ -100, 0, 100 }) do
        hmd_box("HMDL_CAL_R" .. (x + 100), x, 0, 12, 12, 0, 95, { "HMDL_CAL" }, { cal_on(0) }, ROOT)
    end
    hmd_box("HMDL_CAL_B", 0, 0, 12, 12, 0, 80, { "HMDL_CAL", "HMDL_CALX" },
            { cal_on(0), { "move_left_right_using_parameter", 1, HMD_MOVE_GAIN } }, ROOT)
    hmd_word("HMDL_CAL_BT", "MOVE", "RightCenter", -112, 80, true, { "HMDL_CAL" }, { cal_on(0) }, ROOT)

    hmd_box("HMDL_CAL_VR", 0, 0, 12, 12, 80, 20, { "HMDL_CAL" }, { cal_on(0) }, ROOT)
    hmd_box("HMDL_CAL_VB", 0, 0, 12, 12, 80, 0, { "HMDL_CAL", "HMDL_CALY" },
            { cal_on(0), { "move_up_down_using_parameter", 1, HMD_MOVE_GAIN } }, ROOT)

    hmd_box("HMDL_CAL_NOSE", 0, 0, 22, 22, 0, 0, { "HMDL_NBX", "HMDL_NBY", "HMDL_NBV" },
            { { "move_left_right_using_parameter", 0, HMD_MOVE_GAIN }, { "move_up_down_using_parameter", 1, HMD_MOVE_GAIN }, { "parameter_in_range", 2, 0.5, 1.5 } }, ROOT)
    hmd_lines("HMDL_CAL_HZN", { { 0, 9, 9, 0 }, { 9, 0, 0, -9 }, { 0, -9, -9, 0 }, { -9, 0, 0, 9 } }, 0, 0,
              { "HMDL_HBX", "HMDL_HBY", "HMDL_HBV" },
              { { "move_left_right_using_parameter", 0, HMD_MOVE_GAIN }, { "move_up_down_using_parameter", 1, HMD_MOVE_GAIN }, { "parameter_in_range", 2, 0.5, 1.5 } }, ROOT)
end
