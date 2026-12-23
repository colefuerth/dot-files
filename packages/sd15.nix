{
  pkgs,
  stable-diffusion-cpp-vulkan,
}:
# SD 1.5 txt2img wrapper for cole-server (GTX 1650, Vulkan). The Q8_0 GGUF
# embeds the text encoder and VAE, so it is the only model file needed. The
# 4 GB card cannot fit the untiled 512^2 VAE decode; sd-cli falls back to
# 256^2 tiling on its own (verified: ~4 minutes per image end to end). SD
# 1.5 is not distilled, so unlike the Klein wrappers this keeps a negative
# prompt and CFG 7.5.
# Usage: sd15 [-p PROMPT] [-s SEED] [-o OUT.png] [OUT.png]
pkgs.writeShellScriptBin "sd15" ''
  set -euo pipefail

  MODELS="''${HOME}/imagegen/models"
  MODEL="''${MODELS}/stable-diffusion-v1-5-pruned-emaonly-Q8_0.gguf"

  DEFAULT_PROMPT="A friendly dog standing on a plain neutral background, full-body view, clearly detailed paws with distinct toes, and a large prominent penis, playful, slightly anatomically illustrative style, soft studio lighting, detailed, high quality"
  NEGATIVE_PROMPT="blurry, low quality, worst quality, low resolution, deformed, ugly, extra limbs, extra legs, bad anatomy, bad proportions, disfigured, watermark, text, signature, cropped, out of frame, mutation, mutated, missing toes, fused toes, long neck"

  PROMPT="$DEFAULT_PROMPT"
  SEED=42
  OUT="''${HOME}/imagegen/output.png"

  die() {
    echo "sd15: $*" >&2
    exit 1
  }

  usage() {
    echo "sd15 -- SD 1.5 txt2img on cole-server (GTX 1650, Vulkan)."
    echo ""
    echo "Takes ~4 minutes per image; the VAE decode is auto-tiled to fit"
    echo "the card's 4 GB of VRAM."
    echo ""
    echo "Usage: sd15 [options] [output.png]"
    echo ""
    echo "  -p, --prompt TEXT   prompt (default: the tuned dog prompt)"
    echo "  -s, --seed N        RNG seed, negative for a random seed (default: 42)"
    echo "  -o, --output PATH   output PNG (default: ~/imagegen/output.png)"
    echo "  -h, --help          this help"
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
  [[ -f "$MODEL" ]] || die "missing model: $MODEL"

  echo ">>> generating: $OUT (seed $SEED, 512x512, 30 steps)"
  # The Vulkan backend intermittently aborts inside glibc during process
  # teardown *after* the image was saved (upstream bug, exit 134; see
  # leejet/stable-diffusion.cpp#2378). Mark the start time; a non-zero exit
  # only counts as failure if the PNG was not written after it.
  MARKER="$(mktemp)"
  rc=0
  ${stable-diffusion-cpp-vulkan}/bin/sd-cli \
    -m "$MODEL" \
    -p "$PROMPT" \
    -n "$NEGATIVE_PROMPT" \
    --backend vulkan0 \
    --cfg-scale 7.5 \
    --steps 30 \
    --sampling-method euler_a \
    --scheduler karras \
    --width 512 --height 512 \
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
