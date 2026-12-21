{
  config,
  dotFilesPackages,
  inputs,
  lib,
  pkgs,
  username,
  ...
}:
let
  # GCP context-aware access needs ECP; `gcloud components install` is refused on nix.
  gcloud = pkgs.google-cloud-sdk.withExtraComponents [
    pkgs.google-cloud-sdk.components.enterprise-certificate-proxy
  ];
  llm = import ../../common/local-llm.nix { inherit lib; };
in
{
  imports = [
    ../../common
  ];

  time.timeZone = "America/Toronto";
  # time.timeZone = "America/Chicago";

  nixpkgs.config.allowUnfree = true;

  nix.settings.trusted-public-keys = [
    "cole-desktop-1:Gy9dhiisebzFg8c6mmsCyihQ+9LivAM1BWiWYx4iZPU="
  ];

  nix.distributedBuilds = true;
  nix.buildMachines = [
    {
      hostName = "100.100.194.119"; # rd (cole-desktop) over tailscale
      sshUser = username;
      sshKey = "/Users/${username}/.ssh/id_ed25519";
      publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUFTRU1GME1tV1c3ZzVhWmpaN2dFY1c2eWhKcFMyVXFqUzkyS2NxQzNOY08gcm9vdEBjb2xlLWRlc2t0b3AK";
      system = "x86_64-linux";
      protocol = "ssh-ng";
      maxJobs = 100;
      supportedFeatures = [
        "benchmark"
        "big-parallel"
      ];
    }
  ];
  nix.settings.builders-use-substitutes = true;

  # launchd's default "Standard" class keeps the daemon (and every build it
  # forks) on the 6 efficiency cores; "Interactive" lets builds use the P-cores too.
  nix.daemonProcessType = "Interactive";

  # Daily, not nix-darwin's weekly default: agent flake evals leave GBs of dead paths a day.
  nix.gc.interval = [
    {
      Hour = 3;
      Minute = 15;
    }
  ];
  nix.optimise.automatic = true;
  # Fires only during Nix builds and frees only dead store paths, so it can't rescue a disk the Go cache filled.
  nix.settings.min-free = 10 * 1024 * 1024 * 1024;
  nix.settings.max-free = 40 * 1024 * 1024 * 1024;

  # Go otherwise keys build-cache entries by absolute package dir, so each ticket worktree caches its own copy.
  environment.variables.GOFLAGS = "-trimpath";

  nix.settings.trusted-users = [
    "root"
    "@admin"
  ];

  system.primaryUser = username;

  # User coniguration
  users.users.${username} = {
    name = username;
    home = "/Users/${username}";
    description = "Cole Fuerth";
    shell = pkgs.zsh;
  };

  environment.systemPackages =
    (with pkgs; [
      act
      docker
      # ffmpeg-full
      # ffpb
      gh
      git-lfs
      libclang
      llama-cpp
      micro
      nil
      nixfmt-tree
      (python314.withPackages (
        ps:
        dotFilesPackages.pyPackages ps
        ++ [
          ps.onnxruntime
          ps.tokenizers
        ]
      ))
    ])
    ++ (with pkgs; [
      # anz deps
      azure-cli
      patchutils
      go_1_27
      gomodifytags
      gcloud
      google-cloud-sql-proxy
      gopls
      gotest
      ko
      nodejs
      pgcli
      postgresql_18
      protoc-gen-go
      typescript
      uv
    ])
    ++ [
      dotFilesPackages.build123d
      dotFilesPackages.f5
      dotFilesPackages.sudoplz
      dotFilesPackages.tour
      # Scripts, not zsh functions: dba-proxy runs its targets under `bash -lc`.
      # Live analytics read replica, so reads never land on the primary.
      (pkgs.writeShellScriptBin "csql-prod" ''
        exec ${pkgs.google-cloud-sql-proxy}/bin/cloud-sql-proxy --port=9471 \
          anzenna-integrations-live:us-west1:anzenna-cloudsql-003-replica-02 --auto-iam-authn "$@"
      '')
      # Built from the anzenna plugin's source into ~/bin (rebuild after a plugin update);
      # this puts it on every shell's PATH, Claude Code's included.
      (pkgs.writeShellScriptBin "dba-proxy" ''
        exec "$HOME/bin/dba-proxy" "$@"
      '')
      (pkgs.writeShellScriptBin "psql-prod" ''
        token=$(${gcloud}/bin/gcloud sql generate-login-token --account=cole@anzenna.ai) || exit 1
        PGPASSWORD=$token exec ${pkgs.postgresql_18}/bin/psql \
          -h 127.0.0.1 -p 9471 -U cole@anzenna.ai -d anzenna "$@"
      '')
      # Test env (app-test, dogfood) has no replica, so this is the primary; dba-proxy forces read-only.
      (pkgs.writeShellScriptBin "csql-dev" ''
        exec ${pkgs.google-cloud-sql-proxy}/bin/cloud-sql-proxy --port=9470 \
          anzenna-integrations:us-west1:anzenna-cloudsql-002 --auto-iam-authn "$@"
      '')
      (pkgs.writeShellScriptBin "psql-dev" ''
        token=$(${gcloud}/bin/gcloud sql generate-login-token --account=cole@anzenna.ai) || exit 1
        PGPASSWORD=$token exec ${pkgs.postgresql_18}/bin/psql \
          -h 127.0.0.1 -p 9470 -U cole@anzenna.ai -d anzenna "$@"
      '')
    ];

  system.defaults = {
    dock = {
      autohide = true;
      mru-spaces = false;
      minimize-to-application = true;
      show-recents = false;
      tilesize = 48;
    };
    finder = {
      AppleShowAllExtensions = true;
      FXEnableExtensionChangeWarning = false;
      ShowPathbar = true;
      ShowStatusBar = true;
    };
    NSGlobalDomain = {
      AppleShowAllExtensions = true;
      InitialKeyRepeat = 14;
      KeyRepeat = 1;
      "com.apple.swipescrolldirection" = true; # Enable natural scrolling
    };
    trackpad = {
      Clicking = true; # Enable tap to click
      TrackpadRightClick = true;
    };
  };

  # Fonts
  fonts.packages = [
    dotFilesPackages.consolas-nf
  ];

  # macOS system version
  system.stateVersion = 5;

  # Enable TouchID for sudo
  security.pam.services.sudo_local.touchIdAuth = true;
  security.pam.services.sudo_local.reattach = true;

  # Homebrew integration
  homebrew = {
    enable = true;
    onActivation = {
      cleanup = "zap";
      autoUpdate = true;
      upgrade = true;
      # Homebrew 4.7+ requires explicit confirmation for `brew bundle --cleanup`;
      # pass --force so activation can proceed non-interactively.
      extraFlags = [ "--force" ];
      # Homebrew 4.7+ enforces HOMEBREW_REQUIRE_TAP_TRUST and refuses to load
      # formulae from untrusted third-party taps. Disable that check for the
      # `brew bundle` invocation here so taps like koekeishiya/formulae and
      # bnomei/tmux-mcp load without manual `brew trust` runs. Interactive shell
      # brew still respects the default trust prompt.
      extraEnv = {
        HOMEBREW_NO_REQUIRE_TAP_TRUST = "1";
      };
    };
    # macOS-specific apps that aren't available in nixpkgs or work better via Homebrew
    casks = [
      # gui apps
      "antigravity"
      "antigravity-cli"
      "bambu-studio"
      "brave-browser"
      "claude-code@latest"
      "deskflow"
      # Formerly the "windsurf" cask.
      "devin-desktop"
      "discord"
      "firefox"
      "freecad"
      "ghostty"
      "google-chrome"
      # Formerly the "cursor" cask.
      "grok-build-app"
      "hot"
      "kiro"
      "linear"
      "localsend"
      "logi-options+"
      "openscad@snapshot" # manifold backend, matches openscad-unstable on cole-desktop
      "orbstack"
      "private-internet-access"
      "unnaturalscrollwheels"
      "signal"
      "slack"
      "spotify"
      "steam"
      "tailscale-app"
      "utm"
      "visual-studio-code"
      "vlc"
    ];
    taps = [
      # third party repos
      "deskflow/tap"
      "bnomei/tmux-mcp"
      "koekeishiya/formulae"
      "hashicorp/tap"
    ];
    brews = [
      # non gui apps
      "afsctool"
      "container"
      "coreutils"
      "golangci-lint"
      "hashicorp/tap/terraform"
      "herdr"
      "java"
      "protobuf"
      "koekeishiya/formulae/yabai"
      "koekeishiya/formulae/skhd"
      "bnomei/tmux-mcp/tmux-mcp-rs"
    ];
  };

  # Programs
  programs = {
    zsh.enable = true;
  };

  # Home-manager configuration for this machine
  home-manager.users.${username} = {
    imports = [
      "${inputs.dschana-system-config}/dev-shared/neovim.nix"
      # opencode against cole-desktop's llama.cpp and Basalt models, over
      # tailscale. Its IPv4: both servers listen on IPv4 only, and MagicDNS's
      # cole-desktop also resolves to an IPv6 address.
      (llm.opencode "100.100.194.119")
    ];

    home.file.".config/btop/btop.conf".source = lib.mkForce (
      pkgs.writeText "btop.conf" ''
        ${builtins.readFile ../../../.config/btop/btop.conf}
        color_theme = "Default"
        theme_background = True
      ''
    );

    programs.tmux = {
      enable = true;
      mouse = true;
      # keyMode = "vi";
      plugins = with pkgs.tmuxPlugins; [
        sensible
        resurrect
      ];
      extraConfig = ''
        # Forward modified keys (Ctrl+Arrow, Ctrl+Backspace, etc.) to inner programs
        set -g xterm-keys on

        # Truecolor + 256-color so starship/Nerd Fonts render correctly inside tmux
        set -g default-terminal "tmux-256color"
        set -as terminal-features ",xterm-256color:RGB"
        set -as terminal-features ",ghostty:RGB"

        # Style status bar
        set -g status-style fg=white,bg=black
        set -g window-status-current-style fg=green,bg=black
        set -g pane-active-border-style fg=green,bg=black
        set -g window-status-format " #I:#W#F "
        set -g window-status-current-format " #I:#W#F "
        set -g window-status-current-style bg=green,fg=black
        set -g window-status-activity-style bg=black,fg=yellow
        set -g window-status-separator ""
        set -g status-justify centre

        # Mouse scrolling
        bind -n WheelUpPane if-shell -F -t = "#{mouse_any_flag}" "send-keys -M" "if -Ft= '#{pane_in_mode}' 'send-keys -M' 'select-pane -t=; copy-mode -e; send-keys -M'"
        bind -n WheelDownPane select-pane -t= \; send-keys -M
        bind -n C-WheelUpPane select-pane -t= \; copy-mode -e \; send-keys -M
        bind -T copy-mode-vi    C-WheelUpPane   send-keys -X halfpage-up
        bind -T copy-mode-vi    C-WheelDownPane send-keys -X halfpage-down
        bind -T copy-mode-emacs C-WheelUpPane   send-keys -X halfpage-up
        bind -T copy-mode-emacs C-WheelDownPane send-keys -X halfpage-down

        # macOS clipboard
        unbind -T copy-mode-vi Enter
        bind-key -T copy-mode-vi Enter send-keys -X copy-pipe-and-cancel "pbcopy"
        bind-key -T copy-mode-vi MouseDragEnd1Pane send-keys -X copy-pipe-and-cancel "pbcopy"
      '';
    };

    programs.ssh = {
      settings."*".AddKeysToAgent = "yes";
      enableDefaultConfig = false;
    };

    programs.git = {
      enable = true;
      settings = {
        url."git@github.com:".insteadOf = "https://github.com/";
        # user.email = "cole@anzenna.ai";
      };
    };

    programs.vscode.enable = false;

    home.sessionVariables = {
      GOPRIVATE = "github.com/anzenna-ai";
      SUDO_ASKPASS = "${dotFilesPackages.sudoplz}/bin/askpass";
    };

    programs.zsh.initContent = ''
      eval "$(/opt/homebrew/bin/brew shellenv)"
      export GOPATH=$HOME/go
      export GOPRIVATE=github.com/anzenna-ai
      export ANZENNA_LIBRARY="/Users/cole/anzenna/anzenna-library"
      export SWAGPATH="/Users/cole/anzenna/misc/openapi-generator"

      [ -f "$HOME/.work-env" ] && . "$HOME/.work-env"
    '';

    programs.zsh.shellAliases = {
      ndarwin = "nix run nixpkgs#nix-output-monitor -- build .#darwinConfigurations.cole-darwin.system";
    };

    # Yabai and skhd launchd services
    launchd.agents = {
      # herdr-core (its own install.sh; the Herdr app keeps it updated) only starts on demand. After a reboot
      # the first demand could be the phone over SSH, and an SSH-started core gives its terminals no login
      # keychain. Waking it here makes it a GUI start: `hc` hands it to a one-shot launchd job and exits.
      herdr-core = {
        enable = true;
        config = {
          ProgramArguments = [
            "/Users/${username}/.local/bin/hc"
            "server"
            "status"
          ];
          RunAtLoad = true;
        };
      };
      skhd = {
        enable = true;
        config = {
          ProgramArguments = [ "/opt/homebrew/bin/skhd" ];
          KeepAlive = true;
          RunAtLoad = true;
          StandardOutPath = "/tmp/skhd.out.log";
          StandardErrorPath = "/tmp/skhd.err.log";
        };
      };
    };

    # Yabai tiling window manager config
    home.file.".yabairc" = {
      executable = true;
      text = ''
        #!/usr/bin/env sh

        /opt/homebrew/bin/yabai -m config layout                 bsp
        /opt/homebrew/bin/yabai -m config window_placement       second_child
        /opt/homebrew/bin/yabai -m config top_padding            8
        /opt/homebrew/bin/yabai -m config bottom_padding         8
        /opt/homebrew/bin/yabai -m config left_padding           8
        /opt/homebrew/bin/yabai -m config right_padding          8
        /opt/homebrew/bin/yabai -m config window_gap             8
        /opt/homebrew/bin/yabai -m config mouse_follows_focus    off
        /opt/homebrew/bin/yabai -m config focus_follows_mouse    off
        /opt/homebrew/bin/yabai -m config mouse_modifier         alt
        /opt/homebrew/bin/yabai -m config mouse_action1          move
        /opt/homebrew/bin/yabai -m config mouse_action2          resize
        /opt/homebrew/bin/yabai -m config window_shadow          float
        /opt/homebrew/bin/yabai -m config split_ratio            0.5
        /opt/homebrew/bin/yabai -m config auto_balance           off
      '';
    };

    # skhd hotkey daemon config
    home.file.".skhdrc".text = ''
      # focus window
      alt - j : /opt/homebrew/bin/yabai -m window --focus west
      alt - k : /opt/homebrew/bin/yabai -m window --focus south
      alt - i : /opt/homebrew/bin/yabai -m window --focus north
      alt - l : /opt/homebrew/bin/yabai -m window --focus east

      # swap window
      shift + alt - j : /opt/homebrew/bin/yabai -m window --swap west
      shift + alt - k : /opt/homebrew/bin/yabai -m window --swap south
      shift + alt - i : /opt/homebrew/bin/yabai -m window --swap north
      shift + alt - l : /opt/homebrew/bin/yabai -m window --swap east

      # move window
      ctrl + alt - j : /opt/homebrew/bin/yabai -m window --warp west
      ctrl + alt - k : /opt/homebrew/bin/yabai -m window --warp south
      ctrl + alt - i : /opt/homebrew/bin/yabai -m window --warp north
      ctrl + alt - l : /opt/homebrew/bin/yabai -m window --warp east

      # toggle float and center
      alt - t : /opt/homebrew/bin/yabai -m window --toggle float --grid 4:4:1:1:2:2

      # toggle fullscreen
      alt - f : /opt/homebrew/bin/yabai -m window --toggle zoom-fullscreen

      # balance tree
      shift + alt - 0 : /opt/homebrew/bin/yabai -m space --balance

      # focus spaces
      alt - 1 : /opt/homebrew/bin/yabai -m space --focus 1
      alt - 2 : /opt/homebrew/bin/yabai -m space --focus 2
      alt - 3 : /opt/homebrew/bin/yabai -m space --focus 3
      alt - 4 : /opt/homebrew/bin/yabai -m space --focus 4
      alt - 5 : /opt/homebrew/bin/yabai -m space --focus 5

      # move window to space
      shift + alt - 1 : /opt/homebrew/bin/yabai -m window --space 1
      shift + alt - 2 : /opt/homebrew/bin/yabai -m window --space 2
      shift + alt - 3 : /opt/homebrew/bin/yabai -m window --space 3
      shift + alt - 4 : /opt/homebrew/bin/yabai -m window --space 4
      shift + alt - 5 : /opt/homebrew/bin/yabai -m window --space 5
    '';

    home.file."go/bin/f5".source = "${dotFilesPackages.f5}/bin/f5";
    home.file."go/bin/protoc-gen-go".source = "${pkgs.protoc-gen-go}/bin/protoc-gen-go";

    # dba-proxy (anzenna plugin): `:customer` marks a target holding customer data.
    home.file.".config/dba-proxy/targets".text = ''
      prod:customer   psql-prod
      dev:customer    psql-dev
    '';

    # Ghostty terminal config
    home.file.".config/ghostty/config".text = ''
      font-family = "Consolas Nerd Font Mono"
      # macos-titlebar-style = hidden
      theme = dark:Atom One Dark,light:Atom One Light
    '';
    # SSH in from Ghostty sends TERM=xterm-ghostty, which macOS has no terminfo for, so zsh can't move
    # the cursor and re-echoes every keystroke. It must be in ~/.terminfo: /bin/zsh looks TERM up before
    # /etc/zshenv sets TERMINFO_DIRS and never picks up entries added there later.
    home.file.".terminfo".source = "${pkgs.ghostty-bin.terminfo}/share/terminfo";
  };
}
