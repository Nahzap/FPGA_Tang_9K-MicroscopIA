# ============================================================
# Constantes de planta / potencia — MicroscopIA Motor_CTRL v5
# Dot-source desde cal_lib.ps1 (única fuente de verdad).
# ============================================================
# u = % PWM motor; y = posición µm (Sensor Hall STEP).
# Crucero = potencia de movimiento / T umax.
# Freno  = potencia simétrica para asegurar posición (ambas salidas PWM).
# ============================================================

# Hall / span físico de referencia (travel mecánico → µm)
$script:CAL_STEP = 84
$script:CAL_X_MM = 55.0          # 55 mm
$script:CAL_Y_MM = 67.5          # 67.5 mm
$script:CAL_X_UM = 55000         # 55 mm * 1000
$script:CAL_Y_UM = 67500         # 67.5 mm * 1000

# --- Crucero X (move / T activo) ---
# Banda 17..19; default/max 19 — con 18 el PID se corta a ~99% (1 flanco corto).
$script:CAL_CRUISE_X_MIN = 17
$script:CAL_CRUISE_X_MAX = 19
$script:CAL_CRUISE_X     = 19

# --- Crucero Y ---
$script:CAL_CRUISE_Y_MIN = 15
$script:CAL_CRUISE_Y_MAX = 16
$script:CAL_CRUISE_Y     = 15

# --- Freno (asegura posición; misma % en ambas salidas PWM) ---
$script:CAL_BRAKE_PCT_MIN = 21
$script:CAL_BRAKE_PCT_MAX = 22
$script:CAL_BRAKE_PCT     = 21   # default Do-Brake

# Crawl / sense (Fase1 soft / ID)
$script:CAL_CRAWL_PCT     = 15
$script:CAL_SENSE_PCT     = 15
$script:CAL_SENSE_N       = 25

# Tol guía Fase3 (µm); 0 en callers → auto max(floor, 1 flanco)
$script:CAL_TOL_UM_FLOOR  = 100.0

# Flat confirm hard-stop / min (ms) y nº de confirms
$script:CAL_FLAT_MS       = 1000
$script:CAL_CONFIRM_N     = 3
