{
  config,
  dotFilesPackages,
  lib,
  pkgs,
  username,
  inputs,
  ...
}:
let
  wallpaperIds = import ../../common/wallpaper-engine-ids.nix { };

  # llama.cpp router presets (services.llama-cpp below). opencode's model list
  # is generated from this too, so ids and context sizes stay in sync.
  llamaPresets = {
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
    "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF" =
      llamaPresets."unsloth/Qwen4-35B-A3B-GGUF"
      // {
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

  # Switch the onboard ALC1220 to a duplex profile and select the line-in
  # port before starting the loopback. Without this, the analog input source
  # doesn't exist and pw-loopback silently falls back to the default source
  # (the G733 mic), so `tv on` ends up looping the headset mic instead.
  tvLoopbackPrepare = pkgs.writeShellApplication {
    name = "tv-loopback-prepare";
    runtimeInputs = with pkgs; [
      alsa-utils
      pipewire
      python3
      wireplumber
    ];
    text = ''
      export DEVICE_NAME="alsa_card.pci-0000_2f_00.4"
      export PROFILE_NAME="output:analog-surround-51+input:analog-stereo"
      export ROUTE_NAME="analog-input-linein"
      SOURCE_NAME="alsa_input.pci-0000_2f_00.4.analog-stereo"

      mapfile -t result < <(pw-dump | python3 -c '
      import json, os, sys
      data = json.load(sys.stdin)
      target_dev = os.environ["DEVICE_NAME"]
      target_profile = os.environ["PROFILE_NAME"]
      target_route = os.environ["ROUTE_NAME"]
      dev_id = ""
      profile_idx = ""
      route_idx = ""
      for obj in data:
          info = obj.get("info") or {}
          props = info.get("props") or {}
          if props.get("device.name") != target_dev:
              continue
          dev_id = obj["id"]
          params = info.get("params") or {}
          for p in params.get("EnumProfile", []):
              if p.get("name") == target_profile:
                  profile_idx = p.get("index")
                  break
          for r in params.get("EnumRoute", []):
              if r.get("name") == target_route:
                  route_idx = r.get("index")
                  break
          break
      print(dev_id)
      print(profile_idx)
      print(route_idx)
      ')

      DEV_ID="''${result[0]:-}"
      PROFILE_IDX="''${result[1]:-}"
      ROUTE_IDX="''${result[2]:-}"

      if [[ -z "$DEV_ID" || -z "$PROFILE_IDX" ]]; then
          echo "tv-loopback: could not locate device $DEVICE_NAME or profile $PROFILE_NAME" >&2
          exit 1
      fi

      wpctl set-profile "$DEV_ID" "$PROFILE_IDX"

      for _ in $(seq 1 30); do
          if pw-cli ls Node 2>/dev/null | grep -q "node.name = \"$SOURCE_NAME\""; then
              break
          fi
          sleep 0.1
      done

      if [[ -n "$ROUTE_IDX" ]]; then
          pw-cli set-param "$DEV_ID" Route "{ index: $ROUTE_IDX, direction: Input, save: true }" >/dev/null || true
      fi

      amixer -c 1 set 'Line Boost' 0% >/dev/null 2>&1 || true
      amixer -c 1 set 'Capture' 50% >/dev/null 2>&1 || true
    '';
  };
in
{
  imports = [
    ../../common/wallpaper-engine.nix
    ../../common
    ../../common/audio.nix
    ../../common/bluetooth.nix
    ../../common/cachix.nix
    ../../common/cinnamon.nix
    ../../common/cosmic.nix
    ../../common/graphical.nix
    ../../common/llama-server.nix
    ../../common/odysseus.nix
    ../../common/plasma.nix
    ../../common/razer.nix
    ../../common/solaar.nix
    ../../common/tailscale.nix
    ../../common/user.nix
    ../../common/xone.nix
    ./basalt.nix
    ./eac.nix
    ./hardware-configuration.nix
    inputs.brave-previews.nixosModules.default
    "${inputs.nixos-hardware}/common/gpu/nvidia/blackwell/default.nix"
    inputs.lanzaboote.nixosModules.lanzaboote
    inputs.nixos-hardware.nixosModules.common-cpu-amd
    inputs.nixos-hardware.nixosModules.common-cpu-amd-zenpower
    inputs.nixos-hardware.nixosModules.common-cpu-amd-pstate
    inputs.nixos-hardware.nixosModules.common-pc-ssd
  ];

  # Sign every store path added on this host so other machines (e.g. cole-darwin
  # pulling closures via `nomr`) can trust them by adding the matching public
  # key to trusted-public-keys. Generate the keypair once with:
  #   sudo nix-store --generate-binary-cache-key cole-desktop-1 \
  #     /var/lib/nix-signing-key.sec /var/lib/nix-signing-key.pub
  nix.settings.secret-key-files = "/var/lib/nix-signing-key.sec";

  # cole-server (`ssh s`, 8 cores) as an opt-in remote builder. Builds
  # stay local by default (distributedBuilds is off, so `builders` is empty),
  # but /etc/nix/machines is still generated; `noms <installable>` builds
  # entirely on s via `-j0 --builders @/etc/nix/machines`.
  # - The daemon connects as root, so the ssh user/key/host key are spelled out
  #   here instead of coming from ~/.ssh/config.
  # - s must list cole in trusted-users (its cachix.nix import does).
  nix.buildMachines = [
    {
      hostName = "192.168.69.5";
      protocol = "ssh-ng";
      sshUser = username;
      sshKey = "/home/${username}/.ssh/id_ed25519";
      # base64 of s's ssh-ed25519 host key
      publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUxjYk13VTdLZWtiTHBiUXJnK284QmsxTDZXYmZPL2tNR1NnWmZWMCtQTW0=";
      # i686: Steam/gamescope pull uncached 32-bit drvs (git, glm, perl);
      # s builds them natively (extra-platforms) but `-j0` can't dispatch them
      # unless listed here.
      systems = [
        "x86_64-linux"
        "i686-linux"
      ];
      maxJobs = 8;
      supportedFeatures = [
        "benchmark"
        "big-parallel"
      ];
    }
  ];
  # Let s fetch build inputs from cache.nixos.org itself rather than this host
  # uploading them.
  nix.settings.builders-use-substitutes = true;

  nixcfg.cinnamon.enable = false;
  nixcfg.cosmic.enable = false;
  nixcfg.plasma.enable = true;

  # GB203 (RTX 5070 Ti) HDMI out -> the TV. Becomes the default output whenever
  # the controller connects and Big Picture opens.
  nixcfg.xone.bigPictureSink = "alsa_output.pci-0000_2d_00.1.hdmi-stereo";

  # Select the kernel version
  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # Force s2idle instead of S3 deep sleep — the NVIDIA 595.x driver fails to
  # reinitialize the RTX 5070 Ti on S3 resume (Xid 13 shader exceptions)
  boot.kernelParams = [ "mem_sleep_default=s2idle" ];

  boot.kernelModules = [
    "ntsync" # windows filesystem primitives
    "nct6775" # motherboard sensors
  ];

  # Labels for the NCT6797D so `sensors` prints something meaningful instead of
  # fan1..fan7. Mapping was established empirically by ramping each PWM channel
  # and watching which tach responded — fan1 is the AIO pump (RPM stays flat
  # across the whole duty range), fan2 the radiator fan, fan3-5 the case fans.
  #
  # The in* rails are ignored because the board leaves their min/max registers
  # at zero, so each reports a permanent bogus ALARM. Clearing that properly
  # means writing thresholds into the chip with `sensors -s`, which is not worth
  # a unit for voltage readings this board reports unreliably anyway.
  environment.etc."sensors.d/nct6797.conf".text = ''
    chip "nct6797-isa-0a20"

        label fan1 "AIO Pump"
        label fan2 "AIO Radiator"
        label fan3 "Case Fan 1"
        label fan4 "Case Fan 2"
        label fan5 "Case Fan 3"
        ignore fan6
        ignore fan7
        ignore pwm6
        ignore pwm7

        label temp1 "Motherboard"
        label temp2 "CPU Socket"
        label temp13 "CPU (Tdie)"
        ignore temp4
        ignore temp6
        ignore temp7
        ignore temp8
        ignore temp9
        ignore temp10
        ignore temp11
        ignore temp12

        label in0 "Vcore"
        ignore in1
        ignore in2
        ignore in3
        ignore in4
        ignore in5
        ignore in6
        ignore in7
        ignore in8
        ignore in9
        ignore in10
        ignore in11
        ignore in12
        ignore in13
        ignore in14

        ignore intrusion0
        ignore intrusion1
  '';

  # Bootloader — lanzaboote (signed stub) replaces systemd-boot for Secure Boot.
  # Keep systemd-boot disabled via mkForce so nothing re-enables it.
  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
  };

  boot.initrd.luks.devices."cryptroot".crypttabExtraOpts = [ "tpm2-device=auto" ];

  security.tpm2 = {
    enable = true;
    pkcs11.enable = true;
    tctiEnvironment.enable = true;
  };

  # Base account (shell/groups/password) comes from common/user.nix; this host
  # adds libvirtd/gamemode group membership and its own package set.
  users.users.${username} = {
    extraGroups = [
      "libvirtd"
      "gamemode"
    ];
    packages =
      (with pkgs; [
        act
        binsider
        claude-code
        discord
        flameshot
        freecad
        freeciv
        ghostty
        git-lfs
        google-chrome
        grim
        herdr-desktop
        kdePackages.okular
        libreoffice
        micro
        nssTools # certutil/pk12util for okular pdf signing certs
        (openscad-unstable.overrideAttrs { doCheck = false; })
        prismlauncher
        r2modman
        ristretto
        signal-desktop
        simple-scan
        slack
        slurp
        solvespace
        spotify
        vlc
      ])
      ++ (with dotFilesPackages; [
        bambu-studio
        bedrock-on-linux
        build123d
        genoffice
        sketchup-wine
        tw3mm
        win10-vm
      ]);
  };

  environment.systemPackages = with pkgs; [
    android-tools
    cameractrls
    clang_22
    deskflow
    (epic-games-launcher.override {
      extraPkgs =
        pkgs: with pkgs; [
          samba4 # ntlm_auth, netapi
          unixODBC
          cabextract
          unzip
          p7zip # winetricks
          proton-ge-bin
        ];
      # To let the launcher decide whether to use WoW64, which then needs
      # 32-bit libraries through `extraLibraries`:
      # extraEnv.PROTON_USE_WOW64 = "0";
    })
    fastfetch
    gamescope
    herdr-core
    llvmPackages_22.libclang
    lm_sensors
    mangohud
    nil
    ninja
    nixfmt-tree
    pciutils
    powertop
    sbctl
    sdl3 # halo graphical lib
    tpm2-tools
    (python313.withPackages dotFilesPackages.pyPackages)
    smartmontools
    solaar
    tio
    v4l-utils
    wineWow64Packages.staging
    winetricks
    wineWow64Packages.waylandFull
    tumbler
    xrandr
  ];

  # nofail: a dead or unplugged data disk must not drop boot into the emergency
  # shell before network and Tailscale come up (no remote way back in).
  fileSystems = {
    "/mnt/balls" = {
      device = "/dev/disk/by-uuid/0e8cb026-25ce-4d4c-a2f7-5b936d89b607";
      fsType = "ext4";
      options = [ "nofail" ];
    };
    "/mnt/big-boy" = {
      device = "/dev/disk/by-uuid/67de21fa-0e49-4dfd-ae68-81acb80a3b6d";
      fsType = "ext4";
      options = [ "nofail" ];
    };
    "/mnt/hdd" = {
      device = "/dev/disk/by-uuid/82b3fa85-c97f-41e5-9520-a0b681bc8671";
      fsType = "ext4";
      options = [ "nofail" ];
    };
  };

  # Samba share of /mnt/hdd.
  #
  # The share definition is declarative, but the account password deliberately
  # is not. Samba keeps its own passdb (separate from the Unix password) storing
  # an unsalted MD4 "NT hash" — that hash *is* the credential for NTLM auth, so
  # unlike `initialHashedPassword` (yescrypt, slow) it can't safely live in the
  # world-readable Nix store, let alone a public repo. Run once per machine:
  #   sudo smbpasswd -a cole
  services.samba = {
    enable = true;
    openFirewall = true;
    settings = {
      global = {
        "server role" = "standalone server";
        # Reject unknown users outright instead of silently downgrading them to
        # guest — the share below is authenticated, so a guest fallback would
        # only turn "wrong username" into a confusing permission denied.
        "map to guest" = "Never";
        "server string" = "cole-desktop";
      };
      hdd = {
        path = "/mnt/hdd";
        comment = "cole-desktop /mnt/hdd";
        "read only" = "no";
        "valid users" = username;
        # Written files land owned by cole with sane perms regardless of what
        # the client asks for.
        "create mask" = "0644";
        "directory mask" = "0755";
      };
    };
  };

  # /mnt/hdd is nofail, so without this smbd would happily share the empty
  # mountpoint (writes land on the root disk). List, not string: it merges with
  # the module's own "/var/lib/samba".
  systemd.services.samba-smbd.unitConfig.RequiresMountsFor = [ "/mnt/hdd" ];

  # WS-Discovery — makes the host show up in Windows Explorer's Network pane and
  # in Dolphin, rather than needing \\192.168.69.4 typed by hand. The NetBIOS
  # browsing that used to do this is disabled on modern clients (SMB1 removal).
  services.samba-wsdd = {
    enable = true;
    openFirewall = true;
  };

  swapDevices = [
    {
      device = "/swapfile";
      size = 16 * 1024;
    }
  ];

  # initial system state when machine was created, used for backwards compatibility
  # DO NOT CHANGE AFTER THE INITIAL INSTALLATION
  system.stateVersion = "26.05";

  # Razer Seiren Mini chain (desk mic, used with speakers so it needs AEC):
  #   raw mic -> echo-cancel (WebRTC AEC) -> rnnoise -> "rnnoise_seiren_source"
  #
  # AEC runs first so RNNoise never sees the speaker bleed. monitor.mode=true
  # takes the reference signal from the monitor ports of the *default sink*, so
  # no virtual sink is created and nothing has to be re-routed — it follows
  # whatever output is active. WebRTC's own noise suppressor is off; RNNoise
  # does that job far better. echo_cancel_seiren is an intermediate —
  # priority.session=1 keeps wireplumber from ever selecting it as the default
  # input. The G733 chain below deliberately has no AEC: it is a closed-back
  # headset, so there is no acoustic path from its output back into its mic.
  services.pipewire.extraConfig.pipewire."98-seiren-aec-rnnoise" = {
    "context.modules" = [
      {
        name = "libpipewire-module-echo-cancel";
        args = {
          "library.name" = "aec/libspa-aec-webrtc";
          "monitor.mode" = true;
          "audio.rate" = 48000;
          "audio.channels" = 1;
          "audio.position" = [ "MONO" ];
          "aec.args" = {
            "webrtc.noise_suppression" = false;
            "webrtc.gain_control" = true;
            "webrtc.high_pass_filter" = true;
          };
          "capture.props" = {
            "node.name" = "capture.aec_seiren";
            "node.passive" = true;
            "target.object" = "alsa_input.usb-Razer_Inc_Razer_Seiren_Mini_UC2208L03305162-00.mono-fallback";
          };
          "source.props" = {
            "node.name" = "echo_cancel_seiren";
            "node.description" = "Seiren Mini Echo-Cancelled Microphone";
            "priority.session" = 1;
          };
          # In monitor.mode this stream captures the default sink's monitor (the
          # AEC reference); it is not a virtual sink. playback.props is unused.
          "sink.props" = {
            "node.name" = "capture.aec_seiren_reference";
            "node.passive" = true;
          };
        };
      }
      {
        name = "libpipewire-module-filter-chain";
        args = {
          "node.description" = "Seiren Mini (AEC + RNNoise)";
          "media.name" = "Seiren Mini (AEC + RNNoise)";
          "filter.graph" = {
            nodes = [
              {
                type = "ladspa";
                name = "rnnoise";
                plugin = "librnnoise_ladspa";
                label = "noise_suppressor_mono";
                control = {
                  "VAD Threshold (%)" = 50.0;
                };
              }
            ];
          };
          "capture.props" = {
            "node.name" = "capture.rnnoise_seiren";
            "node.passive" = true;
            "audio.rate" = 48000;
            "target.object" = "echo_cancel_seiren";
          };
          "playback.props" = {
            "node.name" = "rnnoise_seiren_source";
            "node.description" = "Seiren Mini Clean Microphone";
            "media.class" = "Audio/Source";
            "audio.rate" = 48000;
            # Higher than the G733 chain: when the desk mic is plugged in it wins.
            "priority.session" = 2100;
            "priority.driver" = 2100;
          };
        };
      }
    ];
  };

  # RNNoise denoising for the G733 mic via a native PipeWire filter-chain.
  # Replaces NoiseTorch — pipewire-pulse does not implement module-ladspa-source,
  # so noisetorch's PA-emulated module load fails with "No such entity". The
  # filter-chain creates a virtual source "rnnoise_source" that auto-links to
  # the G733 when present, with priority.session=2000 so wireplumber promotes
  # it to the default input.
  services.pipewire.extraLadspaPackages = [ pkgs.rnnoise-plugin ];
  services.pipewire.extraConfig.pipewire."99-rnnoise-g733" = {
    "context.modules" = [
      {
        name = "libpipewire-module-filter-chain";
        args = {
          "node.description" = "G733 (RNNoise)";
          "media.name" = "G733 (RNNoise)";
          "filter.graph" = {
            nodes = [
              {
                type = "ladspa";
                name = "rnnoise";
                plugin = "librnnoise_ladspa";
                label = "noise_suppressor_mono";
                control = {
                  "VAD Threshold (%)" = 50.0;
                };
              }
            ];
          };
          "capture.props" = {
            "node.name" = "capture.rnnoise_g733";
            "node.passive" = true;
            "audio.rate" = 48000;
            "target.object" = "alsa_input.usb-Logitech_G733_Gaming_Headset_0000000000000000-00.mono-fallback";
          };
          "playback.props" = {
            "node.name" = "rnnoise_source";
            "node.description" = "G733 Noise-Suppressed Microphone";
            "media.class" = "Audio/Source";
            "audio.rate" = 48000;
            "priority.session" = 2000;
            "priority.driver" = 2000;
          };
        };
      }
    ];
  };

  # TV aux-in loopback: routes line-in (ALC1220) to G733 headset.
  # Not started by default — toggle with: systemctl --user start/stop tv-loopback
  systemd.user.services.tv-loopback = {
    description = "TV Aux-In Audio Loopback";
    after = [ "pipewire.service" ];
    serviceConfig = {
      ExecStartPre = "${tvLoopbackPrepare}/bin/tv-loopback-prepare";
      ExecStart = "${pkgs.pipewire}/bin/pw-loopback --capture-props='target.object=alsa_input.pci-0000_2f_00.4.analog-stereo' --playback-props='target.object=alsa_output.usb-Logitech_G733_Gaming_Headset_0000000000000000-00.analog-stereo'";
      Restart = "on-failure";
      RestartSec = "2s";
    };
  };

  hardware.nvidia = {
    open = true;
    # mkDefault so eac.nix can swap it without evaluating `latest`, which the
    # EAC kernel package set does not have.
    package = lib.mkDefault config.boot.kernelPackages.nvidiaPackages.latest;
    modesetting.enable = true;
    nvidiaSettings = true;
    powerManagement.enable = true;
  };
  hardware.nvidia-container-toolkit.enable = true; # restored — keeps container CDI GPU working

  services.udev.packages = [ pkgs.keychron-udev-rules ];

  # Let Docker containers reach host services (Ollama on 172.17.0.1:11434).
  # The firewall default-denies, and compose stacks land on dynamically-named
  # br-* bridges, so trust the default bridge plus the br-* wildcard.
  networking.firewall.trustedInterfaces = [
    "docker0"
    "br-+"
  ];

  networking.firewall.allowedTCPPorts = [ 24800 ];

  services.odysseus.enable = false;

  # Reliable GPU GGUF serving, declaratively — the Odysseus Cookbook's own tmux
  # "Launch" path never actually starts llama-server in this native systemd
  # setup, so serve the model directly and register http://127.0.0.1:8000/v1 as
  # an OpenAI endpoint in Odysseus (Settings), like the Ollama endpoint.
  # Runs as the odysseus user so it can read GGUFs the Cookbook downloaded under
  # /var/lib/odysseus. Verify the exact snapshot path after a Cookbook download:
  #   sudo find /var/lib/odysseus -iname '*.gguf'
  services.llama-server = {
    enable = false;
    user = "odysseus";
    group = "odysseus";
    models.deepseek-coder-v2-lite = {
      model = "/var/lib/odysseus/.cache/huggingface/hub/models--bartowski--DeepSeek-Coder-V2-Lite-Instruct-GGUF/snapshots/8f248fa2072348f77a8bc37754e470de1f61866e/DeepSeek-Coder-V2-Lite-Instruct-Q4_K_M.gguf";
      port = 8000;
      contextSize = 8192;
    };
  };

  # llama.cpp router mode (borrowed from dschana's system-config): no `model`
  # is set, so llama-server reads the presets below, downloads each GGUF from
  # Hugging Face into /var/cache/llama-cpp on first request, and loads/unloads
  # models on demand. OpenAI-compatible API at http://127.0.0.1:8181/v1 plus a
  # web UI at http://127.0.0.1:8181. Quants are one step smaller than his so
  # they fit the 5070 Ti's 16 GB.
  services.llama-cpp = {
    enable = true;
    package = pkgs.llama-cpp.override { cudaSupport = true; };
    settings = {
      port = 8181;
      models-max = 1; # one 16 GB GPU: evict the loaded model before the next
      models-preset = (pkgs.formats.ini { }).generate "models-preset.ini" llamaPresets;
    };
  };

  # Allow non-root users to read CPU power consumption (RAPL energy counters)
  systemd.services.powercap-permissions = {
    description = "Make RAPL energy counters readable without root";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = toString (
        pkgs.writeShellScript "powercap-perms" ''
          chmod a+r /sys/devices/virtual/powercap/intel-rapl/*/energy_uj \
                    /sys/devices/virtual/powercap/intel-rapl/*/*/energy_uj \
                    2>/dev/null || true
        ''
      );
    };
  };

  nixcfg.wallpaperEngine = {
    enable = false;
    serviceEnvironment = [
      "LIBVA_DRIVER_NAME=nvidia"
      "LIBVA_DRIVERS_PATH=${pkgs.nvidia-vaapi-driver}/lib/dri"
    ];
    # Only "video" and "scene" wallpapers used to render here -- "web" ones came
    # out black until overlays/linux-wallpaperengine fixed the upstream GL bug.
    monitors = {
      # Alienware AW3423DWF ultrawide QD-OLED
      "DEL AW3423DWF" = {
        wallpaperId = wallpaperIds.frieren-cold;
        scaling = "default";
      };
      # Samsung Odyssey G5
      "SAM LC27G5xT".wallpaperId = wallpaperIds.polish-cow-dandadan;
      # TCL Beyond TV
      "TCL Beyond TV".wallpaperId = wallpaperIds.frieren-cold;
    };
    defaultWallpaper.wallpaperId = wallpaperIds.firewatch-clock;
  };

  # Home-manager configuration for this machine
  home-manager.users.${username} = {
    home.stateVersion = "26.05";

    # Build on s instead of here (see nix.buildMachines), e.g.
    #   noms .#nixosConfigurations.cole-desktop.config.system.build.toplevel
    programs.zsh.shellAliases.noms = "nom build -j0 --builders @/etc/nix/machines";

    # Claude Code-style TUI for the local llama.cpp models: `opencode`, then
    # ctrl+x m (or /models) to switch. First use of a model downloads it.
    programs.opencode = {
      enable = true;
      settings = {
        model = "llamacpp/${llamaPresets."unsloth/Qwen4-35B-A3B-GGUF".alias}";
        compaction.buffer = "25%"; # matches limit.output; the 32k Qwopus needs the room
        providers.llamacpp = {
          name = "llama.cpp (local)";
          package = "@opencode/ai/providers/openai-compatible";
          settings = {
            baseURL = "http://127.0.0.1:${toString config.services.llama-cpp.settings.port}/v1";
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
          ) llamaPresets;
        };
      };
    };

    programs.firefox.enable = false;
    programs.brave = {
      enable = true;
      commandLineArgs = [ "--password-store=detect" ];
    };

    # gtk-titlebar = false
    # window-decoration = false
    home.file.".config/ghostty/config".text = ''
      font-family = "Consolas Nerd Font Mono"
      theme = "Atom One Dark"
      keybind = ctrl+shift+enter=toggle_fullscreen
    '';
  };

  services.wivrn = {
    enable = true;
    openFirewall = true;
    steam.importOXRRuntimes = true;
    autoStart = true;
    package = (pkgs.wivrn.override { cudaSupport = true; });

    # https://github.com/WiVRn/WiVRn/blob/master/docs/configuration.md
    # https://mynixos.com/nixpkgs/option/services.wivrn.config.json
  };

  # Declarative NM profile for the "stinky" wifi, pinned to a static IP.
  # PSK is substituted from /etc/nm-secrets.env at activation time so the
  # password never lands in the world-readable Nix store. Create it once:
  #   sudo install -m600 /dev/stdin /etc/nm-secrets.env <<<'PSK=<password>'
  networking.networkmanager.ensureProfiles = {
    environmentFiles = [ "/etc/nm-secrets.env" ];
    profiles.stinky = {
      connection = {
        id = "stinky";
        type = "wifi";
        interface-name = "wlp41s0";
        autoconnect = true;
      };
      wifi = {
        ssid = "stinky";
        mode = "infrastructure";
      };
      wifi-security = {
        key-mgmt = "wpa-psk";
        psk = "$PSK";
      };
      ipv4 = {
        method = "manual";
        address1 = "192.168.69.4/24,192.168.69.1";
        dns = "192.168.69.1;";
      };
      ipv6.method = "auto";
    };
  };

  virtualisation.libvirtd = {
    enable = true;
    # The defaults (start/suspend) make libvirt-guests save whatever VM is up
    # at poweroff and resume it next boot, ignoring per-domain autostart. Shut
    # guests down cleanly instead and leave them off until started by hand.
    onBoot = "ignore";
    onShutdown = "shutdown";
    qemu.swtpm.enable = true;
  };
  systemd.tmpfiles.rules = [ "d /var/lib/swtpm-localca 0750 tss tss -" ];

  programs = {
    # Runs through SteamVR. Disconnect WiVRn first so openvrpaths points back
    # at SteamVR. Headset client must match pkgs.alvr.version.
    alvr = {
      enable = true;
      openFirewall = true;
      # ponytail: ALVR's ffmpeg 6.0 doesn't build against svt-av1 4.1 (nixpkgs
      # 39b5f66). ALVR only encodes with NVENC/VAAPI/x264, so drop svt-av1;
      # remove once pkgs.alvr builds again.
      package = pkgs.alvr.override {
        ffmpeg-alvr = pkgs.alvr.ffmpeg-alvr.override {
          ffmpeg_6 = pkgs.ffmpeg_6.override { withSvtav1 = false; };
        };
      };
    };
    firefox.enable = false;
    gamemode.enable = true;
    gpu-screen-recorder = {
      enable = true;
      ui.enable = true; # For overlay
    };
    steam = {
      enable = true;
      protontricks.enable = true;
      extraCompatPackages = [ pkgs.proton-ge-bin ];
      package = pkgs.steam.override {
        # ${pkgs.util-linux}/bin/renice -n 0 $$ > /dev/null 2>&1
        extraProfile = ''
          ${pkgs.util-linux}/bin/ionice -c 3 -p $$ > /dev/null 2>&1
          export PRESSURE_VESSEL_IMPORT_OPENXR_1_RUNTIMES=1
        '';
      };
    };
    obs-studio = {
      enable = true;
      package = (
        pkgs.obs-studio.override {
          cudaSupport = true;
        }
      );
      enableVirtualCamera = true;
      plugins = with pkgs.obs-studio-plugins; [
        wlrobs
        obs-backgroundremoval
        obs-pipewire-audio-capture
        obs-vaapi # optional AMD hardware acceleration
        obs-gstreamer
        obs-vkcapture
      ];
    };
    gamescope = {
      enable = true;
      enableWsi = true;
    };
    virt-manager.enable = true;
  };
}
