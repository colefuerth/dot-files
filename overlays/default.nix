inputs: final: prev:
let
  inherit (prev) lib;
in
(lib.composeManyExtensions [
  (import ./bambu-studio inputs)
  (import ./btop)
  (import ./discord.nix)
  (import ./firefox.nix)
  (import ./flameshot inputs)
  (import ./fresh-editor)
  (import ./gamescope)
  (import ./linux-wallpaperengine)
  (import ./lua-test-skips.nix)
  (import ./okular)
  (import ./openrazer)
  (import ./python-test-skips.nix)
  (import ./r2modman)
  (import ./signal-desktop)
  # (import ./freetype-qdoled)
  # (import ./gh)
])
  final
  prev
