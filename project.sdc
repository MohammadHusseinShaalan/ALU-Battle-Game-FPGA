create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_clock_uncertainty

# The VGA renderer updates its pixel pipeline on pix_en (25 MHz, every second
# CLOCK_50 edge), so paths from hcount/vcount into the renderer and out to the
# VGA pins have 2 CLOCK_50 cycles (40 ns) to settle.
set_multicycle_path -from [get_registers {*vga_sync:u_vga_sync|hcount[*] *vga_sync:u_vga_sync|vcount[*]}] -setup -end 2
set_multicycle_path -from [get_registers {*vga_sync:u_vga_sync|hcount[*] *vga_sync:u_vga_sync|vcount[*]}] -hold -end 1

# Asynchronous inputs and slow outputs: not timed
set_false_path -from [get_ports {KEY[*] SW[*] IRDA_RXD UART_RXD}]
set_false_path -to   [get_ports {HEX* LEDG[*] LEDR[*] LCD_*}]

# Audio chip and its I2C bus: slow, synchronised inside the design
set_false_path -from [get_ports {AUD_ADCDAT I2C_SDAT}]
set_false_path -to   [get_ports {AUD_XCK AUD_BCLK AUD_ADCLRCK AUD_DACLRCK AUD_DACDAT I2C_SCLK I2C_SDAT}]
