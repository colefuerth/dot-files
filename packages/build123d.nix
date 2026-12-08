# build123d isn't in nixpkgs (and neither is its OCP/OpenCASCADE wheel), so run
# it from uv's cached ephemeral env on nixpkgs' python. On Linux the prebuilt
# wheels' runtime libs go on LD_LIBRARY_PATH (they ignore nix-ld); macOS wheels
# are self-contained. Same CLI as python: `build123d part.py`, `build123d` for
# a REPL, and `build123d -m ocp_vscode` for the standalone browser viewer.
{ pkgs }:
pkgs.writeShellApplication {
  name = "build123d";
  runtimeInputs = [ pkgs.uv ];
  runtimeEnv = pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
    LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath (
      with pkgs;
      [
        stdenv.cc.cc.lib
        expat
        libGL
        libx11
        zlib
      ]
    );
  };
  text = ''
    exec uv run --quiet --no-project --python ${pkgs.python313}/bin/python3 \
      --with build123d --with ocp-vscode python "$@"
  '';
}
