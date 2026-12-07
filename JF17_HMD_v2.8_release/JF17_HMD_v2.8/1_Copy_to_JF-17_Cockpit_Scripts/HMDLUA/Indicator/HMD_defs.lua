-- HMDLUA / Indicator / HMD_defs.lua
-- Small drawing library for the HMD page. Everything is in milliradians.
-- Every element created here also gets the HMDL_SHOW visibility controller, so the whole display
-- blanks even if a parent's visibility is not inherited by its children.
dofile(LockOn_Options.common_script_path .. "elements_defs.lua")
dofile(LockOn_Options.script_path .. "materials.lua")

SetScale(MILLYRADIANS)

local okc, CFG = pcall(dofile, LockOn_Options.script_path .. "HMDLUA/HMD_config.lua")
if not okc or type(CFG) ~= "table" then CFG = {} end
function hmd_cfg(key, default)
    local v = CFG[key]
    if v == nil then return default end
    return v
end

-- Move controllers displace in RADIANS while positions/vertices are in milliradians (measured in game with the
-- calibration overlay), so a parameter given in milliradians needs gain 0.001.
HMD_MOVE_GAIN = hmd_cfg("move_gain", 0.001)

HMD_FONT     = "hud_font_def"     -- registered in materials.lua (JF-17 HUD font)
HMD_MESH_MAT = "hud_mesh_def"     -- registered in materials.lua (plain colour)

-- text size: the JF-17 HUD digit size (radians), scaled
local FONT_W = 0.0045 * 144 / 128 * 1.27
local TS = hmd_cfg("text_scale", 1.6)
HMD_STRINGDEFS = { FONT_W * TS, FONT_W * TS, FONT_W * TS * 0.032625, 0 }
HMD_STRINGDEFS_SMALL = { FONT_W * TS * 0.75, FONT_W * TS * 0.75, FONT_W * TS * 0.75 * 0.032625, 0 }

local LINE_W = hmd_cfg("line_width", 1.0)
local counter = 0

local function next_name(prefix)
    counter = counter + 1
    return string.format("%s_%d", prefix or "HMDL_E", counter)
end

-- Finish and register an element. params = list of parameter names (or nil), ctrls = controller list
-- written against that params list (indices start at 0).
local function finish(el, params, ctrls, parent)
    el.name = el.name or next_name()
    el.collimated    = true
    el.use_mipfilter = true
    el.additive_alpha = true
    if parent then el.parent_element = parent end

    local p, cl = {}, {}
    if params then for i = 1, #params do p[i] = params[i] end end
    if ctrls then for i = 1, #ctrls do cl[i] = ctrls[i] end end
    p[#p + 1] = "HMDL_SHOW"
    cl[#cl + 1] = { "parameter_in_range", #p - 1, 0.5, 1.5 }
    if hmd_cfg("startup_fade", true) then            -- switch-on brightness ramp: every element follows HMDL_BRT (0..1)
        p[#p + 1] = "HMDL_BRT"
        cl[#cl + 1] = { "opacity_using_parameter", #p - 1 }
    end
    el.element_params = p
    el.controllers    = cl
    Add(el)
    return el
end

-- invisible placeholder (grouping / positioning)
function hmd_group(name, x, y, params, ctrls, parent)
    local el = CreateElement "ceSimple"
    el.name     = name
    el.init_pos = { x or 0, y or 0, 0 }
    return finish(el, params, ctrls, parent)
end

-- several line segments as one mesh: segs = { {x1,y1,x2,y2}, ... }, drawn as thin quads
function hmd_lines(name, segs, x, y, params, ctrls, parent, width)
    local w = (width or LINE_W) * 0.5
    local verts, inds = {}, {}
    for i = 1, #segs do
        local s = segs[i]
        local dx, dy = s[3] - s[1], s[4] - s[2]
        local len = math.sqrt(dx * dx + dy * dy)
        if len > 1e-6 then
            local nx, ny = -dy / len * w, dx / len * w
            local ex, ey = dx / len * w, dy / len * w          -- extend a little so corners meet
            local b = #verts
            verts[b + 1] = { s[1] - ex + nx, s[2] - ey + ny }
            verts[b + 2] = { s[1] - ex - nx, s[2] - ey - ny }
            verts[b + 3] = { s[3] + ex - nx, s[4] + ey - ny }
            verts[b + 4] = { s[3] + ex + nx, s[4] + ey + ny }
            inds[#inds + 1] = b;     inds[#inds + 1] = b + 1; inds[#inds + 1] = b + 2
            inds[#inds + 1] = b;     inds[#inds + 1] = b + 2; inds[#inds + 1] = b + 3
        end
    end
    local el = CreateElement "ceMeshPoly"
    el.name          = name
    el.primitivetype = "triangles"
    el.material      = HMD_MESH_MAT
    el.vertices      = verts
    el.indices       = inds
    el.init_pos      = { x or 0, y or 0, 0 }
    return finish(el, params, ctrls, parent)
end

-- rectangle outline, anchored by its centre: w x h
function hmd_box(name, cx, cy, w, h, x, y, params, ctrls, parent)
    local x1, x2, y1, y2 = cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2
    return hmd_lines(name, {
        { x1, y1, x2, y1 }, { x2, y1, x2, y2 }, { x2, y2, x1, y2 }, { x1, y2, x1, y1 },
    }, x, y, params, ctrls, parent)
end

-- Numeric text: params[1] is a NUMBER parameter printed with a printf format such as "%.0f" or "%03.0f".
-- (Never use %s here: the parameter is a double and %s crashes the game.)
function hmd_number(name, text_param, fmt, align, x, y, small, extra_params, extra_ctrls, parent)
    local params = { text_param }
    local ctrls  = { { "text_using_parameter", 0, 0 } }
    if extra_params then for i = 1, #extra_params do params[#params + 1] = extra_params[i] end end
    if extra_ctrls  then for i = 1, #extra_ctrls  do ctrls[#ctrls + 1]   = extra_ctrls[i]  end end
    local el = CreateElement "ceStringPoly"
    el.name       = name
    el.material   = HMD_FONT
    el.init_pos   = { x or 0, y or 0, 0 }
    el.alignment  = align or "CenterCenter"
    el.stringdefs = small and HMD_STRINGDEFS_SMALL or HMD_STRINGDEFS
    el.formats    = { fmt }
    el.value      = ""
    return finish(el, params, ctrls, parent)
end

-- Fixed word, shown or hidden by controllers (indices refer to params).
function hmd_word(name, word, align, x, y, small, params, ctrls, parent)
    local el = CreateElement "ceStringPoly"
    el.name       = name
    el.material   = HMD_FONT
    el.init_pos   = { x or 0, y or 0, 0 }
    el.alignment  = align or "CenterCenter"
    el.stringdefs = small and HMD_STRINGDEFS_SMALL or HMD_STRINGDEFS
    el.value      = word
    return finish(el, params, ctrls, parent)
end
