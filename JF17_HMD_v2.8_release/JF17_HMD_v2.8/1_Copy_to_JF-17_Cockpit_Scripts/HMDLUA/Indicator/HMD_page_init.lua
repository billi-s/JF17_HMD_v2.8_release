-- HMDLUA / Indicator / HMD_page_init.lua
-- Helmet-type indicator, milliradian units, collimated: drawn relative to the head line of sight,
-- like the F-16 HMD. Same class and registration style as the existing HELMET / HMDBOX indicators.
dofile(LockOn_Options.common_script_path .. "devices_defs.lua")
dofile(LockOn_Options.script_path .. "materials.lua")      -- registers the fonts / textures used by the page

indicator_type = indicator_types.HELMET
purposes       = { render_purpose.GENERAL, render_purpose.HUD_ONLY_VIEW }

-------PAGE IDs-------
id_Page = { MAIN = 0 }
id_pagesubset = { COMMON = 0 }

page_subsets = {}
page_subsets[id_pagesubset.COMMON] = LockOn_Options.script_path .. "HMDLUA/Indicator/HMD_page.lua"

pages = {}
pages[id_Page.MAIN] = { id_pagesubset.COMMON }
init_pageID = id_Page.MAIN

need_to_be_closed = true -- close lua state after initialization
