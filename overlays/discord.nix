# Discord 1.0.171 dropped the legacy module updater, so nixpkgs' staged
# ~/.config/discord/<ver>/modules symlink is never read and startup dies with
# "Cannot find module 'discord_desktop_core'". Backport of nixpkgs 6199c76f81:
# point build_info.json's localModulesRoot at the bundled modules.
# ponytail: drop once nixos-unstable contains 6199c76f81 (`discord` launches without this).
final: prev: {
  discord = prev.discord.override {
    unwrappedDiscord = prev.discord.unwrappedDiscord.overrideAttrs (old: {
      nativeBuildInputs = old.nativeBuildInputs ++ [ prev.jq ];
      postInstall = (old.postInstall or "") + ''
        for app in $out/opt/*/; do
          jq --arg root "''${app}modules" '. + { disableUpdater: true, localModulesRoot: $root }' \
            "$app/resources/build_info.json" > build_info.json
          install -m444 build_info.json "$app/resources/build_info.json"
        done
      '';
    });
  };
}
