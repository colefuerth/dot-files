# Local LLM servers on cole-desktop: the llama.cpp router (port, presets;
# services.llama-cpp there) and Basalt (basalt; its basalt.nix), plus a
# home-manager opencode setup that talks to both. cole-desktop uses it over
# localhost, cole-darwin over tailscale.
{ lib }:
rec {
  port = 8181;

  # Basalt is started by hand; see cole-desktop/basalt.nix. It serves these
  # one at a time, swapping to whichever a request names; the first loads at
  # start and is opencode's default.
  basalt = {
    port = 8282;
    context = 65536;
    models = [
      {
        alias = "Qwen4-35B-A3B-abliterated";
        # SC117's abliteration of the pack below (same size, Basalt >= 0.7.1):
        # 4/40 refusals with thinking off, 0/40 on high.
        repo = "SC117/Qwen4-35B-A3B-abliterated-Basalt";
        pack = "Qwen4-35B-A3B-abliterated-NVFP4.basalt";
      }
      {
        alias = "Qwen4-35B-A3B";
        repo = "jesdga/Qwen4-35B-A3B-Basalt";
        pack = "Qwen4-35B-A3B-NVFP4.basalt";
      }
    ];
  };

  # opencode's model list is generated from this too, so ids and context sizes
  # stay in sync.
  presets = {
    # MoE: llama.cpp's default --fit keeps attention on the GPU and spills experts
    # to RAM; the 10.7 GiB engram shard stays in RAM on its own. Don't set
    # n-gpu-layers, n-cpu-moe or override-tensor: any of them turns --fit off.
    "unsloth/Qwen4-35B-A3B-GGUF" = {
      hf-repo = "unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS"; # tag form pulls both shards
      alias = "Qwen4-35B-A3B";
      ctx-size = "65536"; # must be set, or --fit shrinks context instead of offloading
      no-mmproj = "true"; # text only; frees ~0.8 GiB VRAM
      temp = "1.0";
      top-p = "0.95";
      top-k = "20";
      min-p = "0.0";
      presence-penalty = "0.0";
      repeat-penalty = "1.0";
    };
    # Uncensored Qwen4: Heretic abliteration, 2/208 refusals, KL ~0.05 vs the
    # original. Same files and sizes as unsloth's above, so the same fit.
    "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF" = presets."unsloth/Qwen4-35B-A3B-GGUF" // {
      hf-repo = "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF";
      # a file, not the :UD-IQ4_XS tag, which also matches the repo's v2/ copy;
      # shard 2 comes along
      hf-file = "Qwen4-35B-A3B-Uncensored-Heretic-v3-UD-IQ4_XS-00001-of-00002.gguf";
      alias = "Qwen4-35B-A3B-Heretic";
    };
    "Jackrong/Qwopus3.6-27B-v2-MTP" = {
      hf-repo = "Jackrong/Qwopus3.6-27B-v2-MTP-GGUF";
      hf-file = "Qwopus3.6-27B-v2-MTP-Q3_K_M.gguf";
      alias = "Qwopus3.6-27B-v2-MTP";
      ctx-size = "32768";
      temp = "0.6";
      top-p = "0.95";
      top-k = "20";
      min-p = "0.0";
      presence-penalty = "1.5";
      repeat-penalty = "1.0";
    };
    "Jackrong/Qwopus3.5-9B-Coder-MTP" = {
      hf-repo = "Jackrong/Qwopus3.5-9B-Coder-MTP-GGUF";
      hf-file = "Qwopus3.5-9B-Coder-MTP-Q8_0.gguf";
      alias = "Qwopus3.5-9B-Coder-MTP";
      ctx-size = "81920";
      temp = "1.0";
      top-p = "0.95";
      top-k = "20";
      min-p = "0.0";
      presence-penalty = "1.5";
      repeat-penalty = "1.0";
    };
  };

  # Home-manager module. Claude Code-style TUI for the models above: `opencode`,
  # then ctrl+x m (or /models) to switch. First use of a model downloads it on
  # cole-desktop, and loading one evicts whatever model was loaded before.
  opencode = host: {
    programs.opencode = {
      enable = true;
      settings = {
        # the first prompt otherwise goes to llama.cpp, which can't load a model
        # while Basalt holds the GPU
        model = "basalt/${(builtins.head basalt.models).alias}";
        compaction.buffer = "25%"; # matches limit.output; the 32k Qwopus needs the room
        providers.llamacpp = {
          name = "llama.cpp (cole-desktop)";
          package = "@opencode/ai/providers/openai-compatible";
          settings = {
            baseURL = "http://${host}:${toString port}/v1";
            headerTimeout = false; # a model's first use downloads it before any reply
          };
          models = lib.mapAttrs' (
            id: p:
            let
              ctx = lib.toInt p.ctx-size;
            in
            lib.nameValuePair p.alias {
              modelID = id;
              name = p.alias;
              limit = {
                context = ctx;
                output = ctx / 4;
              };
            }
          ) presets;
        };
        providers.basalt = {
          name = "Basalt (cole-desktop)";
          package = "@opencode/ai/providers/openai-compatible";
          settings.baseURL = "http://${host}:${toString basalt.port}/v1";
          models = lib.listToAttrs (
            map (
              m:
              lib.nameValuePair m.alias {
                name = "${m.alias} (Basalt)";
                limit = {
                  inherit (basalt) context;
                  output = basalt.context / 4;
                };
              }
            ) basalt.models
          );
        };
      };
    };
  };
}
