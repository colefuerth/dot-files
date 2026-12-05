final: prev: {
  # Upstream ecc518b (ValveSoftware/gamescope#2524): nested gamescope sends KWin
  # overflowed HDR10 mastering primaries, so games that set HDR metadata
  # (e.g. Cyberpunk) come out clipped/washed out. Not in any release yet.
  # ponytail: pinned to 3.17.0 so a version bump drops it instead of failing to apply.
  gamescope = prev.gamescope.overrideAttrs (old: {
    patches =
      (old.patches or [ ])
      ++ prev.lib.optional (old.version == "3.17.0") ./mastering-primaries-overflow.patch;
  });
}
