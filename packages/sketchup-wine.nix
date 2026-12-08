# Kept out of scripts.nix's shared list: pulls in Wine, wanted only on
# cole-desktop. Wrapped the same way as scripts.nix's bashScript.
{ pkgs }:
let
  # App-launcher entry; also makes SketchUp offered for .skp files.
  desktopItem = pkgs.makeDesktopItem {
    name = "sketchup";
    desktopName = "SketchUp";
    exec = "sketchup-wine run %f";
    icon = "applications-graphics";
    categories = [
      "Graphics"
      "3DGraphics"
      "Engineering"
    ];
    mimeTypes = [ "application/vnd.sketchup.skp" ];
    startupWMClass = "sketchup.exe";
  };
in
pkgs.runCommandLocal "sketchup-wine"
  {
    nativeBuildInputs = [ pkgs.makeWrapper ];
    meta.mainProgram = "sketchup-wine";
  }
  ''
    install -Dm755 ${../scripts/sketchup-wine} $out/bin/sketchup-wine
    patchShebangs $out/bin/sketchup-wine
    # winetricks shells out to cabextract/unzip/7z/curl for its downloads.
    wrapProgram $out/bin/sketchup-wine --prefix PATH : ${
      pkgs.lib.makeBinPath (
        with pkgs;
        [
          wineWow64Packages.staging
          winetricks
          cabextract
          unzip
          p7zip
          curl
        ]
      )
    }
    install -Dm644 ${desktopItem}/share/applications/sketchup.desktop \
      $out/share/applications/sketchup.desktop
  ''
