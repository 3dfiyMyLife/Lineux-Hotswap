# Z-only tool offset measurement for Lineux Hotswap
#
# Measures the nozzle height of each tool with the calibration sensor of
# tools_calibrate (klipper-toolchanger), but probes ONLY straight down.
# tools_calibrate itself also probes the sensor from all four sides, which
# pushes a loosely held sensor (e.g. the magnetic Mata camera housing with
# the Z pin) out of place.
#
# Needs a working [tools_calibrate] section (it uses its sensor pin, probe
# speed and sample settings). X/Y are not touched - they come from Mata.
#
# Install:
#   cp tools_calibrate_z.py ~/klipper/klippy/extras/
#
# Config:
#   [tools_calibrate_z]
#   max_probe_distance: 15   # max travel down for the reference tool (mm)
#   tool_z_margin: 3         # other tools: max difference to the ref (mm)
#   lift_z: 3                # lift above the trigger point afterwards (mm)
#   approach_z: 5            # other tools: fast move down to ref + this (mm)
#   fast_speed: 10           # speed of that fast move (mm/s)
#
# Command:
#   TOOL_CALIBRATE_Z REF=1 [TOOL=0]  - reference tool: probe and store Z
#                                      (nozzle placed by hand above the pin)
#   TOOL_CALIBRATE_Z TOOL=n          - fast down to ref + approach_z, probe,
#                                      Z offset = Z(n) - Z(ref)
#
# The nozzle must already be above the pin. All Z values are toolhead
# (machine) positions, so active gcode offsets do not change the result.
# Status (printer.tools_calibrate_z): ref_z, last_z, last_offset,
# last_tool, results {tool: offset}

import logging


class ToolsCalibrateZ:
    def __init__(self, config):
        self.printer = config.get_printer()
        self.max_distance = config.getfloat('max_probe_distance', 15.,
                                            above=0.)
        self.margin = config.getfloat('tool_z_margin', 3., above=0.)
        self.lift_z = config.getfloat('lift_z', 3., minval=0.)
        self.approach_z = config.getfloat('approach_z', 5., above=0.)
        self.fast_speed = config.getfloat('fast_speed', 10., above=0.)
        if self.approach_z <= self.margin:
            raise config.error("[tools_calibrate_z] approach_z must be "
                               "larger than tool_z_margin")
        self.tools_calibrate = None
        self.ref_z = None
        self.last_z = None
        self.last_offset = None
        self.last_tool = None
        self.results = {}
        self.printer.register_event_handler('klippy:connect',
                                            self._handle_connect)
        self.gcode = self.printer.lookup_object('gcode')
        self.gcode.register_command('TOOL_CALIBRATE_Z',
                                    self.cmd_TOOL_CALIBRATE_Z,
                                    desc=self.cmd_TOOL_CALIBRATE_Z_help)

    def _handle_connect(self):
        self.tools_calibrate = self.printer.lookup_object('tools_calibrate',
                                                          None)
        if self.tools_calibrate is None:
            raise self.printer.config_error(
                "[tools_calibrate_z] needs a [tools_calibrate] section")

    def _sensor_triggered(self):
        toolhead = self.printer.lookup_object('toolhead')
        print_time = toolhead.get_last_move_time()
        z_probe = self.tools_calibrate.probe_multi_axis.mcu_probe[2]
        return bool(z_probe.query_endstop(print_time))

    cmd_TOOL_CALIBRATE_Z_help = ("Probe the tool calibration sensor straight "
                                 "down only (REF=1 for the reference tool)")

    def cmd_TOOL_CALIBRATE_Z(self, gcmd):
        is_ref = gcmd.get_int('REF', 0, minval=0, maxval=1) == 1
        tool = gcmd.get_int('TOOL', -1)
        toolhead = self.printer.lookup_object('toolhead')
        start = toolhead.get_position()

        if self._sensor_triggered():
            raise gcmd.error("TOOL_CALIBRATE_Z: sensor is already triggered "
                             "- nozzle on the pin or pin stuck?")

        if is_ref:
            max_dist = gcmd.get_float('MAX_DISTANCE', self.max_distance,
                                      above=0.)
        else:
            if self.ref_z is None:
                raise gcmd.error("TOOL_CALIBRATE_Z: measure the reference "
                                 "tool first (REF=1)")
            # Coming from far above (e.g. camera focus height): move down
            # quickly to approach_z above the reference trigger point
            approach = self.ref_z + self.approach_z
            if start[2] > approach:
                toolhead.manual_move([None, None, approach], self.fast_speed)
                start = toolhead.get_position()
            # The trigger point of this tool is expected within
            # ref_z +/- margin, so never travel further down than that
            max_dist = start[2] - (self.ref_z - self.margin)
            if max_dist <= 0.:
                raise gcmd.error(
                    "TOOL_CALIBRATE_Z: nozzle is %.2f mm below the reference "
                    "height - move it above the pin first"
                    % (self.ref_z - start[2]))
            max_dist = min(max_dist, self.max_distance + self.margin)

        probe = self.tools_calibrate.probe_multi_axis
        pos = probe.run_probe("z-", gcmd, speed_ratio=0.5,
                              max_distance=max_dist)
        z = pos[2]
        toolhead.manual_move([None, None, z + self.lift_z],
                             probe.get_lift_speed(gcmd))

        self.last_z = z
        self.last_tool = tool
        if is_ref:
            self.ref_z = z
            self.last_offset = 0.
            self.results = {}
            if tool >= 0:
                self.results[str(tool)] = 0.
            gcmd.respond_info("TOOL_CALIBRATE_Z: reference%s at Z=%.4f"
                              % ("" if tool < 0 else " T%d" % tool, z))
        else:
            self.last_offset = z - self.ref_z
            if tool >= 0:
                self.results[str(tool)] = self.last_offset
            gcmd.respond_info("TOOL_CALIBRATE_Z:%s Z=%.4f, Z offset %.4f"
                              % ("" if tool < 0 else " T%d" % tool, z,
                                 self.last_offset))
        logging.info("tools_calibrate_z: tool=%d ref=%s z=%.6f offset=%s",
                     tool, is_ref, z, self.last_offset)

    def get_status(self, eventtime):
        return {'ref_z': self.ref_z,
                'last_z': self.last_z,
                'last_offset': self.last_offset,
                'last_tool': self.last_tool,
                'results': dict(self.results)}


def load_config(config):
    return ToolsCalibrateZ(config)
