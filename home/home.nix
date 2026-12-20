{ config, pkgs, ... }:
{
  imports = [
    ./shell.nix
    ./foot.nix
    ./hyprland.nix
    ./noctalia.nix
    ./nvim.nix
    ./nixcord.nix
    ./macchina.nix
    ./oled-refresh.nix
    ./satty.nix
  ];
  
  #create home dir
  home.username      = "vito";
  home.homeDirectory = "/home/vito";
  home.stateVersion  = "25.11";
  
  home.packages = with pkgs; [
    # ── KDE application suite (apps only — no Plasma desktop) ──────────────────
    kdePackages.dolphin          # file manager
    kdePackages.ark              # archive manager
    kdePackages.gwenview         # image viewer
    kdePackages.okular           # PDF / document viewer
    kdePackages.kate             # text editor
    kdePackages.kcalc            # calculator
    kdePackages.kdialog          # native KDE dialogs for scripts/CLI
    kdePackages.kde-cli-tools    # keditfiletype etc. for Dolphin's file-association UI
    kdePackages.filelight        # disk-usage visualiser
    kdePackages.spectacle        # screenshot tool
    kdePackages.kio-extras       # extra KIO protocols (mtp:/, sftp:/, etc.)
    kdePackages.kimageformats    # webp/avif/heif thumbnails in Dolphin/Gwenview
    kdePackages.qtsvg            # SVG rendering for KDE app icons/thumbnails
    haruna
    qbittorrent       # BitTorrent client
    parsec-bin        # Parsec remote desktop/game streaming client
    shared-mime-info
    gimp
    grim
    slurp
    btop
    ripgrep
    fd
    gh
    vim
    claude-code
    easyeffects
    lsp-plugins
    playerctl
    copyq
    satty
    protonup-rs
    prismlauncher
    r2modman
    cloudflared
    jdk
    wlsunset
    # gamescope without the cap_sys_nice setcap wrapper. Steam launches games
    # under no_new_privs, which forbids gaining file capabilities on exec, so
    # /run/wrappers/bin/gamescope aborts with "failed to inherit capabilities"
    # and the game instantly returns to "Play". This plain build runs fine
    # (only loses realtime scheduling priority). Used in FH6 launch options.
    (writeShellScriptBin "gamescope-nocap" ''
      exec ${gamescope}/bin/gamescope "$@"
    '')
    # RED MC (NBA 2K13/2K14 roster editor) run inside the same umu prefix and
    # Proton Heroic uses for 2K14, so it sees the real Saves folder.
    # Extract the RED MC zip (NLSC forum download, login required) into ~/Games/REDMC.
    (writeShellScriptBin "redmc" ''
      exe=$(find "$HOME/Games/REDMC" -maxdepth 3 -iname '*.exe' -print -quit 2>/dev/null)
      [ -n "$exe" ] || { echo "No .exe in ~/Games/REDMC - extract the RED MC zip there" >&2; exit 1; }
      cd "$(dirname "$exe")"
      WINEPREFIX="$HOME/Games/Heroic/Prefixes/NBA2K14" \
      PROTONPATH="$HOME/.config/heroic/tools/proton/Proton-CachyOS-latest" \
      GAMEID=umu-0 exec ${umu-launcher}/bin/umu-run "$exe" "$@"
    '')
  ];

  xdg.desktopEntries.bedrock-on-linux = {
    name = "BedrockOnLinux";
    genericName = "Minecraft Bedrock Launcher";
    comment = "Run Minecraft Bedrock (Windows GDK) on Linux, multiplayer included";
    exec = "env QT_STYLE_OVERRIDE=Fusion bedrock-on-linux gui";
    icon = "bedrock-on-linux";
    terminal = false;
    categories = [ "Game" "ActionGame" ];
    settings = {
      Keywords = "minecraft;bedrock;gdk;wine;proton;mcbe;";
      StartupNotify = "true";
      StartupWMClass = "BedrockOnLinux";
    };
    actions = {
      Play = {
        name = "Play without the launcher";
        exec = "env QT_STYLE_OVERRIDE=Fusion bedrock-on-linux play";
      };
      Editor = {
        name = "Open Bedrock Editor";
        exec = "env QT_STYLE_OVERRIDE=Fusion bedrock-on-linux play --editor";
      };
    };
  };
  home.file.".local/share/applications/bedrock-on-linux.desktop".source =
    "${config.home.path}/share/applications/bedrock-on-linux.desktop";

  # Disable the output inactivity timer (EasyEffects 8.x issue #4470): by
  # default EasyEffects unlinks its output pipeline after 10s of silence, so
  # new Firefox streams start on easyeffects_sink's virtual null-sink clock and
  # get swapped mid-stream onto the hardware ALSA clock once EasyEffects
  # relinks, causing ~15s of severe YouTube playback stutter/desync. Keeping
  # the output pipeline linked avoids the clock swap while leaving the mic
  # input inactivity timer intact.
  services.easyeffects = {
    enable = true;
    settings.EffectsPipelines = {
      outputInactivityTimerEnable = false;
    };
  };
  services.playerctld.enable = true;

  # Terminal Spotify client (replaces ncspot). The default pkgs.spotify-player
  # already builds with image + sixel + streaming enabled, and the default
  # rodio audio backend goes through ALSA -> the PipeWire we already run, so it
  # adds no new audio deps (alsa-lib is already in the closure).
  programs.spotify-player = {
    enable = true;
    settings = {
      # Real-time 64-band frequency bar chart in the playback window. Off by
      # default; needs the streaming feature (on) + local librespot playback.
      enable_audio_visualization = true;
    };
  };

  systemd.user.services.plasma-dolphin = {
    Unit = {
      Description = "Dolphin file manager";
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "dbus";
      BusName = "org.freedesktop.FileManager1";
      ExecStart = "${pkgs.kdePackages.dolphin}/bin/dolphin --daemon";
      Environment = [
        "HOME=/home/vito"
        "XDG_CONFIG_HOME=/home/vito/.config"
        "PATH=${pkgs.kdePackages.dolphin}/bin:${pkgs.kdePackages.kde-cli-tools}/bin:/etc/profiles/per-user/vito/bin:/run/current-system/sw/bin"
        "QT_QPA_PLATFORM=wayland"
        "QT_QPA_PLATFORMTHEME=qt6ct"
        "QT_PLUGIN_PATH=${pkgs.kdePackages.qtstyleplugin-kvantum}/lib/qt-6/plugins:/run/current-system/sw/lib/qt-6/plugins"
        "XDG_DATA_DIRS=${pkgs.kdePackages.dolphin}/share:${pkgs.kdePackages.kio-extras}/share:${pkgs.shared-mime-info}/share:/etc/profiles/per-user/vito/share:/run/current-system/sw/share"
      ];
    };
  };

  programs.firefox = {
    enable = true;
    profiles.default.settings = {
      "widget.use-xdg-desktop-portal.mime-handler" = 1;
      "widget.use-xdg-desktop-portal.file-picker" = 1;
      "widget.use-xdg-desktop-portal.open-uri" = 1;
    };
  };

  stylix.targets.firefox.profileNames = [ "default" ];

  xdg.mimeApps = {
    enable = true;
    # Cover supported formats using the installed apps' own desktop entries.
    defaultApplicationPackages = with pkgs; [
      kdePackages.ark
      kdePackages.gwenview
      haruna
      kdePackages.kate
      kdePackages.okular
    ];
    defaultApplications = {
      "x-scheme-handler/http" = "firefox.desktop";
      "x-scheme-handler/https" = "firefox.desktop";
      "x-scheme-handler/chrome" = "firefox.desktop";
      "text/html" = "firefox.desktop";
      "application/x-extension-htm" = "firefox.desktop";
      "application/x-extension-html" = "firefox.desktop";
      "application/x-extension-shtml" = "firefox.desktop";
      "application/xhtml+xml" = "firefox.desktop";
      "application/x-extension-xhtml" = "firefox.desktop";
      "application/x-extension-xht" = "firefox.desktop";
      "x-scheme-handler/discord" = "vesktop.desktop";
      "x-scheme-handler/claude-cli" = "claude-code-url-handler.desktop";
      "inode/directory" = "org.kde.dolphin.desktop";
      "application/pdf" = "okularApplication_pdf.desktop";
      "application/epub+zip" = "okularApplication_epub.desktop";
      "image/png" = "org.kde.gwenview.desktop";
      "image/jpeg" = "org.kde.gwenview.desktop";
      "image/gif" = "org.kde.gwenview.desktop";
      "image/webp" = "org.kde.gwenview.desktop";
      "image/svg+xml" = "org.kde.gwenview.desktop";
      "image/avif" = "org.kde.gwenview.desktop";
      "video/mp4" = "org.kde.haruna.desktop";
      "video/x-matroska" = "org.kde.haruna.desktop";
      "video/webm" = "org.kde.haruna.desktop";
      "video/quicktime" = "org.kde.haruna.desktop";
      "text/plain" = "org.kde.kate.desktop";
    };
  };

  programs.home-manager.enable = true;
}
