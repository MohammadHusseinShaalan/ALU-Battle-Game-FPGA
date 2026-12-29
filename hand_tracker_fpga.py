import cv2
import time
import os
import math
import urllib.request
from collections import deque

import mediapipe as mp
from mediapipe.tasks import python as mp_python
from mediapipe.tasks.python.vision import HandLandmarker, HandLandmarkerOptions
from mediapipe.tasks.python.vision.core.vision_task_running_mode import VisionTaskRunningMode

# ── CONFIG ────────────────────────────────────────────────────────────────────
CAMERA_INDEX     = 0      # Change if your webcam is not the default (try 1, 2 …)
SMOOTHING_FRAMES = 6      # Short frame debounce to filter 1-frame landmark jitter

# Delay / dwell times (in seconds) before accepting a gesture:
DIGIT_HOLD_SECONDS   = 1.2   # Hold a digit (0-9) steadily this long before sending to FPGA
NEUTRAL_HOLD_SECONDS = 0.5   # Hold Neutral (10 fingers) this long to arm next gesture
NEUTRAL_NUMBER       = 10    # 10 fingers = Neutral (Ready for next gesture, NO digit registered)

# A finger counts as "extended" when its joint is straighter than this many degrees.
FINGER_ANGLE_THRESHOLD = 160   # index / middle / ring / pinky
THUMB_ANGLE_THRESHOLD  = 150   # thumb reference (spread distance check used below)
MODEL_PATH             = "hand_landmarker.task"
MODEL_URL              = (
    "https://storage.googleapis.com/mediapipe-models/"
    "hand_landmarker/hand_landmarker/float16/latest/hand_landmarker.task"
)

# ── FPGA UART SERIAL (DE2-115 RS-232 / 3.3V USB-UART) ─────────────────────────
ENABLE_SERIAL = True       # Set False to test vision only (no FPGA connected)
SERIAL_PORT   = "COM6"     # Check Windows Device Manager -> Ports (COM & LPT)
BAUD_RATE     = 9600       # Must match UART_BAUD in project.v (9600, 8N1)

# Single-byte ASCII protocol shared with cv_input.v on the DE2-115 FPGA:
#   '0'..'9' : Digit 0 through 9
#   'N'      : Neutral position (10 fingers -> Ready for next gesture, no digit)
#   'P'      : Confirm / Play (optional keyboard shortcut: Enter or Space)
#   'B'      : Backspace / Delete last digit (optional keyboard shortcut: Backspace)
CMD_NEUTRAL = "N"
CMD_PLAY    = "P"
CMD_BACK    = "B"

# ── HAND SKELETON CONNECTIONS (for drawing) ───────────────────────────────────
HAND_CONNECTIONS = [
    (0,1),(1,2),(2,3),(3,4),           # Thumb
    (0,5),(5,6),(6,7),(7,8),           # Index
    (0,9),(9,10),(10,11),(11,12),      # Middle
    (0,13),(13,14),(14,15),(15,16),    # Ring
    (0,17),(17,18),(18,19),(19,20),    # Pinky
    (5,9),(9,13),(13,17),              # Palm cross-connections
]

# ── MODEL DOWNLOAD ────────────────────────────────────────────────────────────

def ensure_model() -> None:
    if not os.path.exists(MODEL_PATH):
        print("Downloading hand landmark model (~9 MB) — one-time setup …")
        urllib.request.urlretrieve(MODEL_URL, MODEL_PATH)
        print("Download complete.")

# ── FINGER DETECTION ──────────────────────────────────────────────────────────

def angle_at(a, b, c) -> float:
    """Angle in degrees at vertex b formed by landmarks a-b-c."""
    bax, bay = a.x - b.x, a.y - b.y
    bcx, bcy = c.x - b.x, c.y - b.y
    dot  = bax * bcx + bay * bcy
    mag  = math.hypot(bax, bay) * math.hypot(bcx, bcy)
    if mag == 0:
        return 0.0
    cos = max(-1.0, min(1.0, dot / mag))
    return math.degrees(math.acos(cos))


def dist(a, b) -> float:
    """Straight-line distance between two landmarks."""
    return math.hypot(a.x - b.x, a.y - b.y)


FINGER_JOINTS = [
    (5, 6, 8),     # Index
    (9, 10, 12),   # Middle
    (13, 14, 16),  # Ring
    (17, 18, 20),  # Pinky
]


def fingers_up(landmarks) -> list:
    """Return [thumb, index, middle, ring, pinky] as 0/1 for one hand."""
    up = []
    thumb_open = dist(landmarks[4], landmarks[17]) > dist(landmarks[2], landmarks[17])
    up.append(1 if thumb_open else 0)

    for mcp, pip, tip in FINGER_JOINTS:
        straight = angle_at(landmarks[mcp], landmarks[pip], landmarks[tip])
        up.append(1 if straight > FINGER_ANGLE_THRESHOLD else 0)

    return up


def detect_number(result):
    """
    Sum extended fingers across visible hands (0..10).
    Returns None when NO hands are visible so lowering your hands never
    accidentally registers a '0' (closed fist with a visible hand = 0).
    """
    if not result.hand_landmarks:
        return None
    return min(sum(sum(fingers_up(hand)) for hand in result.hand_landmarks), 10)

# ── GESTURE DELAY + NEUTRAL (10) STATE MACHINE ────────────────────────────────

class GestureController:
    """
    Requires a continuous dwell delay before registering any gesture, and
    treats 10 fingers as the Neutral position:
      - state == "READY":
          Holding a stable digit 0..9 for DIGIT_HOLD_SECONDS sends that digit
          once and transitions to "WAIT_NEUTRAL".
          Holding 10 fingers stays READY (no digit registered).
      - state == "WAIT_NEUTRAL":
          Digits 0..9 are ignored so a held hand never double-registers.
          Holding 10 fingers (Neutral) for NEUTRAL_HOLD_SECONDS sends 'N' to
          re-arm the FPGA and transitions back to "READY".
    """
    def __init__(self,
                 digit_hold_s: float = DIGIT_HOLD_SECONDS,
                 neutral_hold_s: float = NEUTRAL_HOLD_SECONDS):
        self.digit_hold_s   = digit_hold_s
        self.neutral_hold_s = neutral_hold_s
        self.state          = "READY"   # "READY" or "WAIT_NEUTRAL"
        self.hold_value     = None
        self.hold_start     = None
        self.last_event_txt = "Show 0-9 to send | 10 = Neutral"
        self.last_event_ts  = 0.0

    def reset_to_ready(self, reason: str = "READY (Armed)") -> None:
        self.state          = "READY"
        self.hold_value     = None
        self.hold_start     = None
        self.last_event_txt = reason
        self.last_event_ts  = time.monotonic()

    def update(self, stable_number, now: float):
        """
        Feed the current smoothed number (0..10 or None if unstable / no hand).
        Returns (command_char_or_None, progress_0_to_1).
        """
        if stable_number is None:
            self.hold_value = None
            self.hold_start = None
            return None, 0.0

        if self.state == "READY":
            # 10 = Neutral position -> already ready, never registers a digit
            if stable_number == NEUTRAL_NUMBER:
                self.hold_value = None
                self.hold_start = None
                return None, 0.0

            # Digit 0..9: start or continue hold timer
            if stable_number != self.hold_value:
                self.hold_value = stable_number
                self.hold_start = now
                return None, 0.0

            elapsed = now - self.hold_start
            progress = min(1.0, elapsed / self.digit_hold_s)
            if elapsed >= self.digit_hold_s:
                digit_char = str(stable_number)
                self.state          = "WAIT_NEUTRAL"
                self.hold_value     = None
                self.hold_start     = None
                self.last_event_txt = f"SENT DIGIT: {digit_char} (show 10 for next)"
                self.last_event_ts  = now
                return digit_char, 1.0
            return None, progress

        else:  # self.state == "WAIT_NEUTRAL"
            # Ignore 0..9 until user shows 10 fingers (Neutral)
            if stable_number != NEUTRAL_NUMBER:
                self.hold_value = None
                self.hold_start = None
                return None, 0.0

            if self.hold_value != NEUTRAL_NUMBER:
                self.hold_value = NEUTRAL_NUMBER
                self.hold_start = now
                return None, 0.0

            elapsed = now - self.hold_start
            progress = min(1.0, elapsed / self.neutral_hold_s)
            if elapsed >= self.neutral_hold_s:
                self.state          = "READY"
                self.hold_value     = None
                self.hold_start     = None
                self.last_event_txt = "NEUTRAL (10) -> READY FOR NEXT DIGIT"
                self.last_event_ts  = now
                return CMD_NEUTRAL, 1.0
            return None, progress

# ── DRAWING ───────────────────────────────────────────────────────────────────

def draw_hands(frame, result) -> None:
    h, w = frame.shape[:2]
    for hand in result.hand_landmarks:
        pts = [(int(lm.x * w), int(lm.y * h)) for lm in hand]
        for a, b in HAND_CONNECTIONS:
            cv2.line(frame, pts[a], pts[b], (0, 200, 100), 2, cv2.LINE_AA)
        for x, y in pts:
            cv2.circle(frame, (x, y), 5, (255, 80, 0), -1)


def draw_overlay(frame, displayed_number, stable: bool, hand_count: int,
                 ctrl: GestureController, progress: float, serial_ok: bool) -> None:
    h, w = frame.shape[:2]

    # Top status banner
    cv2.rectangle(frame, (0, 0), (w, 56), (25, 25, 25), -1)
    if ctrl.state == "READY":
        state_txt   = "READY: Hold digit 0-9"
        state_color = (0, 220, 80)
    else:
        state_txt   = "LOCKED: Show 10 (Neutral) for next"
        state_color = (0, 190, 255)

    cv2.putText(frame, state_txt, (14, 36),
                cv2.FONT_HERSHEY_SIMPLEX, 0.78, state_color, 2, cv2.LINE_AA)
    ser_txt = f"FPGA:{SERIAL_PORT}" if serial_ok else "VISION ONLY"
    ser_col = (0, 220, 80) if serial_ok else (120, 120, 255)
    cv2.putText(frame, ser_txt, (w - 175, 36),
                cv2.FONT_HERSHEY_SIMPLEX, 0.65, ser_col, 2, cv2.LINE_AA)

    # Big center number display
    if displayed_number is None:
        num_label = "--"
        num_color = (150, 150, 150)
    elif displayed_number == NEUTRAL_NUMBER:
        num_label = "10 (NEUTRAL)"
        num_color = (255, 210, 0)
    else:
        num_label = str(displayed_number)
        num_color = (0, 220, 80) if (stable and ctrl.state == "READY") else (0, 165, 255)

    scale = 2.0 if displayed_number == NEUTRAL_NUMBER else 4.2
    cv2.putText(frame, num_label, (20, 155),
                cv2.FONT_HERSHEY_SIMPLEX, scale, num_color, 6, cv2.LINE_AA)

    # Dwell / hold progress bar
    bar_x, bar_y, bar_w, bar_h = 16, h - 78, w - 32, 22
    cv2.rectangle(frame, (bar_x, bar_y), (bar_x + bar_w, bar_y + bar_h), (60, 60, 60), -1)
    fill_w = int(bar_w * max(0.0, min(1.0, progress)))
    if fill_w > 0:
        bar_col = (255, 210, 0) if ctrl.state == "WAIT_NEUTRAL" else (0, 220, 80)
        cv2.rectangle(frame, (bar_x, bar_y), (bar_x + fill_w, bar_y + bar_h), bar_col, -1)
    cv2.rectangle(frame, (bar_x, bar_y), (bar_x + bar_w, bar_y + bar_h), (200, 200, 200), 1)

    # Last event + keyboard hints
    cv2.putText(frame, ctrl.last_event_txt, (16, h - 32),
                cv2.FONT_HERSHEY_SIMPLEX, 0.62, (230, 230, 230), 2, cv2.LINE_AA)
    cv2.putText(frame, f"Hands:{hand_count}  [Enter/Space]=Play  [Bksp]=Del  [R]=Arm  [Q]=Quit",
                (16, h - 10),
                cv2.FONT_HERSHEY_SIMPLEX, 0.48, (180, 180, 180), 1, cv2.LINE_AA)

# ── FPGA SERIAL CONNECTION ────────────────────────────────────────────────────

def open_serial():
    """Open the DE2-115 UART serial link (9600 baud, 8N1, no flow control)."""
    if not ENABLE_SERIAL:
        return None
    try:
        import serial  # pyserial
    except ImportError:
        print("[!] pyserial not installed — run: pip install pyserial. Running vision only.")
        return None
    try:
        link = serial.Serial(
            port=SERIAL_PORT,
            baudrate=BAUD_RATE,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=0.1,
            rtscts=False,
            dsrdtr=False,
        )
        time.sleep(0.2)
        link.reset_output_buffer()
        print(f"FPGA UART connected on {SERIAL_PORT} @ {BAUD_RATE} baud (8N1).")
        return link
    except Exception as e:
        print(f"[!] Could not open serial on {SERIAL_PORT}: {e}")
        print("    Running vision only. Fix SERIAL_PORT, or set ENABLE_SERIAL = False.")
        return None


def send_fpga(ser, cmd_char: str) -> None:
    """Send a single ASCII command byte ('0'-'9', 'N', 'P', 'B') to the FPGA."""
    if ser is None:
        print(f"[DRY-RUN] Would send to FPGA: {cmd_char!r}")
        return
    try:
        ser.write(cmd_char.encode("ascii"))
        ser.flush()
        print(f"Sent to FPGA: {cmd_char!r}")
    except Exception as e:
        print(f"[!] Serial write failed: {e}")

# ── MAIN LOOP ─────────────────────────────────────────────────────────────────

def main():
    ensure_model()

    options = HandLandmarkerOptions(
        base_options=mp_python.BaseOptions(model_asset_path=MODEL_PATH),
        running_mode=VisionTaskRunningMode.VIDEO,
        num_hands=2,
        min_hand_detection_confidence=0.75,
        min_hand_presence_confidence=0.75,
        min_tracking_confidence=0.60,
    )

    cap = cv2.VideoCapture(CAMERA_INDEX)
    if not cap.isOpened():
        raise RuntimeError(
            f"Cannot open camera index {CAMERA_INDEX}. "
            "Try changing CAMERA_INDEX at the top of the file."
        )

    ser     = open_serial()
    ctrl    = GestureController(DIGIT_HOLD_SECONDS, NEUTRAL_HOLD_SECONDS)
    history = deque(maxlen=SMOOTHING_FRAMES)

    # Sync FPGA cv_input to READY at startup
    if ser is not None:
        send_fpga(ser, CMD_NEUTRAL)

    t0      = time.monotonic()
    last_ts = 0

    with HandLandmarker.create_from_options(options) as detector:
        while True:
            ok, frame = cap.read()
            if not ok:
                print("Frame read failed — exiting.")
                break

            frame = cv2.flip(frame, 1)
            rgb   = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)

            now = time.monotonic()
            timestamp_ms = max(last_ts + 1, int((now - t0) * 1000))
            last_ts = timestamp_ms

            mp_image = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
            result   = detector.detect_for_video(mp_image, timestamp_ms)

            hand_count = len(result.hand_landmarks)
            raw_number = detect_number(result)
            history.append(raw_number)

            stable = (
                len(history) == SMOOTHING_FRAMES
                and raw_number is not None
                and len(set(history)) == 1
            )
            stable_number = raw_number if stable else None

            cmd_to_send, progress = ctrl.update(stable_number, now)
            if cmd_to_send is not None:
                send_fpga(ser, cmd_to_send)

            if result.hand_landmarks:
                draw_hands(frame, result)

            draw_overlay(
                frame,
                raw_number,
                stable,
                hand_count,
                ctrl,
                progress,
                ser is not None,
            )
            cv2.imshow("ALU Battle - Hand Gesture Input (FPGA)", frame)

            key = cv2.waitKey(1) & 0xFF
            if key in (ord("q"), ord("Q")):
                break
            elif key in (13, 10, 32):   # Enter or Space -> Confirm / Play
                send_fpga(ser, CMD_PLAY)
                ctrl.reset_to_ready("SENT: PLAY (Confirm)")
            elif key in (8, 127):       # Backspace -> Delete last digit
                send_fpga(ser, CMD_BACK)
                ctrl.reset_to_ready("SENT: BACKSPACE (Delete)")
            elif key in (ord("r"), ord("R")):
                send_fpga(ser, CMD_NEUTRAL)
                ctrl.reset_to_ready("MANUAL ARM -> READY")

    cap.release()
    cv2.destroyAllWindows()
    if ser is not None:
        ser.close()


if __name__ == "__main__":
    main()
