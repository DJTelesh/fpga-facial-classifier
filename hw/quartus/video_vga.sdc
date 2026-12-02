# video_vga: board clock and the ADV7180 pixel clock
create_clock -name CLOCK_50 -period 20.000 [get_ports CLOCK_50]
create_clock -name TD_CLK27 -period 37.037 [get_ports TD_CLK27]

# The two clocks are unrelated. Crossings: the reset and field-tick synchronizers and
# the held field statistics (video_probe.sv, section 4), and the frame buffer, a
# dual-clock RAM written on TD_CLK27 and read on CLOCK_50 (frame_ram.sv).
set_clock_groups -asynchronous -group [get_clocks CLOCK_50] -group [get_clocks TD_CLK27]

derive_clock_uncertainty
