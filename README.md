# JF17_HMD_v2.8_release
JF-17 HMD Mod:  Hi! So, DEKA didn't, so I decided to make one myself. This mod adds an in-cockpit HMD with target tracking, aircraft information, compass indications, steerpoint markers, RWR warnings, and more. It's still a work in progress, but I hope you enjoy it!
JF-17 LUA HMD  v2.8
=======================================================================
A helmet-mounted display for the JF-17 Block II. It draws symbology in the pilot's view, tied to where
you look. Scripts only, nothing in the game's program files is replaced.

Installation: see INSTALL_GUIDE.txt (it starts with what to back up).

SWITCHING IT ON
 Battery on, then press the HMD button on the AAP panel. It flickers on, very dim, and settles to full
 brightness in about 4 seconds. Press the button again to switch it off.
 The HMD blanks by itself while you look at the HUD or at the MFDs, so it never covers them.

WHAT IT SHOWS
 - Airspeed (left), altitude (right), G, and ARM / SIM state.
 - Aircraft heading in a box at the top (where the nose points).
 - A heading scale under the cross: where your head points. The tick marks move as you turn your head.
 - Radar lock: a box on the locked aircraft and its range. The box stays on the aircraft while you look
   around. When the aircraft leaves the screen, a pointing line shows which way to turn your head.
 - Steerpoint: a box with the number when you look at it, and a marker on the heading scale.
 - MSL LCH: copied from the HUD warning, flashing. It goes out when the HUD stops warning.
 - RWR contact count.

LIMITS
 - Air-to-ground and targeting-pod symbology is not included.
 - The steerpoint box assumes the steerpoint is at the height of the ground below you.
 - The game does not report your zoom level to scripts. The pointing line uses a fixed view size; set
   fov_half_x_mrad / fov_half_y_mrad (below) if you fly zoomed in or out.
 - Boxes and the pointing line need the bridge (HMDBridge.lua) and head data. Without it you still get
   the numbers, ARM, MSL LCH, RWR and the heading.
 - Tested in single player only.

SETTINGS  (HMDLUA\HMD_config.lua, plain text; one line each, comments explain them)
 startup_fade, startup_dim, startup_ramp_s   switch-on flicker (false = full brightness at once)
 fov_half_x_mrad, fov_half_y_mrad            size of your visible window; the pointing line takes over beyond it
 box_far_mrad                                boxes are drawn out to this offset; the screen clips the rest
 projection ("tan" or "angle"), unit_scale   if boxes drift off their target toward the edge of the view
 cross_width, acft_hdg_y                     cross line width, height of the top heading box
 debug_log                                   true = extra HMDLUA lines in dcs.log (useful when asking for help)
 calibrate                                   true = calibration overlay (leave false)

TROUBLESHOOTING
 See the end of INSTALL_GUIDE.txt. When asking for help, post the lines containing HMDLUA from
 Saved Games\DCS\Logs\dcs.log.

WHAT IS IN THIS PACKAGE
 INSTALL_GUIDE.txt                         step-by-step install, backup, uninstall
 1_Copy_to_JF-17_Cockpit_Scripts\           HMDLUA folder + device_init.lua (copy into ...\JF-17\Cockpit\Scripts\)
 2_Copy_to_Saved_Games_DCS_Scripts\         HMDBridge.lua (copy into Saved Games\DCS\Scripts\)
 3_Edit_Export_lua\                         the few lines to add to Export.lua
 OPTIONAL_hand_edit_instead\                add the HMD to your own device_init.lua by hand (if your JF-17 version differs)

CHANGES IN v2.8
 - Switch-on: F-16 style flicker from very dim to full brightness. Start-up messages removed.
 - Radar lock box stays on the aircraft while you look around; shows range only.
 - Pointing line for an off-screen locked aircraft; incoming missiles are shown only by MSL LCH.
 - Aircraft heading at the top, separate from the head heading scale.
 - Aiming cross drawn thicker so it stays visible when zoomed out.
 - Lock and steerpoint directions are measured from the head camera (no close-range offset).
