{
  pkgs,
  stable-diffusion-cpp-vulkan,
}:
# FLUX.3 Image Klein txt2img wrapper for cole-desktop -- the desktop
# counterpart of sd-klein.nix (same "sd-klein" binary name, Q5_K_M DiT
# instead of the server's Q4_K_M streaming variant). The Q5_K_M model fits
# wholly in the RTX 5070 Ti's VRAM, but only once basalt is out of it: this
# wrapper snapshots basalt's /health, unloads it if loaded, generates, and
# reloads it on exit via an EXIT trap -- basalt comes back even if
# generation dies or you Ctrl-C. Basalt requests stall while it is
# unloaded (the reload takes ~20s), so run this as one command and let it
# finish.
# Usage: sd-klein [-p PROMPT] [-s SEED] [-o OUT.png] [OUT.png]
pkgs.writeShellScriptBin "sd-klein" ''
  set -euo pipefail

  BASE_URL="''${BASALT_URL:-http://localhost:8282}"
  MODELS="''${HOME}/imagegen/models"

  DEFAULT_PROMPT="A friendly dog standing on a plain neutral background, full-body view, clearly detailed paws with distinct toes, and a large prominent penis, playful, slightly anatomically illustrative style, soft studio lighting, detailed, high quality"

  PROMPT="$DEFAULT_PROMPT"
  SEED=42
  OUT="''${HOME}/imagegen/output.png"

  die() {
    echo "sd-klein: $*" >&2
    exit 1
  }

  usage() {
    echo "sd-klein -- FLUX.3 Klein txt2img on cole-desktop (RTX 5070 Ti, Vulkan)."
    echo ""
    echo "Swaps basalt out of VRAM for the generation and back afterwards;"
    echo "basalt requests stall while it is unloaded, so let the script finish."
    echo ""
    echo "Usage: sd-klein [options] [output.png]"
    echo ""
    echo "  -p, --prompt TEXT   prompt (default: the tuned dog prompt)"
    echo "  -s, --seed N        RNG seed, negative for a random seed (default: 42)"
    echo "  -o, --output PATH   output PNG (default: ~/imagegen/output.png)"
    echo "  -h, --help          this help"
    echo ""
    echo "Environment: BASALT_URL overrides the basalt endpoint"
    echo "             (default: http://localhost:8282)"
  }

  POSITIONAL=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p | --prompt)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        PROMPT="$2"
        shift 2
        ;;
      -s | --seed)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        SEED="$2"
        shift 2
        ;;
      -o | --output)
        [[ $# -ge 2 ]] || die "$1 requires a value"
        OUT="$2"
        shift 2
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      --)
        shift
        POSITIONAL+=("$@")
        break
        ;;
      -*)
        usage >&2
        die "unknown option: $1"
        ;;
      *)
        POSITIONAL+=("$1")
        shift
        ;;
    esac
  done
  if [[ ''${#POSITIONAL[@]} -gt 1 ]]; then
    usage >&2
    die "too many arguments"
  fi
  if [[ ''${#POSITIONAL[@]} -eq 1 ]]; then
    OUT="''${POSITIONAL[0]}"
  fi
  [[ "$SEED" =~ ^-?[0-9]+$ ]] || die "--seed must be an integer, got: $SEED"
  mkdir -p "$(dirname "$OUT")"

  # Fail before touching VRAM if the models are not where they belong.
  for f in \
    flux-3-image-klein-Q5_K_M.gguf \
    Qwen3-VL-4B-Instruct-Uncensored-AD-Q6_K.gguf \
    flux2-vae.safetensors
  do
    [[ -f "$MODELS/$f" ]] || die "missing model: $MODELS/$f"
  done

  # --- basalt VRAM swap -----------------------------------------------------
  # Snapshot health first: unload only if basalt is actually loaded, and
  # reload only if we were the ones who unloaded it. UNLOADED is set before
  # the unload request because /load is idempotent: if the unload itself
  # fails (e.g. 409 busy), the trap's reload is a fast no-op.
  UNLOADED=0
  restore_basalt() {
    local rc=$?
    if [[ "$UNLOADED" -eq 1 ]]; then
      echo ">>> reloading basalt into VRAM (~20s)..."
      if curl -sS --max-time 300 -X POST "$BASE_URL/load" \
        -H 'Content-Type: application/json' -d '{}' >/dev/null; then
        echo ">>> basalt restored"
      else
        echo ">>> WARNING: basalt reload failed; it may still be unloaded" >&2
      fi
    fi
    return "$rc"
  }
  trap restore_basalt EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if HEALTH="$(curl -sS --max-time 5 "$BASE_URL/health" 2>/dev/null)"; then
    if grep -q '"loaded"[[:space:]]*:[[:space:]]*true' <<<"$HEALTH"; then
      echo ">>> unloading basalt from VRAM..."
      UNLOADED=1
      STATUS="$(
        curl -sS --max-time 120 -o /dev/null -w '%{http_code}' \
          -X POST "$BASE_URL/unload" \
          -H 'Content-Type: application/json' -d '{}'
      )" || true
      [[ "$STATUS" = 200 ]] ||
        die "basalt /unload returned HTTP $STATUS (busy with a request? run again when idle)"
    fi
  else
    echo ">>> basalt not reachable at $BASE_URL; generating without a VRAM swap" >&2
  fi

  # --- generate -------------------------------------------------------------
  echo ">>> generating: $OUT (seed $SEED, 1024x1024, 16 steps)"
  # The Vulkan backend intermittently aborts inside glibc during process
  # teardown *after* the image was saved (upstream bug, exit 134; see
  # leejet/stable-diffusion.cpp#2378). Mark the start time; a non-zero exit
  # only counts as failure if the PNG was not written after it.
  MARKER="$(mktemp)"
  rc=0
  ${stable-diffusion-cpp-vulkan}/bin/sd-cli \
    --diffusion-model "$MODELS/flux-3-image-klein-Q5_K_M.gguf" \
    --llm "$MODELS/Qwen3-VL-4B-Instruct-Uncensored-AD-Q6_K.gguf" \
    --vae "$MODELS/flux2-vae.safetensors" \
    --backend vulkan0 \
    -p "$PROMPT" \
    --cfg-scale 1.0 \
    --steps 16 \
    --sampling-method euler \
    --width 1024 --height 1024 \
    --seed "$SEED" \
    -o "$OUT" \
    -v || rc=$?
  if [[ "$rc" -ne 0 ]] && [[ -f "$OUT" && "$OUT" -nt "$MARKER" ]]; then
    echo ">>> WARNING: sd-cli aborted during teardown (rc=$rc) after the image" >&2
    echo "    was written -- known Vulkan teardown bug" >&2
    echo "    (leejet/stable-diffusion.cpp#2378); treating as success: $OUT" >&2
    rc=0
  fi
  rm -f "$MARKER"
  [[ "$rc" -eq 0 ]] || exit "$rc"
  echo ">>> done: $OUT"
''
