# Parameterized Inference Accelerator for Multi-Subject Expression Classification

Intel Cyclone V (DE1-SoC) FPGA hardware accelerator evaluating arithmetic precision, memory bounds, and multi-subject scaling against ARM Cortex-A9 software baselines. To understand more, read file 'FPGA Facial Expression Classifier.pdf'

to run hardware tests
iverilog -g2012 -o build/sim hw/rtl/mac_unit.sv hw/tb/tb_mac_unit.sv && vvp build/sim