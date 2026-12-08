{
  pkgs,
}:
# GenOffice: Electron office suite (docx/xlsx/pptx/pdf) with a built-in AI panel.
# Not in nixpkgs; wrap upstream's AppImage like bedrock-on-linux.
pkgs.appimageTools.wrapType2 rec {
  pname = "genoffice";
  version = "0.14.96";

  src = pkgs.fetchurl {
    url = "https://github.com/genspark-ai/genoffice/releases/download/v${version}/GenOffice-${version}.AppImage";
    hash = "sha256-OAa4hHX/jBpiLNyhoH495AR0RIj0GQembTBqNARr5Cw=";
  };

  extraInstallCommands =
    let
      extracted = pkgs.appimageTools.extract { inherit pname version src; };
    in
    ''
      # Upstream's `genoffice` on PATH is the CLI (what its agent skill calls), a
      # node script run on the app's own Electron. It only works inside the FHS
      # sandbox, so the GUI becomes genoffice-app and the CLI re-enters it.
      # (The app also symlinks its in-store launcher into ~/.local/bin on every
      # start; that one is broken on NixOS but sits behind this on PATH.)
      mv $out/bin/${pname} $out/bin/${pname}-app
      cat > $out/bin/${pname} <<EOF
      #!${pkgs.runtimeShell}
      export ELECTRON_RUN_AS_NODE=1 GENOFFICE_APP_BIN=$out/bin/${pname}-app
      exec $out/bin/${pname}-app ${extracted}/resources/cli/genoffice.cjs "\$@"
      EOF
      chmod +x $out/bin/${pname}

      install -m 444 -D ${extracted}/genoffice.desktop -t $out/share/applications
      substituteInPlace $out/share/applications/genoffice.desktop \
        --replace-fail 'Exec=AppRun' 'Exec=${pname}-app'
      cp -r ${extracted}/usr/share/icons $out/share/
      # ponytail: skipped usr/share/mime/packages/genoffice.xml; it re-labels the
      # stock docx/xlsx/pdf types as "GenOffice document" system-wide.
    '';

  meta = with pkgs.lib; {
    description = "Open-source AI office suite for docx, xlsx, pptx and PDF";
    homepage = "https://github.com/genspark-ai/genoffice";
    license = licenses.asl20;
    platforms = [ "x86_64-linux" ];
    mainProgram = "${pname}-app";
  };
}
