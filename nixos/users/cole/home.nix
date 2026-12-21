{
  config,
  lib,
  pkgs,
  inputs,
  username,
  dotFilesPackages,
  ...
}:
{
  config = {
    home = {
      # Set the base home-manager options
      inherit username;
      homeDirectory = if pkgs.stdenv.isDarwin then "/Users/${username}" else "/home/${username}";
      stateVersion = lib.mkDefault "25.11";
      language.base = "en_US.UTF-8";
      packages =
        (with pkgs; [
          inxi
          ncdu
          fastfetch
        ])
        ++ dotFilesPackages.scriptPackages;
    };

    programs = {
      btop.enable = true;
      direnv.enable = true;
      firefox =
        with pkgs;
        lib.mkIf (!pkgs.stdenv.isDarwin) {
          enable = lib.mkDefault true;
          nativeMessagingHosts = [ firefoxpwa ];
        };
      gh.enable = true;
      git = {
        enable = true;
        settings = {
          user = {
            name = lib.mkDefault "Cole Fuerth";
            email = lib.mkDefault "colefuerth@gmail.com";
            signingkey = "${config.home.homeDirectory}/.ssh/id_ed25519.pub";
          };
          commit.gpgsign = true;
          gpg = {
            format = "ssh";
            ssh.allowedSignersFile = "${config.home.homeDirectory}/.ssh/allowed_signers";
          };
        };
      };
      gpg.enable = true;
      home-manager.enable = true;
      mcfly = {
        enable = true;
        # Default darkmode palette prints bright white (ANSI 15) on the terminal's own bg, so it vanishes
        # under a light theme. "reset" = terminal fg; grey (7) == white (15) in Atom One Dark, so dark is unchanged.
        settings.colors.darkmode = {
          prompt = "reset";
          results_fg = "reset";
          results_selection_bg = "grey";
        };
      };
      ssh = {
        enable = lib.mkDefault true;
        package = pkgs.openssh.override { withKerberos = true; };
      };
      starship.enable = true;
      vscode = {
        enable = lib.mkDefault true;
      };
      zsh = {
        enable = true;
        enableCompletion = true;
        autosuggestion.enable = true;
        syntaxHighlighting.enable = true;

        # Enable oh-my-zsh for better compatibility with your original setup
        oh-my-zsh = {
          enable = true;
          plugins = [ "git" ];
          theme = ""; # Empty theme since we use starship
        };
        history.append = true;
        history.expireDuplicatesFirst = true;
        history.extended = true;
        history.ignoreDups = true;

        loginExtra = ''
          # Run the welcome screen on shell startup (only in interactive shells,
          # and skip inside tmux panes so it doesn't fire on every new pane)
          if [[ -o interactive ]] && [[ -z "$TMUX" ]] && [[ -f "${dotFilesPackages.welcome}" ]]; then
            bash "${dotFilesPackages.welcome}"
          fi
        '';

        # Fix Ctrl+Left/Right key bindings for word movement
        initContent =
          let
            # Add nix completions to fpath BEFORE compinit runs
            zshConfigPreInit = lib.mkOrder 100 ''
              fpath=(${pkgs.nix}/share/zsh/site-functions $fpath)
            '';
            # general / path
            zshConfig = lib.mkOrder 1000 ''
              # Set SHRC variable for compatibility with your scripts
              export SHRC="zsh"

              # ncdu wrapper to use config from repo
              alias ncdu='XDG_CONFIG_HOME="${dotFilesPackages.configs}" ncdu'

              # Load all aliases
              for f in ${dotFilesPackages.aliases}/*; do
                if [[ -f "$f" ]]; then
                  fname="$(basename "$f")"
                  # Check if file contains bash-only commands
                  if ! grep -q "shopt\|complete " "$f" 2>/dev/null; then
                    # echo "Loading alias file: $fname"
                    source "$f"
                  else
                    echo "Skipping bash-only alias file: $fname"
                  fi
                fi
              done
            '';
            # dev shell setup
            zshConfigLateInit = lib.mkOrder 1500 ''
              # Key bindings for word movement
              bindkey "^[[1;5C" forward-word    # Ctrl+Right
              bindkey "^[[1;5D" backward-word   # Ctrl+Left
              bindkey "^[[3~" delete-char       # Delete key
              bindkey "^[[H" beginning-of-line  # Home key
              bindkey "^[[F" end-of-line        # End key

              # Ctrl+Backspace to delete word backward
              bindkey "^H" backward-kill-word
              bindkey "^?" backward-delete-char

              # Ctrl+Enter to accept line (insert newline in multi-line mode)
              bindkey "^M" accept-line

              # home-manager now skips starship on TERM=linux (the VT console); the
              # prompt config is plain ASCII, so run it there ourselves.
              if [[ "$TERM" == "linux" ]]; then
                eval "$(${pkgs.starship}/bin/starship init zsh)"
              fi
            '';
          in
          lib.mkMerge [
            zshConfigPreInit
            zshConfig
            zshConfigLateInit
          ];
      };
    };

    home.file.".ssh/allowed_signers".text = ''
      * ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIIw7/9vkQKS0ultxI6Pbb7wqDlkE120uUw/Hr2UVvcG
    '';
    home.file.".config/btop/btop.conf".source = "${dotFilesPackages.configs}/btop/btop.conf";
    home.file.".config/ncdu/config".source = "${dotFilesPackages.configs}/ncdu/config";
    # clang-format only looks in the formatted file's parent dirs, so ~ makes
    # this the default for anything under home without its own .clang-format.
    home.file.".clang-format".source = "${dotFilesPackages.configs}/.clang-format";
    home.file.".config/starship.toml".source = "${dotFilesPackages.configs}/starship.toml";
    home.file.".config/flameshot/flameshot.ini".source =
      "${dotFilesPackages.configs}/flameshot/flameshot.ini";
    home.file.".config/ranger/rc.conf".source = "${dotFilesPackages.configs}/ranger/rc.conf";
    # mcfly reads its config from directories-next's data dir, which on macOS isn't the XDG one HM writes.
    home.file."Library/Application Support/McFly/config.toml" = lib.mkIf pkgs.stdenv.isDarwin {
      inherit (config.xdg.dataFile."mcfly/config.toml") source;
    };
    home.activation.herdrConfig =
      let
        herdrConfig = pkgs.writeText "herdr-config.toml" ''
          [keys]
          new_tab = "prefix+c"
          rename_tab = "prefix+,"
          previous_tab = "prefix+p"
          next_tab = "prefix+n"
          focus_pane_left = "prefix+left"
          focus_pane_down = "prefix+down"
          focus_pane_up = "prefix+up"
          focus_pane_right = "prefix+right"
          split_vertical = "prefix+%"
          split_horizontal = "prefix+\""

          [theme]
          name = "one-dark"
          auto_switch = true
          light_name = "one-light"
          dark_name = "one-dark"
        '';
      in
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        $DRY_RUN_CMD install $VERBOSE_ARG -Dm644 ${herdrConfig} ${config.home.homeDirectory}/.config/herdr/config.toml
      '';
    # herdr-core only brings a kept terminal back as its program if the program reported an OSC 7577
    # resume command; Claude Code doesn't, so without this a reboot restores bare shells.
    home.file.".claude/hooks/osc7577-resume" = {
      source = pkgs.writeScript "osc7577-resume" ''
        #!${pkgs.python3}/bin/python3
        ${builtins.readFile ./osc7577-resume.py}
      '';
      force = true;
    };
    # settings.json stays writable (Claude Code and herdr edit it), so register the hook in place.
    home.activation.claudeResumeHook =
      let
        hook = "${config.home.homeDirectory}/.claude/hooks/osc7577-resume";
        settings = "${config.home.homeDirectory}/.claude/settings.json";
      in
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        [ -s ${settings} ] || echo '{}' > ${settings}
        ${pkgs.jq}/bin/jq --arg cmd ${hook} '
          reduce ("SessionStart", "SessionEnd") as $e (.;
            if any(.hooks[$e][]?.hooks[]?; .command == $cmd) then .
            else .hooks[$e] += [{hooks: [{type: "command", command: $cmd, timeout: 10}]}] end)
        ' ${settings} > ${settings}.tmp
        cmp -s ${settings} ${settings}.tmp || $DRY_RUN_CMD mv ${settings}.tmp ${settings}
        rm -f ${settings}.tmp
      '';
    services.gpg-agent = {
      enable = true;
      enableBashIntegration = true;
      enableSshSupport = true;
    };
  };
}
