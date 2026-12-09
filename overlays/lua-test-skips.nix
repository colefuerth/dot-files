final: prev:
let
  # ponytail: drop once upstream specs pass on neovim 0.12.6 (E95 / "Invalid 'buf'" in lsp_spec.lua)
  skipChecks = [ "rustaceanvim" ];
in
{
  luajit = prev.luajit.override {
    self = final.luajit;
    packageOverrides =
      lfinal: lprev:
      prev.lib.genAttrs skipChecks (name: lprev.${name}.overrideAttrs { doCheck = false; });
  };
}
