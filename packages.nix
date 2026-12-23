{
  pkgs,
  inputs,
  ...
}:
# rec: straftat-bepinex takes unity-doorstop as an argument.
rec {
  # Shared Python environment package list. Pass to <python>.withPackages so
  # each host keeps its own interpreter version while sharing one package list.
  pyPackages =
    ps: with ps; [
      matplotlib
      numpy
      pandas
      pip
      pyserial
      python-lsp-server
      scipy
      tqdm
    ];

  # Consolas Nerd Font
  consolas-nf = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "consolas-nf";
    version = "unstable-2024-12-11";

    src = pkgs.fetchFromGitHub {
      owner = "ongyx";
      repo = "consolas-nf";
      rev = "dab203dc904c6d2f828ba1a3d8e2cd7e5a9f5dfc";
      hash = "sha256-o8WoqUNyw4/xbDGlJQ0mLuHZ0fCMkJ5OA5xvTnL80oc=";
    };

    installPhase = ''
      runHook preInstall

      install -Dm644 *.ttf -t $out/share/fonts/truetype

      runHook postInstall
    '';

    meta = with pkgs.lib; {
      description = "Consolas font patched with Nerd Fonts glyphs";
      homepage = "https://github.com/ongyx/consolas-nf";
      license = with licenses; [
        mit
        ofl
      ];
      platforms = platforms.all;
      maintainers = [ ];
    };
  };

  # Derivation containing all alias files
  aliases = pkgs.runCommand "dot-files-aliases" { } ''
    mkdir -p $out
    cp -r ${./aliases}/* $out/
  '';

  # Each utility script in ./scripts as its own package (with its runtime
  # dependencies bundled). A list, spliced into home.packages / the shell PATH.
  scriptPackages = import ./packages/scripts.nix { inherit pkgs; };

  # Not in scriptPackages: only the hosts that run libvirtd install it.
  win10-vm = import ./packages/win10-vm.nix { inherit pkgs; };

  # GPU path for image generation on cole-desktop (RTX 5070 Ti) and
  # cole-server (GTX 1650): the nixpkgs CPU build can't touch the GPU and
  # upstream ships no Linux CUDA prebuilt, so this is the Vulkan prebuilt
  # with its runtime libs wrapped in.
  stable-diffusion-cpp-vulkan = import ./packages/stable-diffusion-cpp-vulkan.nix {
    inherit pkgs;
  };

  # FLUX.3 Klein txt2img wrappers with the distilled recipe baked in (models
  # live in ~/imagegen/models, not the store). sd-klein is the Q4_K_M
  # streaming variant for cole-server; sd-klein-desktop is the Q5_K_M
  # VRAM-resident variant for cole-desktop that swaps basalt out and back.
  sd-klein = import ./packages/sd-klein.nix {
    inherit pkgs stable-diffusion-cpp-vulkan;
  };
  sd-klein-desktop = import ./packages/sd-klein-desktop.nix {
    inherit pkgs stable-diffusion-cpp-vulkan;
  };

  # SD 1.5 txt2img wrapper for cole-server (GTX 1650, ~4 min/image).
  sd15 = import ./packages/sd15.nix {
    inherit pkgs stable-diffusion-cpp-vulkan;
  };

  # Wine prefix helper for SketchUp; only cole-desktop installs it.
  sketchup-wine = import ./packages/sketchup-wine.nix { inherit pkgs; };

  # Linux-only (OCP wheel libs); only cole-desktop installs it.
  build123d = import ./packages/build123d.nix { inherit pkgs; };

  # Derivation containing all config files (/. rather than /* so dotfiles like
  # .clang-format are copied too)
  configs = pkgs.runCommand "dot-files-configs" { } ''
    mkdir -p $out
    cp -r ${./.config}/. $out/
  '';

  # Go packages
  tour = import ./packages/tour.nix { inherit pkgs; };
  f5 = import ./packages/f5.nix { inherit pkgs; };
  jfa-go = import ./packages/jfa-go.nix { inherit pkgs inputs; };

  sudoplz = import ./packages/sudoplz.nix { inherit pkgs; };

  # The Witcher 3 Mod Manager (uses the tw3mm flake input as source)
  tw3mm = import ./packages/tw3mm.nix {
    inherit pkgs;
    tw3mm = inputs.tw3mm;
  };

  bedrock-on-linux = import ./packages/bedrock-on-linux.nix { inherit pkgs; };

  genoffice = import ./packages/genoffice.nix { inherit pkgs; };

  unity-doorstop = import ./packages/unity-doorstop.nix { inherit pkgs; };

  # Drops the Linux BepInEx files into an r2modman profile; the STRAFTAT pack on
  # Thunderstore is Windows-only, so modded launches start vanilla without them.
  straftat-bepinex = import ./packages/straftat-bepinex {
    inherit pkgs unity-doorstop;
  };

  # The overlaid r2modman (see overlays/r2modman), exposed so it can be installed
  # or run straight from this flake without taking the whole overlay.
  inherit (pkgs) r2modman;

  croft = import ./packages/croft.nix {
    inherit pkgs inputs;
  };

  # Convenience derivation that includes the welcome script
  welcome = "${./10-welcome}";

  bambu-studio = pkgs.appimageTools.wrapType2 rec {
    pname = "bambu-studio";
    version = "02.09.02.62";

    src = pkgs.fetchurl {
      url = "https://github.com/bambulab/BambuStudio/releases/download/v${version}/BambuStudio_ubu24-v${version}-20261124164959.AppImage";
      hash = "sha256-AanSUXnfZJXss9QCYoIysxoQz/H4mR8FKYg4Ot9oDuo=";
    };

    extraPkgs =
      pkgs: with pkgs; [
        # Graphics libraries
        glew
        glfw
        gtk3
        webkitgtk_4_1

        # GStreamer for media
        gst_all_1.gstreamer
        gst_all_1.gst-plugins-base
        gst_all_1.gst-plugins-good
        gst_all_1.gst-plugins-bad

        # System libraries
        dbus
        glib
        glib-networking
        libx11

        # Network/TLS libraries
        cacert
        curl
        gnutls
        openssl
      ];

    extraBwrapArgs = [
      "--setenv SSL_CERT_FILE ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
      "--setenv CURL_CA_BUNDLE ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
      "--setenv GIO_EXTRA_MODULES ${pkgs.glib-networking}/lib/gio/modules"
      # WebKit's DMA-BUF renderer fails on NVIDIA ("Failed to create GBM buffer"),
      # leaving the setup wizard/home page blank. Same as nixpkgs' bambu-studio.
      "--setenv WEBKIT_DISABLE_DMABUF_RENDERER 1"
      "--setenv WEBKIT_DISABLE_COMPOSITING_MODE 1"
    ];

    extraInstallCommands =
      let
        extracted = pkgs.appimageTools.extractType2 { inherit pname version src; };
      in
      ''
        # Install desktop file and icon
        install -m 444 -D ${extracted}/BambuStudio.desktop -t $out/share/applications
        substituteInPlace $out/share/applications/BambuStudio.desktop \
          --replace-fail 'Exec=AppRun' 'Exec=${pname}' \
          --replace-fail 'Name=BambuStudio' 'Name=Bambu Studio'
        # Must match the entry's Icon=BambuStudio
        install -m 444 -D ${extracted}/BambuStudio.png \
          $out/share/pixmaps/BambuStudio.png
      '';

    meta = with pkgs.lib; {
      description = "Bambu Studio 3D printer slicer";
      homepage = "https://github.com/bambulab/BambuStudio";
      license = licenses.agpl3Only;
      platforms = [ "x86_64-linux" ];
    };
  };

}
