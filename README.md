# ALU Battle — Joey & the Juice

A two-player arithmetic racing game built in Verilog on the **Altera DE2-115 FPGA (Cyclone IV E, `EP4CE115F29C7`)** for **COE 425: Digital Systems Lab** at the Lebanese American University.

Running entirely on a single 50 MHz clock domain (`CLOCK_50`) with synchronous clock-enable pulses (`0` PLLs), the game combines standard DE2-115 peripherals with a framebuffer-less **640×480 @ 59.5 Hz VGA** renderer featuring 8 custom screens, parallax scrolling, and two custom hardware-software extensions: **Computer Vision hand-gesture input** over RS-232 UART and **Piano Boost** live audio note detection.

---

## Features

- **Core Two-Player Gameplay (12-State FSM):** Player 1 selects an operation (`+`, `−`, `×`, `÷`) and enters two operands (`0`–`99`) with live validation (no negative subtraction, no division by zero, exact integer division only). Player 2 races a 10-second countdown to submit the answer (supporting up to `99 × 99 = 9801`), followed by a 10-second suspense phase and single-shot evaluation.
- **Custom VGA Graphics & Animations (No Framebuffer):** 8 distinct screens across 12 FSM states drawn on the fly from `(hcount, vcount)` using dual-port M9K block-RAM ROMs (`jj_atlas.hex`, `jj_heads.hex`, `jj_font.hex`). Includes **Juice Grand Prix** (F1) and **Smoothie Sprint** (running) modes, eased lead swaps, a draining juice-cup timer, photo-finish spotlight, juice wipe, squeezed loser, confetti, and ballistic heart/drop particles.
- **Persistent Match Score:** First-to-3 round counter (`Joey` vs. `Juice`) carried across `KEY[0]` resets.
- **Original Extension 1 — Computer Vision Hand Input (`SW[1]`):** A laptop webcam script (`hand_tracker_fpga.py`) using OpenCV and MediaPipe counts extended fingers (`0`–`9`) across two hands and streams single-byte ASCII commands over **9600-baud 8N1 RS-232 UART** (`UART_RXD`, `PIN_G12`). Both software and hardware (`cv_input.v`) enforce a **10-finger Neutral re-arm guard** so held gestures never double-register.
- **Original Extension 2 — Piano Boost (WM8731 Audio Codec):** A **Casio CTK-2000** keyboard connects to `LINE IN` (with analog bypass to `LINE OUT`). During `S_ANSWER`, a free-running 16-bit LFSR generates a random 4-note white-key melody shown on the VGA piano strip. Playing the melody in order reloads the 10-second countdown once per round.

---

## Hardware & Board Controls

| Component | Pin / Interface | Function |
| :--- | :--- | :--- |
| `CLOCK_50` | `PIN_Y2` | Single master 50 MHz system clock |
| `KEY[0]` | `PIN_M23` | Global reset / play again (active-low, inverted to `rst`) |
| `SW[0]` | `PIN_AB28` | Start switch (must be observed `OFF` before `ON` starts the game) |
| `SW[1]` | `PIN_AC28` | Input mode: `0` = IR remote only, `1` = IR remote + Laptop CV UART |
| `IRDA_RXD` | `PIN_Y15` | Terasic NEC IR remote (`0`–`9`, `Play` = `0x16`, `Return` = `0x17` delete) |
| `UART_RXD` | `PIN_G12` | RS-232 serial input from laptop hand tracker (9600 baud, 8N1) |
| `HEX1:HEX0` | 7-Segment Display 1 | Active 5 s or 10 s countdown timer (blank when no timer runs) |
| `HEX2` | 7-Segment Display 2 | Selected operation number (`1`–`4`) |
| `HEX3` | 7-Segment Display | Current FSM state number (`0`–`9`, `-` for states `10`–`11`) |
| `HEX7..HEX4` | 7-Segment Displays | Live operand, submitted answer, or correct ALU result (up to `9801`) |
| `LCD` | 16×2 Character LCD | State prompts, live challenge equation, and outcome messages |
| `LEDG[8:0]` / `LEDR[17:0]` | Board LEDs | All green ON = victory; all red ON = wrong/timeout; `LEDR[0]` = invalid op2 |
| `VGA` | 640×480 (ADV7123 DAC) | Live game screens, race animation, piano boost strip, and finale |
| `LINE IN` / `I2C` | WM8731 Audio Codec | Live piano keyboard audio capture and I²C configuration |

---

## System Architecture

All slow logic uses 1-cycle clock enables generated from `CLOCK_50`:
- `tick_gen.v` → `tick_1khz` (1 kHz) for game timers, IR/CV/piano lockouts, and LCD write delays.
- `vga_sync.v` → `pix_en` (25 MHz) for the 2-stage pipelined VGA renderer (`RENDER_LAT = 2`) and `frame_tick` (~60 Hz) for animations.
- `uart_baud_gen.v` → `tick_16x` (153.6 kHz, divisor `326`) for 16× oversampled 9600-baud UART reception.
- `audio_capture.v` → `AUD_XCK` (12.5 MHz), `AUD_BCLK` (3.125 MHz), `AUD_ADCLRCK` (48.83 kHz).

### Game FSM (`game_fsm.v`) — 12 States

| State | Name | Description |
| :---: | :--- | :--- |
| `0` | `S_ALU_BATTLE` | 5 s startup banner; holds timer until `SW[0] == 0` |
| `1` | `S_READY` | 10 s countdown waiting for `SW[0]` to turn ON (returns to `0` on timeout) |
| `9` | `S_MODE_SEL` | P1 picks race track (`1` = Juice Grand Prix F1, `2` = Smoothie Sprint) |
| `10` | `S_CHAR_P1` | P1 picks racer (`1` = Joey pink, `2` = Juice mint) |
| `11` | `S_CHAR_P2` | P2 confirms the remaining racer |
| `2` | `S_OP_SELECT` | P1 selects operation (`1`: `+`, `2`: `−`, `3`: `×`, `4`: `÷`) + Play |
| `3` | `S_OP_WAIT` | Displays chosen operation and blender animation for 5 s |
| `4` | `S_OP1` | P1 enters first operand (`0`–`99`, 10 s countdown) |
| `5` | `S_OP2` | P1 enters second operand (`0`–`99`, 10 s; rejects invalid without resetting timer) |
| `6` | `S_ANSWER` | P2 enters answer (`0`–`9999`, 10 s; single-use **Piano Boost** available) |
| `7` | `S_SUSPENSE` | Answer locked; 10 s animated race countdown |
| `8` | `S_RESULT` | Final outcome, LEDs, LCD, and VGA finale held until `KEY[0]` reset |

---

## Computer Vision UART Protocol (`hand_tracker_fpga.py`)

With `SW[1] = 1`, the laptop script sends single ASCII bytes over `9600 8N1` serial (default `COM6` in `hand_tracker_fpga.py`):

| Byte | Trigger | FPGA Action (`cv_input.v`) |
| :---: | :--- | :--- |
| `'0'`–`'9'` | Hold 0–9 fingers for `1.2 s` (closed fist = `0`; no hands = `None`) | Emits `cv_num_pulse` + `cv_digit`, then sets `cv_ready = 0` |
| `'N'` | Hold 10 fingers (**Neutral**) for `0.5 s` (or press `R`) | Re-arms `cv_ready = 1` with no digit pulse |
| `'P'` | Press `Enter` or `Space` | Emits `cv_play_pulse` (250 ms lockout) and re-arms `cv_ready` |
| `'B'` | Press `Backspace` | Emits `cv_back_pulse` (250 ms lockout) and re-arms `cv_ready` |

---

## Repository Structure

```text
alubattle/
├── project.v                  # Top-level entity wiring all 22 blocks
├── project.qpf / .qsf / .sdc  # Quartus II project, pin assignments, timing constraints
├── game_fsm.v                 # Central 12-state game FSM
├── alu.v                      # Combinational ALU (0..99, 14-bit result, op2 validation)
├── tick_gen.v                 # 1 kHz enable pulse generator
├── game_timers.v              # Dual timer wrapper (5 s and 10 s)
├── countdown_timer.v          # Parameterized millisecond/second countdown
├── ir_input.v                 # IR one-press filter (150 ms silence lockout)
├── IR_receive_terasic.v       # Terasic NEC IR protocol decoder
├── uart_baud_gen.v            # 16x oversampling baud generator (9600 baud)
├── uart_rx.v                  # 8N1 UART receiver with 2-FF sync & mid-bit check
├── cv_input.v                 # ASCII decoder & hardware Neutral-10 guard
├── input_mux.v                # SW[1]-controlled IR + CV pulse combiner
├── codec_config.v             # I2C master configuring WM8731 (with LINE IN bypass)
├── audio_capture.v            # WM8731 clocks & 16-bit left-channel capture
├── note_detect.v              # 8-cycle period detector with octave folding (C–B)
├── piano_input.v              # One-pulse-per-note filter (80 ms silence gap)
├── melody_boost.v             # LFSR 4-note melody generator & sequence checker
├── lcd_driver.v               # 16x2 LCD text composer & write FSM (~14 Hz refresh)
├── LCD_Controller.v           # Course-provided LCD enable strobe controller
├── timer_display.v            # HEX1:HEX0 countdown display driver
├── game_display.v             # HEX2 (op), HEX3 (state), HEX7..HEX4 (value) drivers
├── seg7_dec.v                 # Active-low common-anode 7-segment decoder
├── led_driver.v               # Outcome LEDG/LEDR and err_flag driver
├── vga_sync.v                 # 640x480 @ 59.5 Hz timing & RENDER_LAT=2 delay pipeline
├── vga_renderer.v             # 2-stage pipelined, framebuffer-less pixel renderer
├── race_anim.v                # Fixed-point (10.4) race physics, easing & sprint
├── celebrate_anim.v           # Finale timeline (rain_off) & 6 heart/drop particles
├── text_draw.v                # bin2bcd_seq & num_ascii4 helpers (+ legacy text_line)
├── jj_atlas.hex               # 256x256 RGB332 sprite atlas
├── jj_heads.hex               # 16 bubble headings (256x32, 4-bit palette)
├── jj_font.hex                # 2-bit anti-aliased 8x16 font ROM
├── hand_tracker_fpga.py       # Python OpenCV + MediaPipe hand-gesture UART sender
├── make_art.py                # Pillow generator for jj_*.hex and jj_preview.png
├── tb_uart_cv.v               # ModelSim testbench for UART + CV Neutral guard
├── tb_vga_frame.v             # ModelSim testbench dumping VGA scenes to .bmp
└── piano_test.v               # Standalone top-level harness for piano calibration
```

---

## Build, Run & Simulation

### 1. Quartus II Compilation & Programming
1. Open `project.qpf` in **Altera Quartus II** (make sure all `jj_*.hex` files remain in the same folder as `project.qpf`).
2. Compile with **Processing → Start Compilation** (`Ctrl+L`).
   - Target: `Cyclone IV E / EP4CE115F29C7`
   - Expected fit: ~16,903 LEs (15%), ~2,008 registers (2%), `158` pins (30%), `3,178,496` memory bits (80%), `108` 9-bit multipliers (20%), `0` PLLs.
3. Program the board:
   - Temporary (JTAG): load `build/project.sof` with `SW19` set to `RUN`.
   - Persistent (Active Serial): load `build/project.pof` to EPCS64 with `SW19` set to `PROG`, switch back to `RUN`, and power-cycle.

### 2. Running the Computer Vision Hand Tracker (Laptop)
```bash
pip install opencv-python mediapipe pyserial
python hand_tracker_fpga.py
```
Update `SERIAL_PORT` at the top of `hand_tracker_fpga.py` (default `"COM6"`) to match your USB-to-RS-232 adapter, then flip **`SW[1]` ON** on the DE2-115.

### 3. ModelSim Simulations
- **UART + CV Neutral Guard Testbench:**
  ```tcl
  vlib work
  vlog tb_uart_cv.v uart_baud_gen.v uart_rx.v cv_input.v input_mux.v
  vsim -c tb_uart_cv -do "run -all; quit"
  ```
- **VGA Frame Renderer Testbench (`SCENE = 0..11` → `frame_<SCENE>.bmp`):**
  ```tcl
  vlib work
  vlog tb_vga_frame.v vga_sync.v vga_renderer.v race_anim.v celebrate_anim.v font_rom.v text_draw.v
  vsim -c -gSCENE=8 tb_vga_frame -do "run -all; quit"
  ```

---

## Author

- **Mohammad Hussein Shaalan** (`202306286`) — Group: *Joey & the Juice*
- Lebanese American University · COE 425 Digital Systems Lab · Section 11 (Mr. Joey Angelil)
