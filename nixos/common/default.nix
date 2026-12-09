{
  config,
  inputs,
  isDarwin ? false,
  lib,
  pkgs,
  host,
  ...
}:
let
  cfg = config.nixcfg;
  isLinux = !isDarwin;
in
{
  imports = [ ./ssh.nix ];

  options = {
    nixcfg = {
      enable = lib.mkOption {
        default = true;
        description = ''
          Anything that goes on every system.
        '';
        type = lib.types.bool;
      };
    };
  };
  config = lib.mkIf cfg.enable (
    lib.mkMerge (
      [
        # Cross-platform configuration
        {
          nixpkgs.overlays = [ (import ../../overlays inputs) ];
          nixpkgs.config.allowUnfree = lib.mkForce true;

          nix = {
            gc = {
              automatic = true;
              # Shared so the Mac prunes too: without it the scheduled run never
              # deletes old generations, so nothing they pin is ever collected.
              options = "--delete-older-than 7d";
            };
            settings = {
              experimental-features = [
                "nix-command"
                "flakes"
              ];
              max-jobs = "auto";
              substituters = [
                "https://nix-community.cachix.org"
                "https://cache.nixos-cuda.org"
                "https://install.determinate.systems"
              ];
              trusted-public-keys = [
                "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
                "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
                "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
              ];
            };
          };

          environment.systemPackages =
            with pkgs;
            [
              _7zz
              binutils # provides strings, objdump, nm, etc.
              cargo
              curl
              dig
              eza
              file
              fresh-editor
              git
              gnupg
              inetutils
              lsof
              man-pages
              man-pages-posix
              micro
              nano
              nix-index
              nix-output-monitor
              nmap
              nvd
              openssh
              openssl
              pigz
              pv
              ranger
              ripgrep
              rsync
              rustc
              tmux
              unrar
              unzip
              vim
              wget
              zip
            ]
            ++ lib.optionals isLinux [
              gptfdisk
              iotop
              nodejs_22 # Claude Code plugin hooks run `node`
              usbutils
            ]
            ++ lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
              rar # x86_64 only
            ];

          # Set your time zone.
          time.timeZone = lib.mkDefault "America/Los_Angeles";

          # No VISUAL: git/sudoedit prefer it over EDITOR, and `code` returns
          # before you finish without --wait (and has no window over SSH).
          environment.variables.EDITOR = lib.mkForce "fresh";
          # `cargo install` targets; $HOME since it's /Users on darwin, /home on Linux.
          environment.extraInit = ''export PATH="$HOME/.cargo/bin:$PATH"'';
          programs = {
            gnupg.agent = {
              enable = true;
              enableSSHSupport = true;
            };
            vim.enable = true;
            zsh.enable = true;
          };
        }
      ]
      ++ lib.optionals isLinux [
        # Linux-specific configuration
        {
          # Back /tmp with a tmpfs (defaults to 50% of RAM). It starts empty every
          # boot, so systemd-tmpfiles-setup no longer has to recursively unlink a
          # session's worth of files off the btrfs root before sysinit.target --
          # that wipe was blocking boot for minutes. It also means /tmp can no
          # longer eat the system disk. cleanOnBoot stays as a cheap fallback for
          # any host that overrides useTmpfs back to false.
          boot.tmp.useTmpfs = lib.mkDefault true;
          boot.tmp.cleanOnBoot = lib.mkDefault true;

          # Nix builds default to $TMPDIR=/tmp; point the daemon at disk-backed
          # /var/tmp so a large build spills to the SSD instead of exhausting RAM.
          systemd.services.nix-daemon.environment.TMPDIR = lib.mkDefault "/var/tmp";

          # Don't link packages' "doc" outputs into the system path. This keeps
          # broken upstream doc builds (e.g. CPython's Sphinx docs) out of the
          # closure; man/info pages are still installed.
          documentation.doc.enable = false;

          nix.gc = {
            randomizedDelaySec = "45min";
          };

          nix.settings = {
            auto-optimise-store = true;
            eval-cores = 0;
            experimental-features = [
              "parallel-eval"
            ];
          };

          nix.registry.nixpkgs = {
            flake = inputs.nixpkgs;
            to = {
              type = "path";
              path = pkgs.path;
              narHash = builtins.readFile (
                pkgs.runCommandLocal "get-nixpkgs-hash" {
                  nativeBuildInputs = [ pkgs.nix ];
                } "nix-hash --type sha256 --sri ${pkgs.path} > $out"
              );
            };
          };

          programs = {
            appimage = {
              enable = true;
              binfmt = true;
            };
            java = {
              enable = true;
              package = pkgs.jdk25;
            };
            nix-ld = {
              enable = true;
              libraries = with pkgs; [
                stdenv.cc.cc.lib
                openssl
                curl
                git
                nodejs_22
                python3
              ];
            };
          };

          networking = {
            hostName = host; # Define your hostname.
            networkmanager.enable = true;
            firewall.enable = lib.mkDefault true;
          };

          services = {
            avahi = {
              enable = lib.mkDefault true;
              nssmdns4 = true;
              openFirewall = true;
              publish = {
                enable = true;
                userServices = true;
                addresses = true;
              };
            };
            fwupd.enable = lib.mkDefault true;
            openssh = {
              enable = lib.mkDefault true;
              settings.PasswordAuthentication = lib.mkDefault false;
            };
          };

          virtualisation = {
            vmVariant = {
              virtualisation = {
                cores = lib.mkDefault 8;
                memorySize = lib.mkDefault 8192;
              };
            };
            docker = {
              enable = lib.mkDefault true;
              daemon.settings.features.cdi = true;
            };
          };
        }
      ]
    )
  );

}
