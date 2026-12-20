# Easy Anti-Cheat Linux v2 (Fortnite).
#
# EAC only trusts a boot chain signed by well-known keys, and our lanzaboote
# chain is signed with our own sbctl key. So the normal boot stays as it is,
# and a second system (this one, with CachyOS's signed kernel and nvidia-open)
# boots through CachyOS's signed systemd-boot instead (CachyOS EAC CA in db).
# None of those files may go through lzbt or sbctl: a second signature next to
# CachyOS's makes EAC reject the boot.
#
# One-time setup:
#   enroll-cachyos-eac   appends the CachyOS EAC CA to db, keeping our keys and
#                        Microsoft's. That changes PCR 7, so the next normal
#                        boot asks for the LUKS passphrase; then run
#                        luks-tpm-enroll.
# Then `fortnite-reboot` boots the EAC system once. It always asks for the
# passphrase (see luksTpmEnroll). A plain reboot comes back here.
{
  config,
  extendModules,
  inputs,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  esp = config.boot.loader.efi.efiSysMountPoint;

  # ponytail: nyx's package file instead of its overlay or module. The module
  # assumes stock systemd-boot; the overlay re-imports nixpkgs, shadows
  # epic-games-launcher, and its nvidia_cachyos is built against CachyOS's
  # from-source kernel. Breaks if nyx moves these files.
  eacKernelPackages = pkgs.callPackage "${inputs.chaotic}/pkgs/linux-cachyos-bin" {
    nvidia_cachyos = eacNvidia;
    zfs_cachyos = null;
  };
  # Userspace must match CachyOS's signed nvidia-open exactly; the package set
  # asserts the versions agree.
  eacNvidia =
    let
      m = lib.importJSON "${inputs.chaotic}/pkgs/nvidia-cachyos/manifest.json";
    in
    (pkgs.linuxPackagesFor eacKernelPackages.kernel).nvidiaPackages.mkDriver {
      inherit (m) version;
      sha256_64bit = m.hash;
      openSha256 = m.openHash;
      settingsSha256 = m.settingsHash;
      persistencedSha256 = m.persistencedHash;
    };

  # A child system rather than a specialisation: lzbt would install a
  # specialisation as one more sbctl-signed UKI (which EAC rejects, and which
  # can win lanzaboote's `default nixos-*`) and copy its kernel and initrd onto
  # the ESP for every generation. lzbt never sees this one.
  eacSystem =
    (extendModules {
      modules = [
        "${modulesPath}/system/activation/no-clone.nix"
        {
          boot.kernelPackages = lib.mkForce eacKernelPackages;
          boot.kernelParams = lib.mkAfter [
            "lockdown=integrity"
            "module.sig_enforce=1"
            "intel_iommu=on"
            "iommu.passthrough=0"
            # EAC reads this from the cmdline, not the runtime sysctl.
            "sysctl.kernel.kexec_load_disabled=1"
          ];
          security.lsm = lib.mkForce [
            "landlock"
            "lockdown"
            "yama"
            "integrity"
            "bpf"
          ];
          hardware.nvidia.package = eacKernelPackages.nvidiaPackages.stable;
          # The EAC kernel only loads CachyOS-signed modules, and EAC itself
          # refuses modules signed by anyone else, so nothing built here can
          # load. CachyOS ships v4l2loopback itself; the rest fall back to
          # in-tree drivers: zenpower -> k10temp (CPU temps), xpadneo ->
          # hid-microsoft/xpad (Xbox pad over Bluetooth), openrazer -> plain HID
          # (the Naga's onboard profile still applies). `config` is the
          # parent's here, so reading its lists is no recursion.
          boot.extraModulePackages = lib.mkForce [ eacKernelPackages.nvidiaPackages.stable.open ];
          boot.kernelModules = lib.mkForce (
            lib.filter (
              m:
              !lib.elem m [
                "zenpower"
                "hid_xpadneo"
              ]
              && !lib.hasPrefix "razer" m
            ) config.boot.kernelModules
          );
          boot.blacklistedKernelModules = lib.mkForce (
            lib.remove "k10temp" config.boot.blacklistedKernelModules
          );
          hardware.openrazer.enable = lib.mkForce false;
        }
      ];
    }).config.system.build.toplevel;

  # Puts the CachyOS-signed loader and the EAC system's kernel and initrd on the
  # ESP as plain copies, then boots them once. Lanzaboote's systemd-boot lists
  # the entry too, but booting it from there puts the sbctl-signed loader in
  # the measured chain and EAC refuses. So go through the CachyOS loader's own
  # firmware entry (created on first use, kept out of BootOrder) and preselect
  # the entry for that one boot. The entry id must not match lanzaboote's
  # `default nixos-*`, or the normal boot would pick it.
  fortniteReboot = pkgs.writeShellApplication {
    name = "fortnite-reboot";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.efibootmgr
      pkgs.gawk
      pkgs.util-linux
      config.systemd.package
    ];
    text = ''
      [[ $EUID -eq 0 ]] || exec sudo "$0" "$@"
      dir=${esp}/EFI/cachyos-eac
      mkdir -p "$dir" ${esp}/loader/entries
      cp ${eacKernelPackages.signedBootloader}/systemd-bootx64.efi.signed "$dir/systemd-bootx64.efi"
      cp ${eacSystem}/kernel "$dir/vmlinuz"
      cp ${eacSystem}/initrd "$dir/initrd"
      cat > ${esp}/loader/entries/cachyos-eac.conf <<EOF
      title NixOS (EAC) - start with fortnite-reboot
      linux /EFI/cachyos-eac/vmlinuz
      initrd /EFI/cachyos-eac/initrd
      options init=${eacSystem}/init $(cat ${eacSystem}/kernel-params)
      EOF

      entry() { efibootmgr | awk '/ CachyOS EAC/ { print substr($1, 5, 4); exit }'; }
      num=$(entry)
      if [[ -z $num ]]; then
        part=$(findmnt -no SOURCE ${esp})
        efibootmgr --create-only --disk "/dev/$(lsblk -no PKNAME "$part")" \
          --part "$(cat "/sys/class/block/$(basename "$part")/partition")" \
          --label "CachyOS EAC" --loader '\EFI\cachyos-eac\systemd-bootx64.efi' >/dev/null
        num=$(entry)
      fi
      efibootmgr --bootnext "$num" >/dev/null
      bootctl set-oneshot cachyos-eac.conf
      systemctl reboot
    '';
  };

  # Re-seals the TPM slot after db changes (PCR 7). Normal boot only: the EAC
  # boot's initrd and cmdline are unsigned files on the ESP, so a slot sealed
  # to its PCR 7 would unlock the disk for any initrd or init= someone puts
  # there. Type the passphrase on the EAC boot instead.
  # ponytail: assumes the default PCR 7 binding, which is what a plain
  # `systemd-cryptenroll --tpm2-device=auto` gives.
  luksTpmEnroll = pkgs.writeShellApplication {
    name = "luks-tpm-enroll";
    runtimeInputs = [
      pkgs.coreutils
      config.systemd.package
    ];
    text = ''
      if [[ $(uname -r) == *cachyos-eac* ]]; then
        echo "Run this on the normal boot: a TPM slot for the EAC boot is unsafe." >&2
        exit 1
      fi
      [[ $EUID -eq 0 ]] || exec sudo "$0" "$@"
      systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto ${
        # the boot-test VM in `nix flake check` replaces luks.devices with {}
        config.boot.initrd.luks.devices.cryptroot.device or "/dev/disk/by-partlabel/nixos"
      }
    '';
  };
in
{
  # Not in the EAC child itself, or it would embed its own child, forever.
  environment.systemPackages = lib.mkIf (!config.isSpecialisation) [
    fortniteReboot
    luksTpmEnroll
    eacKernelPackages.kernel.enroll # enroll-cachyos-eac
  ];

  # The EAC service. Its installer drops a binary in /usr/local/bin and units
  # under /usr/lib/systemd/system; these declared units (adapted from nyx's
  # modules/nixos/cachyos-eac.nix) take precedence over the installer's.
  systemd.tmpfiles.rules = [
    "d /usr/local/bin 0755 root root -"
    "d /usr/lib/systemd/system/sockets.target.d 0755 root root -"
  ];
  programs.nix-ld.libraries = [ pkgs.systemd ];
  systemd.sockets.easyanticheat_eos = {
    wantedBy = [ "sockets.target" ];
    socketConfig.ListenSequentialPacket = "@easyanticheat_eos";
  };
  systemd.services.easyanticheat_eos = {
    description = "Easy Anti-Cheat (Epic Online Services)";
    requires = [ "easyanticheat_eos.socket" ];
    startLimitIntervalSec = 10;
    startLimitBurst = 20;
    unitConfig.ConditionPathExists = "/usr/local/bin/easyanticheat_eos";
    environment = {
      EAC_MODE_SERVICE = "1";
      NIX_LD = pkgs.stdenv.cc.bintools.dynamicLinker;
      NIX_LD_LIBRARY_PATH = lib.makeLibraryPath [
        pkgs.systemd
        pkgs.stdenv.cc.cc.lib
      ];
    };
    serviceConfig = {
      ExecStart = "/usr/local/bin/easyanticheat_eos";
      Type = "notify";
      NonBlocking = true;
      TimeoutStartSec = 10;
    };
  };
}
