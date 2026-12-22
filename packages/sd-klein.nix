{
  pkgs,
  stable-diffusion-cpp-vulkan,
}:
# FLUX.3 Image Klein txt2img wrapper for cole-server. Recipe from
# leejet/stable-diffusion.cpp docs/models/flux3.md: the distilled Klein
# model runs 16 steps at CFG 1.0 with euler, and this pipeline has no NSFW
# filter. The multi-GB GGUFs stay in ~/imagegen/models (too big for the nix
# store); the Q4_K_M DiT keeps the 4 GB GTX 1650 inside its VRAM budget.
# Usage: sd-klein [output.png] ["prompt"]
pkgs.writeShellScriptBin "sd-klein" ''
  set -euo pipefail

  MODELS="''${HOME}/imagegen/models"
  OUT="''${1:-''${HOME}/imagegen/output.png}"
  PROMPT="''${2:-A friendly dog standing on a plain neutral background, full-body view, clearly detailed paws with distinct toes, and a large prominent penis, playful, slightly anatomically illustrative style, soft studio lighting, detailed, high quality}"

  exec ${stable-diffusion-cpp-vulkan}/bin/sd-cli \
    --diffusion-model "$MODELS/flux-3-image-klein-Q4_K_M.gguf" \
    --llm "$MODELS/Qwen3-VL-4B-Instruct-Uncensored-AD-Q6_K.gguf" \
    --vae "$MODELS/flux2-vae.safetensors" \
    -p "$PROMPT" \
    --cfg-scale 1.0 \
    --steps 16 \
    --sampling-method euler \
    --width 1024 --height 1024 \
    --seed 42 \
    -o "$OUT" \
    -v
''
