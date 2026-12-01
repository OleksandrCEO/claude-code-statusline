#!/bin/sh

SHOW_TOKENS=false
BAR_STYLE=pacman
# --ollama: local models have no rate limits, so show where Ollama keeps the model (GPU vs CPU) instead
SHOW_OLLAMA=false
for arg in "$@"; do
  case "$arg" in
    --tokens) SHOW_TOKENS=true ;;
    --bar=*) BAR_STYLE="${arg#--bar=}" ;;
    --ollama) SHOW_OLLAMA=true ;;
  esac
done

input=$(cat)

# Pass the input data safely through environment variables
export PLUGIN_JSON_INPUT="$input"
export PLUGIN_SHOW_TOKENS="$SHOW_TOKENS"
export PLUGIN_BAR_STYLE="$BAR_STYLE"
export PLUGIN_SHOW_OLLAMA="$SHOW_OLLAMA"

python3 -c '
import os, sys, json, datetime

input_data = os.environ.get("PLUGIN_JSON_INPUT", "").strip()
show_tokens = os.environ.get("PLUGIN_SHOW_TOKENS", "false") == "true"
bar_style = os.environ.get("PLUGIN_BAR_STYLE", "pacman")
show_ollama = os.environ.get("PLUGIN_SHOW_OLLAMA", "false") == "true"

if not input_data:
    print("🌳 No Data | 🌿 0% | ⏰ --", end="")
    sys.exit(0)

try:
    data = json.loads(input_data)
except Exception:
    print("🌳 Parse Error | 🌿 0% | ⏰ --", end="")
    sys.exit(0)

# 1. Parse Model
model_data = data.get("model") or {}  # agy sends null until a model is selected
model = model_data.get("display_name", "") if isinstance(model_data, dict) else str(model_data)
if not model or model == "{}":
    model = "Unknown Model"

# 2. Parse Context Window
cw = data.get("context_window") or {}
used = cw.get("used_percentage")
usage_str = str(int(used)) + "%" if used is not None else "0%"

# 3. Parse Session Tokens
total_in = cw.get("total_input_tokens", 0) or 0
total_out = cw.get("total_output_tokens", 0) or 0

def fmt_tokens(n: int) -> str:
    if n >= 1_000_000:
        return f"{n / 1_000_000:.1f}m"
    if n >= 1_000:
        return f"{n / 1_000:.0f}k"
    return str(n)

tokens_str = fmt_tokens(total_in) + " in / " + fmt_tokens(total_out) + " out"

# 4. Parse Rate Limits
rl = data.get("rate_limits") or {}
rl_5h = rl.get("five_hour") or {}
pct = rl_5h.get("used_percentage")
reset_ts = rl_5h.get("resets_at")
limit_name = "5h"
reset_fmt = "%H:%M"

# agy (Antigravity CLI) reports quota buckets instead: show the most used one
buckets = [(b["remaining_fraction"], name, b) for name, b in (data.get("quota") or {}).items()
           if isinstance(b, dict) and b.get("remaining_fraction") is not None and not b.get("disabled")]
if pct is None and buckets:
    left, name, bucket = min(buckets, key=lambda b: b[0])
    pct = 100 - left * 100
    limit_name = "7d" if "weekly" in name else name
    secs = bucket.get("reset_in_seconds")
    if secs is not None:
        reset_ts = datetime.datetime.now().timestamp() + secs
        if secs >= 86400:
            reset_fmt = "%d.%m %H:%M"

rate_limit_str = "--"
rate_limit_icon = "⏰"
if pct is not None:
    pct_int = int(pct)

    # Icon follows the season: calm up to 50%, autumn after, late autumn from 90%
    if pct_int >= 90: rate_limit_icon = "🍁"
    elif pct_int > 50: rate_limit_icon = "🍂"

    # Define colors
    if pct_int >= 90: color = "\033[38;5;160m"   # RED (Red3)
    elif pct_int >= 70: color = "\033[38;5;214m" # YELLOW (Orange1)
    else: color = "\033[90m"                     # GRAY (Dark Gray) for normal state
    reset_color = "\033[0m"

    # Calculate reset time (24-hour format)
    reset_time = "--"
    if reset_ts:
        try:
            dt = datetime.datetime.fromtimestamp(reset_ts)
            reset_time = dt.strftime(reset_fmt)
        except Exception:
            pass

    # Draw progress bar
    width = 10
    filled = int((pct_int * width) / 100)

    if bar_style == "pacman":
        dim = "\033[38;2;60;60;60m"
        eaten = max(filled - 1, 0) if filled > 0 else 0
        uneaten = (width - filled) if filled > 0 else (width - 1)
        bar = dim + "·" * eaten + color + "ᗧ" + "•" * uneaten + reset_color
    elif bar_style == "none":
        bar = ""
    else:
        bar = "█" * filled + "░" * (width - filled)

    if bar_style == "none":
        rate_limit_str = color + limit_name + " " + str(pct_int) + "% resets " + reset_time + reset_color
    else:
        rate_limit_str = color + limit_name + " " + bar + " " + str(pct_int) + "% resets " + reset_time + reset_color

# 5. Ollama placement: share of the loaded model that sits in VRAM (the rest runs on CPU)
def ollama_str() -> str:
    import urllib.request
    base = os.environ.get("ANTHROPIC_BASE_URL", "http://127.0.0.1:11434").rstrip("/")
    try:
        with urllib.request.urlopen(base + "/api/ps", timeout=0.5) as resp:
            loaded = json.load(resp).get("models", [])
    except Exception:
        return "ollama offline"
    if not loaded:
        return "idle"
    m = loaded[0]
    size = m.get("size") or 0
    gpu = int(100 * (m.get("size_vram") or 0) / size) if size else 0
    return "GPU " + str(gpu) + "% · " + f"{size / 1e9:.1f} GB"

# Build output
parts = ["🌳 " + model, "🌿 " + usage_str]
if show_tokens:
    parts.append("🦥 " + tokens_str)
parts.append("⚡ " + ollama_str() if show_ollama else rate_limit_icon + " " + rate_limit_str)
print(" | ".join(parts), end="")
'
