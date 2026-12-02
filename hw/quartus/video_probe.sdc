# video_probe: board clock and the ADV7180 pixel clock
create_clock -name CLOCK_50 -period 20.000 [get_ports CLOCK_50]
create_clock -name TD_CLK27 -period 37.037 [get_ports TD_CLK27]

# The two clocks are unrelated. The only crossings are the reset and the field tick
# (synchronizer chains) and the field statistics, which are held stable for a whole
# field before the 50 MHz side copies them (see video_probe.sv, section 4).
set_clock_groups -asynchronous -group [get_clocks CLOCK_50] -group [get_clocks TD_CLK27]

derive_clock_uncertainty
