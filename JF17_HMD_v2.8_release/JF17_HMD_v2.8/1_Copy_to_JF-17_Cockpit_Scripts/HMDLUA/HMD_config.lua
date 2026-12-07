-- HMDLUA / HMD_config.lua
-- Settings for the Lua HMD. Edit values here; restart the mission to apply.
-- Every value is optional: if a line is deleted, the built-in default (shown in the comment) is used.

local C = {}

---------------------------------------------------------------- cockpit inputs
C.button_arg      = 915       -- AAP "HMD" push button (PNT_915) animation argument
C.master_arm_arg  = 509       -- WCS master-arm switch (PNT_509): 1 = ARM, 0 = SAFE, -1 = SIM
C.arm_value       = 1.0
C.sim_value       = -1.0
C.power_args      = {904}     -- HMD only works while one of these args is > 0.5 (904 = BATT switch).
                              -- Use {} to switch the power check off.
C.lamp_arg        = 264       -- AAP HMD button lamp
C.drive_lamp      = false     -- true = this script lights the lamp. Leave false if the AAP already does it.

---------------------------------------------------------------- display
C.text_scale      = 1.6       -- 1.0 = same size as the JF-17 HUD digits
C.line_width      = 1.0       -- milliradians
C.startup_fade    = true      -- switch-on: the HMD flickers on, very dim -> full brightness (F-16 style). false = full brightness at once
C.startup_dim     = 0.06      -- starting brightness, 0..1
C.startup_ramp_s  = 4.0       -- seconds until it is steady at full brightness (the flicker dies away as it warms up)
C.tape_mrad_per_deg = 5.6     -- heading tape scale (F-16 HMD: 56 milliradians per 10 degrees)
C.tape_y          = -124      -- heading tape height in milliradians (negative = below the line of sight)
C.acft_hdg_y      = 110       -- aircraft (nose) heading readout at the top, milliradians above the line of sight
C.cross_width     = 1.8       -- aiming cross line width (milliradians): thicker than other lines so it stays visible when zoomed out

---------------------------------------------------------------- head tracking bridge (optional)
-- Needs HMDBridge.lua in Saved Games\DCS\Scripts (see README). Without it the HMD still works,
-- the heading scale then shows aircraft heading and automatic blanking is off.
C.bridge_port     = 7790      -- must match the port in HMDBridge.lua
C.cockpit_max_dist = 7.0      -- camera further than this from the jet (metres) = not the cockpit view
C.stale_s         = 0.5       -- no fresh head data for this long = treat the bridge as lost
C.bank_sign       = 1         -- set to -1 if head angles swing when you bank

---------------------------------------------------------------- automatic blanking (needs bridge)
-- Angles are degrees relative to the jet's nose, yaw right-positive, pitch up-positive.
C.autoblank       = true
C.hide_looking_down   = true
C.down_pitch      = -22.0     -- looking lower than this = looking into the cockpit
C.hide_looking_at_hud = true
C.hud_yaw_half    = 12.0      -- HUD zone: this many degrees left and right of the nose
C.hud_pitch_max   = 14.0      -- HUD zone: top edge (continues straight down)
C.hyst_deg        = 2.0
C.hide_mfd_zones  = true
C.mfd_extend_down = true      -- hide the shape AND everything below it
C.mfd_zones = {               -- corners as {yaw, pitch}, going round the shape in order
    RIGHT = { {11, -12}, {30, -12}, {30, -17}, {11, -17} },
    LEFT  = { {-11, -13}, {-23, -14}, {-34, -22}, {-33, -32}, {-11, -34} },
}

---------------------------------------------------------------- jet displays and markers
C.display_hud     = 2         -- indicator numbers (same as in HMDProbe.log)
C.display_hsd     = 10
C.display_period  = 0.1
C.projection      = "tan"     -- "tan" or "angle": how milliradian offsets map to the screen.
                              -- If a marker drifts off its target near the edge of the view, try the other one.
-- Target boxes are drawn wherever the target really is (out to box_far_mrad); the screen clips what is off-screen.
-- The off-screen pointer only appears once the target is beyond the visible window below. The game does not tell
-- scripts the zoom level, so set these to the half-width / half-height of your view in indicator units
-- (default zoom, 16:9 is roughly 330 x 185; the defaults sit a little inside that).
C.box_far_mrad     = 1200     -- boxes are drawn out to this offset (guards against projection blow-up near 90 degrees)
C.fov_half_x_mrad  = 300      -- pointer takes over beyond this horizontal offset
C.fov_half_y_mrad  = 165      -- pointer takes over beyond this vertical offset
C.fov_hysteresis   = 0.92     -- box comes back when the target is inside this fraction of the window (stops flicker)

C.move_gain       = 0.001     -- move controllers displace in radians; 0.001 turns a milliradian parameter into that (measured)
C.unit_scale      = 1.0       -- indicator units per real milliradian (see calibration below)
C.debug_log       = true      -- log what the projection computes (first 40 lines per marker)
C.calibrate       = false     -- true = show the calibration overlay (see README)

return C
