inputs: final: prev: {
  # Tracks BambuStudio master via the `bambu-studio` flake input, so
  # `nix flake update` pulls new commits (flake.lock pins rev + hash together).
  # Parked: hosts use the AppImage (dotFilesPackages.bambu-studio). To try master,
  # list pkgs.bambu-studio instead (not both: same bin + .desktop); ~33 min build.
  # If its 3D view is blank on NVIDIA, build wx like upstream (GLX, not EGL):
  # prev.bambu-studio.override { wxwidgets_3_1 = prev.wxwidgets_3_1.override { withEGL = false; }; }
  bambu-studio = prev.bambu-studio.overrideAttrs (oldAttrs: {
    version = "master-${inputs.bambu-studio.shortRev}";
    src = inputs.bambu-studio;

    # cmake.patch: upstream raised most cmake_minimum_required already; the
    # policy flag covers the rest. no-device-web: redone as a sed below.
    patches = builtins.filter (
      p:
      !builtins.elem (baseNameOf p) [
        "cmake.patch"
        "no-device-web-node-download.patch"
      ]
    ) oldAttrs.patches;
    cmakeFlags = oldAttrs.cmakeFlags ++ [
      "-DCMAKE_POLICY_VERSION_MINIMUM=3.10"
      # ponytail: upstream's experimental OpenMeshCraft boolean backend is fetched
      # at build time (no network here); MCUT is the supported fallback, as in 02.08.
      # Package deps/OpenMeshCraft if mesh booleans misbehave vs the AppImage.
      "-DSLIC3R_ALLOW_MCUT_BOOLEAN=ON"
    ];

    # Full-core builds run out of RAM (46 GB) on the heavy CGAL/OpenVDB units;
    # ninja takes the last -j, so this overrides stdenv's -j$NIX_BUILD_CORES.
    ninjaFlags = (oldAttrs.ninjaFlags or [ ]) ++ [ "-j8" ];

    # nixpkgs moves root LICENSE.txt/README.md; master installs only bin/ + share/.
    postInstall = "";

    # Same as nixpkgs' no-device-web-node-download.patch, but survives upstream
    # edits: drop everything before the C++ source list (Node/pnpm download and
    # frontend build need network). The grep fails the build if the anchor moves.
    postPatch = oldAttrs.postPatch + ''
      f=src/slic3r/GUI/DeviceWeb/CMakeLists.txt
      grep -q '^list(APPEND SLIC3R_GUI_SOURCES' $f
      sed -i '0,/^list(APPEND SLIC3R_GUI_SOURCES/{/^list(APPEND SLIC3R_GUI_SOURCES/!d}' $f
    '';
  });
}
