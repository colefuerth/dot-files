# Basalt (github.com/jesdga95/basalt): a Blackwell-only LLM engine, tried in
# place of Ollama. It holds the GPU while it runs, so it doesn't start at boot:
#   sudo systemctl start basalt    (the first start downloads the ~32 GiB packs)
#   journalctl -fu basalt          (wait for "loaded")
#   sudo systemctl stop basalt
# OpenAI + Anthropic APIs on http://127.0.0.1:8282, and at
# http://cole-desktop:8282 over tailscale; opencode lists it as
# basalt/Qwen4-35B-A3B-abliterated and basalt/Qwen4-35B-A3B (models, port and
# context live in common/local-llm.nix). One is loaded at a time; a request for
# the other waits ~20 s while Basalt swaps. Experts that don't fit the 16 GB card
# stay in RAM.
{
  lib,
  pkgs,
  ...
}:
let
  llm = import ../../common/local-llm.nix { inherit lib; };
  inherit (llm.basalt) port context;
  version = "0.7.3";
  models = "/var/lib/basalt/models";
  config = pkgs.writeText "basalt.json" (
    builtins.toJSON {
      version = 2;
      models = map (m: {
        inherit (m) alias;
        model = "${models}/${m.pack}";
      }) llm.basalt.models;
    }
  );

  # Prebuilt release: engine binaries plus the Python server (serve/, tools/).
  basalt = pkgs.stdenv.mkDerivation {
    pname = "basalt";
    inherit version;
    src = pkgs.fetchurl {
      url = "https://github.com/jesdga95/basalt/releases/download/v${version}/basalt-v${version}-linux-x64.tar.gz";
      hash = "sha256-gAOVplIBV+Agltk5dUjo2g9JIHfhO0yPvECWWRMoUqM=";
    };
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [
      pkgs.stdenv.cc.cc.lib
      pkgs.cudaPackages_13.cuda_cudart
      pkgs.cudaPackages_13.libcublas
    ];
    # libcuda and libnvidia-ml come from the driver
    appendRunpaths = [ "${pkgs.addDriverRunpath.driverLink}/lib" ];
    installPhase = ''
      mkdir -p $out/share/basalt
      cp -r . $out/share/basalt
    '';
  };

  # requirements.txt pins exact versions; nixpkgs' are a patch or so off.
  python = pkgs.python3.withPackages (
    ps: with ps; [
      numpy
      jinja2
      markupsafe
      regex
      pyyaml
      tqdm
      pillow
      pypdf
      psutil
    ]
  );
in
{
  systemd.services.basalt = {
    description = "Basalt LLM server";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment.HOME = "/var/lib/basalt"; # engine logs go to ~/.cache/basalt
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "basalt";
      WorkingDirectory = "${basalt}/share/basalt";
      # No-ops once the packs are there; "-" so an offline start still serves.
      ExecStartPre = map (
        m:
        "-${pkgs.python3Packages.huggingface-hub}/bin/hf download ${m.repo} ${m.pack} --local-dir ${models}"
      ) llm.basalt.models;
      # ponytail: runs the server directly, as `basalt serve` would after its
      # checks; those refuse any Python package not at uv.lock's exact version.
      ExecStart = toString [
        "${python}/bin/python -m serve.server"
        "--engine-bin ${basalt}/share/basalt/bin/basalt"
        "--config ${config}"
        "--host 0.0.0.0" # firewall only lets tailscale0 reach it
        "--port ${toString port}"
        "--kv int8"
        "--max-context ${toString context}"
      ];
      TimeoutStartSec = "infinity"; # the first start downloads the packs
      Restart = "on-failure";
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
}
