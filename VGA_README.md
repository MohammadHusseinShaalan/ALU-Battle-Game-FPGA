# ALU Battle – VGA "Joey & the Juice" restyle

## 0. What changed (and what did not)
Only the VGA **animation** files were changed:

| File | Status |
|---|---|
| `vga_renderer.v` | rewritten (same ports, same latency `RENDER_LAT = 2`) |
| `race_anim.v` | smoother motion inside (same ports) |
| `celebrate_anim.v` | result-sequence timer + hearts (same ports) |
| `jj_atlas.hex`, `jj_heads.hex`, `jj_font.hex` | **new** art ROMs |
| `make_art.py`, `jj_preview.png` | **new**: art generator and a picture of the art |

`project.v`, `project.qsf`, `project.sdc`, `game_fsm.v`, the timers, IR, LCD, 7-segment, LEDs,
audio / piano boost, `vga_sync.v`, `text_draw.v`, `font_rom.v` and the testbench are **byte-for-byte
the same**. The old placeholder sprites (`face_*.hex`, `body_*.hex`, `car.hex`, `drink.hex`,
`sweet.hex`) are still in the folder but no longer used.

## 1. Install
Extract into a NEW empty folder, open `project.qpf`, compile (Ctrl+L). Flow Summary:

| Item | Expected |
|---|---|
| Family / Device | Cyclone IV E / EP4CE115F29C7 |
| Total pins | 149 |
| Total memory bits | about 1,605,632 (≈ 40 %) |
| Embedded multipliers | some (scaling, circles, ellipses) |
| Errors | 0 |

The `.hex` files must stay in the project folder (next to `project.qpf`). Program as before:
`build\project.pof`, SW19 PROG → Start → SW19 RUN → power off/on.

TimeQuest note: the layout registers (text positions, sprite positions) are recomputed every
clock but only change between frames, and the pixel pipeline registers only change every second
clock (`pix_en`). If TimeQuest reports a small negative slack on paths that START at
`vga_renderer` layout registers, that is expected for this style of design and does not affect
the picture (the original renderer used the same pattern).

## 2. The screens
| State | Screen |
|---|---|
| 0, 1 | Title: badge, bouncing **ALU BATTLE**, both cars with their drivers, VS, round score |
| 9 | **Pick your track**: two cards, each with a live mini track and two racers lapping it; the chosen card lifts, the other greys out |
| 10, 11 | **Choose your racer**: diagonal pink / mint split, big faces, stat bars filling up, P1 / P2 tags |
| 2 (first ~1.2 s) | **VS slam**: faces slide in, VS zooms down with a shake (skipped as soon as P1 presses a key) |
| 2, 3 | **Pick your blend**: blender + Apple ADD, Berry SUB, Mango MUL, Dragon DIV; state 3 = blending with the countdown |
| 4, 5, 6 | Race track + HUD: equation, juice-cup timer that drains, progress straw; state 6 adds the **piano boost strip** (4 note chips + mini keyboard; next key glows, wrong key shakes, "BOOST! +10s" and the cup refills) |
| 7 | The race: parallax city, crowd with camera flashes, scrolling JOEY & THE JUICE banner, eased lead changes, speed lines, **GO!** |
| 8 | Final sprint → white flash → **PHOTO FINISH** (freeze, spotlight, viewfinder) → pink **juice wipe** → results card (winner, "Freshly squeezed!", answer, score), loser **squeezed** with dizzy stars, confetti and hearts |

Joey is always pink, Juice is always mint (car paint, runner shirt, lane tags).
The round score is first to 3 ("CHAMPION!"); KEY0 does not clear it, so it carries across rounds.

## 3. Files
| File | Purpose |
|---|---|
| `vga_renderer.v` | all screens (+ `jj_text` text line, `jj_rom_dp` dual-port ROM) |
| `race_anim.v` | scroll, fixed-point racer positions, easing, sprint, crossed/freeze, LFSR, frame counter |
| `celebrate_anim.v` | result sequence timer (`rain_off` port), 6 heart / drop particles |
| `jj_atlas.hex` | 256x256 sprite atlas, RGB332 (faces, fruits, car, cups, names, runners, badge, banner) |
| `jj_heads.hex` | 16 bubble headings 256x32, 4-bit colours |
| `jj_font.hex` | 8x16 font with smooth edges (2 bits per pixel), upper + lower case, × ÷ ✓ |
| `make_art.py` | regenerates the three `.hex` files and `jj_preview.png` (Pillow + the free Poppins font) |

## 4. How it is built
* **No framebuffer**, as before: every pixel is computed from (hcount, vcount).
* **Sprite layers** (8 + 2 headings): each layer has a position and a scale factor k; the art pixel
  is `(screen offset × k) >> 5` (k = 32 → 1x, 16 → 2x, 8 → 4x, 11 → ≈3x). Animating k gives the VS
  zoom and the squeezed loser. Recolour keys in the atlas: `1C`/`10` → racer paint (pink or mint),
  `03` → cup liquid (shown only below the liquid line).
* **Text**: 9 text slots, one font lookup per pixel; the 2-bit coverage blends the text colour with
  the pixel underneath (smooth edges).
* **Procedural art**: dithered gradients (4x4 Bayer), rounded panels with shadows, ellipses (mini
  tracks), rays, crowd / skyline / confetti from a hash of the cell position, juice wave from a sine
  table.
* **Easing**: small lookup tables (smoothstep / ease-out-back) indexed by frame counters.

## 5. Report: registers and signals that control each animation
All animation registers update once per frame (`frame_tick`, or a change of `frame_cnt` inside the
renderer), except the LFSR (every clock).

| # | Animation | Module | Registers / counters | Controlling signals |
|---|---|---|---|---|
| 1 | Track scroll + parallax | `race_anim`, `vga_renderer` | `scroll` += 4 px/frame; city at `scroll/4`, crowd and banner at `scroll/2`, track at `scroll` | `state == S_SUSPENSE` |
| 2 | Lead changes (eased) | `race_anim` | `p1f`, `p2f` (10.4 fixed point), targets `t1`, `t2`, `lead`; `x += (target − x)/8` | `sec_left` change, `lfsr` |
| 3 | Sprint | `race_anim` | winner speed `wv` += 0.375 px/frame² up to 8; loser `lv` −= 0.125 px/frame²; `crossed` freezes all motion | `S_RESULT`, `outcome` → `winner_p2` |
| 4 | Result sequence | `celebrate_anim` | `rain_off` = frames since `crossed` (0–255): 0–1 flash, 2–39 photo finish, 40–55 juice wipe, 52+ card, 60+ squeeze, confetti | `S_RESULT && crossed` |
| 5 | Hearts / drops | `celebrate_anim` | 6 × {`px`, `py`, `vx`, `vy`, `alive`}, gravity + wobble, spawn at the card face from frame 64 | `active`, `lfsr`, `frame_cnt` |
| 6 | Card / heading / wipe / squeeze | `vga_renderer` | tables `tab_card`, `tab_photo_y`, `tab_wipe`, `tab_squash` indexed by `rain_off` | `rain_off` |
| 7 | VS slam | `vga_renderer` | `st_t` (frames in the state) → `tab_slide`, `tab_vs_k`, `tab_vs_x/y` | `state == S_OP_SELECT`, `op_sel` |
| 8 | Selection lift / stat bars | `vga_renderer` | `sel_t` (frames since a selection changed) → `tab_lift`, bar fill | `mode_reg/ok`, `char_p1/ok`, `op_reg/sel` |
| 9 | Mini-track laps | `vga_renderer` | `lap_l`, `lap_r` (+1 or +3 per frame) → sine table → dot position on the ellipse | `mode_ok`, `mode_reg` |
| 10 | Timer cup | `vga_renderer` | `cup_lvl` eases to 3·`sec_left`+4 (refills after a boost) | `sec_left` |
| 11 | Piano strip | `vga_renderer` | `boost_t` (frames since boost), `wrong_t` (frames since `seq_pos` went down) | `melody`, `seq_pos`, `boost_used` |
| 12 | Progress straw | `vga_renderer` | `prog1`, `prog2` eased toward (time in race + lead) | `p1_x`, `p2_x`, `sec_left` |
| 13 | Blender | `vga_renderer` | `blend_lvl` eases to 14 / 70 / 150 px; swirl phase from `frame_cnt` | `op_sel`, `state == S_OP_WAIT` |
| 14 | Round score | `vga_renderer` | `sc_joey`, `sc_juice` (no reset, first to 3) | entering `S_RESULT`, `winner_p2`, `char_p1/p2` |
| 15 | Legs / wheels / bobbing | `vga_renderer` | runner frame = `frame_cnt[3:2]` (4-frame cycle), bob from the sine table | `p1_moving`, `p2_moving` |

## 6. Simulation (ModelSim)
The old testbench still works unchanged:
```
vlib work
vlog tb_vga_frame.v vga_sync.v vga_renderer.v race_anim.v celebrate_anim.v font_rom.v text_draw.v
vsim -c -gSCENE=8 tb_vga_frame -do "run -all; quit"
```
Run it in the project folder (it needs the `jj_*.hex` files). The renderer is bigger than before,
so one scene takes several minutes in ModelSim.
