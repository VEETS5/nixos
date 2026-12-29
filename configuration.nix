{ config, pkgs, lib, inputs, ... }:

let
  hostname  = config.networking.hostName;
  isLaptop  = hostname == "nixpad";
  isDesktop = hostname == "nixtop";
  gpuType   = if isDesktop then "amd" else "intel";
  # Whatever single image sits in wallpaper/ becomes the wallpaper — any
  # filename, any format. Swap it with the `wp <image>` alias (set-wallpaper.sh).
  wallpaper = ./wallpaper + "/${builtins.head
    (builtins.filter (n: !(lib.hasPrefix "." n))
      (builtins.attrNames (builtins.readDir ./wallpaper)))}";
in
{
  imports = [
    ./nix/steam.nix
    (import ./nix/stylix.nix { inherit pkgs wallpaper; })
    ./nix/grub.nix
    ./nix/greeter.nix
    ./nix/wireguard.nix
    ./nix/xpanel.nix
  ];
  # ── Bootloader ──────────────────────────────────────────────────────────────
   boot.loader.efi.canTouchEfiVariables = false;

  # ── Kernel / WiFi driver ────────────────────────────────────────────────────
  # Track the latest mainline kernel for the freshest ath12k WiFi 7 driver. The
  # WCN7850 card's ath12k support is still maturing and improves notably release
  # over release (latency/jitter, power mgmt, MLO fixes); 6.18 → 7.1 is a large
  # jump. If a newer kernel ever regresses amdgpu or boot, pick the previous
  # generation in GRUB to roll back instantly.
  boot.kernelPackages = pkgs.linuxPackages_latest;
  # Pull in all redistributable firmware blobs (newest ath12k/QCA firmware).
  hardware.enableRedistributableFirmware = true;

  # ── Hibernation ─────────────────────────────────────────────────────────────
  # amdgpu hangs under s2idle and during runtime PM, which crashes the box
  # mid-hibernate and leaves no valid image to resume from. Force deep S3 and
  # disable amdgpu runtime PM on the desktop. Also pass resume= explicitly in
  # UUID= form so the initramfs finds the swap partition regardless of how
  # GRUB's os-prober flow rewrites the cmdline.
  boot.kernelParams = lib.optionals isDesktop [
    "mem_sleep_default=deep"
    "amdgpu.runpm=0"
    "resume=UUID=4c3e969c-424b-4194-ae10-db2fe2f555c3"
  ];

  # ── Networking ──────────────────────────────────────────────────────────────
  networking.networkmanager.enable = true;
  # Use iwd as the wifi backend instead of wpa_supplicant: more modern, smarter
  # background scanning (wpa_supplicant's off-channel roam scans caused periodic
  # latency spikes / rubber-banding on the ath12k WiFi 7 card).
  networking.networkmanager.wifi.backend = "iwd";
  # Disable wifi power saving: the radio dozing between beacons added latency
  # spikes/jitter that hurt online games. Keep the link hot.
  #
  # NOTE: networking.networkmanager.wifi.powersave only takes effect with the
  # wpa_supplicant backend. We use the iwd backend (below), which manages the
  # device directly and IGNORES this option — it silently never reaches the live
  # NetworkManager.conf, and iwd leaves 802.11 power save ON. Symptom: a perfect
  # link (-41 dBm, 1200 Mbit/s, 0 retries) but gateway ping avg ~50ms / max 200ms+
  # because the radio sleeps between beacons → in-game lag. We keep this line as
  # documentation but enforce it for real with the dispatcher script below.
  networking.networkmanager.wifi.powersave = false;
  # Backend-independent enforcement: on every interface "up" event, force the
  # driver's power save off. NetworkManager fires dispatcher scripts on connect
  # regardless of backend, and this runs AFTER iwd associates, so it overrides
  # whatever iwd set. iw errors harmlessly on non-wifi interfaces (|| true).
  networking.networkmanager.dispatcherScripts = [{
    type = "basic";
    source = pkgs.writeShellScript "wifi-powersave-off" ''
      [ "$2" = "up" ] && ${pkgs.iw}/bin/iw dev "$1" set power_save off 2>/dev/null || true
    '';
  }];
  # Steer iwd off the 6GHz band. iwd does its own BSS selection and ignores
  # NetworkManager's per-profile BSSID lock, so it kept associating to a weak
  # 6GHz AP (~54/100 signal, 65 Mbit/s) → huge local-link ping jitter
  # (gateway RTT min 1.8ms / avg 25ms / max 145ms). 5GHz penetrates better and
  # is rock-steady here. 0.0 disables the band in iwd's ranking; use 0.5 if you
  # want 6GHz kept only as a last-resort fallback.
  networking.wireless.iwd.settings.Rank.BandModifier6GHz = 0.0;

  # NBA 2K14 stalls on its dead online servers (3-8 fps stutter under Proton).
  # Blackholing them locally makes the requests fail fast → smooth 60 fps.
  networking.hosts."127.0.0.1" = [ "nba2k14.pc.2ksports.com" "ns.take2games.com" ];

  # Calibre → jailbroken Kindle (KOReader): 8080 content server, 8908 wireless
  # device connection (set in calibre's Smart Device settings), UDP = auto-discovery.
  networking.firewall.allowedTCPPorts = [ 8080 8908 ];
  networking.firewall.allowedUDPPorts = [ 54982 48123 39001 44044 59678 ];

  # Pin the ethernet NIC (RTL8126A) to gigabit-only autonegotiation. Gigabit link
  # training on this cable is marginal — it takes two attempts and ~8s to settle.
  # The Realtek PHY counts failed attempts and then "downshifts": it gives up and
  # settles at 100Mb/s Full, where it stays until the next link event. Symptom is
  # wired being SLOWER than wifi (100Mb caps you around 94 Mbit/s, well under what
  # the WiFi 7 card does). The kernel says so outright:
  #   "Downshift occurred from negotiated speed 1Gbps to actual speed 100Mbps"
  # The PHY's downshift tunable is not exposed by this driver (ethtool
  # --set-phy-tunable downshift → "Operation not supported"), so we can't disable
  # it directly. Instead we remove its escape hatch: advertise ONLY 1000baseT/Full,
  # so autonegotiation has no 100Mb mode left to fall back to.
  #
  # TRADEOFF: if the link ever genuinely can't train gigabit, you get NO link
  # rather than a slow one — wifi is the fallback. The underlying cable/port is
  # still marginal and worth replacing; this makes the failure loud instead of
  # silently slow. Deliberately NOT advertising 2500/5000baseT (the NIC supports
  # both): the switch is gigabit, and asking a marginal cable for more than 1G
  # would only add training failures. Add them here if the switch is upgraded.
  systemd.network.links = lib.mkIf isDesktop {
    "10-enp15s0-gigabit" = {
      matchConfig.MACAddress = "34:5a:60:d7:54:d3";
      linkConfig.Advertise = "1000baset-full";
    };
  };

  # ── Locale ──────────────────────────────────────────────────────────────────
  time.timeZone = "America/Chicago";
  i18n.defaultLocale = "en_US.UTF-8";
  services.xserver.xkb = { layout = "us"; variant = ""; };

  # ── User ────────────────────────────────────────────────────────────────────
  users.users.vito = {
    isNormalUser = true;
    description  = "Vito Torina";
    extraGroups  = [ "networkmanager" "wheel" "seat" "video" "audio" "input" "docker" "dialout" ];
  };

  # ── Nix ─────────────────────────────────────────────────────────────────────
  nixpkgs.config.allowUnfree = true;
  # radicle-node has a known vulnerability for private repos (unencrypted/unauthenticated
  # node traffic); allow it explicitly so nixos-rebuild succeeds.
  nixpkgs.config.permittedInsecurePackages = [
    "radicle-node-1.11.0"
  ];
  # t3code's local voice model loads prebuilt koffi/transcribe-cpp libs that need
  # libstdc++ (and libvulkan for GPU) but the nixpkgs wrapper adds no lib path,
  # so voice fails with "libstdc++.so.6: cannot open shared object file".
  # shortcut: LD_LIBRARY_PATH leaks into t3code's agents/terminals; drop once nixpkgs patches it.
  nixpkgs.overlays = [ (final: prev: {
    # Serve DaVinci Resolve from its separately pinned flake input so routine
    # `nix flake update` runs don't re-download/rebuild the ~4.5GB unfree bundle.
    davinci-resolve = (import inputs.nixpkgs-davinci {
      inherit (prev.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    }).davinci-resolve;

    # web.archive.org returns HTTP 429 to curl's default User-Agent, breaking
    # nixpkgs's parsec-bin fetchurl on uncached builds.
    parsec-bin = prev.parsec-bin.override {
      fetchurl = args: prev.fetchurl (args // {
        curlOptsList = (args.curlOptsList or [ ]) ++ [ "-A" "Mozilla/5.0" ];
      });
    };

    t3code = prev.symlinkJoin {
      inherit (prev.t3code) name meta;
      paths = [ prev.t3code ];
      nativeBuildInputs = [ prev.makeWrapper ];
      postBuild = ''
        for b in t3 t3code-desktop; do
          wrapProgram $out/bin/$b --prefix LD_LIBRARY_PATH : ${prev.lib.makeLibraryPath [ prev.stdenv.cc.cc.lib prev.vulkan-loader ]}
        done
      '';
    };
  }) ];
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.auto-optimise-store = true;

  # Lets generic-linux dynamically-linked binaries run (e.g. uv's prebuilt Python).
  programs.nix-ld.enable = true;
  # Desktop libraries for downloaded browsers (Camoufox, GearCaddie's Golf Galaxy scraper).
  programs.nix-ld.libraries = with pkgs; [
    alsa-lib
    atk
    cairo
    dbus
    fontconfig
    freetype
    gdk-pixbuf
    glib
    gtk3
    pango
    xorg.libX11
    xorg.libXcomposite
    xorg.libXcursor
    xorg.libXdamage
    xorg.libXext
    xorg.libXfixes
    xorg.libXi
    xorg.libXrandr
    xorg.libXrender
    xorg.libxcb
  ];

  # Wayland settings
  programs.xwayland.enable = true;
  # ── GPU ─────────────────────────────────────────────────────────────────────
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs;
      if gpuType == "amd" then [
        rocmPackages.clr.icd
      ] else [
        intel-media-driver
        libvdpau-va-gl
      ];
  };

  environment.sessionVariables = {
    LIBVA_DRIVER_NAME  = if gpuType == "intel" then "iHD" else "radeonsi"; # empty string breaks VAAPI (libva looks for "_drv_video.so")
    NIXOS_OZONE_WL     = "1";
    MOZ_ENABLE_WAYLAND = "1";
    # Force GTK apps (Steam, etc.) to route their file dialogs through the xdg
    # portal instead of drawing their own bundled GTK file chooser — without
    # this, Steam's "Add Non-Steam Game / Browse" ignores the portal entirely
    # and shows the GNOME-style picker regardless of the portal config above.
    GTK_USE_PORTAL     = "1";
    PKG_CONFIG_PATH    = "/run/current-system/sw/lib/pkgconfig:/run/current-system/sw/share/pkgconfig";
    # Playwright drives the SYSTEM chromium (below) for GearCaddie's local scrape
    # backend — never a Playwright-downloaded browser, and never Firefox (the
    # daily browser stays untouched). Route A per gearcaddie DECISIONS 2026-07-18:
    # nixpkgs chromium + executablePath avoids the npm-vs-driver version treadmill.
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD           = "1";
    PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
    PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH        = "${pkgs.chromium}/bin/chromium";
    XDG_DATA_DIRS       = lib.mkForce [
      "/run/current-system/sw/share"
      "/home/vito/.nix-profile/share"
      "/etc/profiles/per-user/vito/share"
    ];
  };

  # ── Hyprland ────────────────────────────────────────────────────────────────
  programs.hyprland.enable = true;
  services.gnome.gnome-keyring.enable = true;
  services.seatd.enable = true;
  security.polkit.enable = true;

  # seatd.service upstream uses Type=notify and bridges seatd's readiness (its
  # `-n` fd flag) into systemd via `s6-notify-socket-from-fd`. That bridge is
  # broken under systemd 260.1 (PID1 logs "Extra notification messages sent with
  # BARRIER=1, ignoring everything"), so systemd never sees seatd reach "ready",
  # hits TimeoutStartSec=90s, and SIGTERMs seatd. Run seatd directly as a plain
  # service so there is no readiness handshake to time out.
  systemd.services.seatd.serviceConfig = {
    Type = lib.mkForce "simple";
    ExecStart = lib.mkForce "${lib.getExe' pkgs.seatd "seatd"} -u root -g seat -l info";
  };

  # ── Portal ──────────────────────────────────────────────────────────────────
  xdg.portal = {
    enable = true;
    xdgOpenUsePortal = false;
    extraPortals = [ pkgs.kdePackages.xdg-desktop-portal-kde ];
    # Hyprland ships its own hyprland-portals.conf (default=hyprland;gtk).
    # Override it here so FileChooser uses KDE's Dolphin-style dialog while
    # ScreenCast/Screenshot stay on xdg-desktop-portal-hyprland and secrets stay
    # on gnome-keyring.
    config = {
      common.default = [ "kde" ];
      hyprland = {
        default = [ "hyprland" "gtk" ];
        "org.freedesktop.impl.portal.FileChooser" = [ "kde" ];
        "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
      };
    };
  };

  # ── Audio ───────────────────────────────────────────────────────────────────
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    # Prevent WirePlumber from suspending ALSA output sinks after 5s of silence.
    # On nixpad (Lunar Lake SOF + SoundWire cs42l43/cs35l56), waking the DSP/amp
    # from suspend stalls playback start by ~750ms; paired with EasyEffects's
    # mid-stream clock handoff, Firefox's A/V sync lags heavily for the first
    # ~15s of YouTube playback whenever playback resumes after being idle.
    wireplumber.extraConfig."51-disable-alsa-suspension" = {
      "monitor.alsa.rules" = [
        {
          matches = [
            { "node.name" = "~alsa_output.*"; }
          ];
          actions = {
            update-props = {
              "session.suspend-timeout-seconds" = 0;
            };
          };
        }
      ];
    };
  };

  # ── Bluetooth ───────────────────────────────────────────────────────────────
  # The adapter was always present (hci0, unblocked in rfkill) but bluez was
  # never enabled, so nothing could see it. blueman is the GUI: DE-independent,
  # which matters here because niri is a bare compositor — bluedevil would need
  # plasmashell for its applet and systemsettings for its KCM, neither of which
  # we run. A2DP/HFP codecs (SBC-XQ, AAC, aptX, LDAC) come from the pipewire
  # build in nixpkgs already, so no extra codec packages are needed.
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    # Experimental exposes bluez's BatteryProvider1 D-Bus interface, which is
    # what makes headset/controller battery percentages show up in blueman.
    # It gates D-Bus interfaces, not driver behaviour — safe to leave on.
    settings.General.Experimental = true;
  };
  # Provides blueman-manager + the blueman-mechanism system service and its
  # polkit rules, so pairing/trusting works without sudo.
  services.blueman.enable = true;

  # ── Fonts ───────────────────────────────────────────────────────────────────
  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      nerd-fonts.jetbrains-mono
    ];
    fontconfig.defaultFonts = {
      monospace = [ "JetBrainsMono Nerd Font" ];
      sansSerif = [ "Noto Sans" ];
      serif     = [ "Noto Serif" ];
      emoji     = [ "Noto Color Emoji" ];
    };
  };

  # ── Dolphin dependencies ─────────────────────────────────────────────────────
  services.udisks2.enable = true;
  # KDE's application discovery also needs a menu when running under Hyprland.
  environment.etc."xdg/menus/applications.menu".source =
    "${pkgs.kdePackages.plasma-workspace}/etc/xdg/menus/plasma-applications.menu";

  # ── Containers / local dev services ─────────────────────────────────────────
  # Docker Engine for project docker-compose stacks (e.g. golfpicker's Postgres +
  # Redis via `pnpm db:up`). `vito` is in the `docker` group above so the CLI
  # works without sudo. The `docker-compose` package (Compose V2) drops its
  # cli-plugin into the profile so `docker compose ...` resolves.
  virtualisation.docker.enable = true;

  # Noctalia battery/peripheral status and power-profile controls.
  services.upower.enable = true;
  services.power-profiles-daemon.enable = true;
  xdg.sounds.enable = true;
  
  # tailscale
  services.tailscale.enable = true;

  # MTP access (Kindle etc.) for the logged-in user without root
  services.udev.packages = [ pkgs.libmtp.out ]; # .out holds lib/udev; default output is bin

  # ── System packages ─────────────────────────────────────────────────────────
  environment.systemPackages = with pkgs; [
    git
    python3
    wget
    curl
    efibootmgr
    iw
    ethtool      # NIC link/negotiation diagnostics (ethtool enp15s0)
    pciutils     # lspci — identify NICs/GPUs and their kernel drivers
    neovim
    cmatrix
    wl-clipboard
    brightnessctl
    nodejs
    corepack          # provides pnpm/yarn shims; golfpicker pins pnpm@11.9.0
    pnpm              # baseline pnpm on PATH (corepack fetches the pinned ver)
    docker-compose    # Compose V2 CLI plugin for `docker compose`
    rustup
    pkg-config
    wayland
    libxkbcommon
    gcc
    wayland-scanner
    libxkbcommon.dev
    wayland.dev
    swaytools
    swayidle
    cava
    unzip
    glib
    protontricks
    davinci-resolve
    spotify
    tailscale
    vscode
    chromium          # DEDICATED scraping browser (gearcaddie local backend) — not for browsing
    codex
    bubblewrap
    pince
    herdr             # terminal workspace manager for AI coding agents
    calibre           # ebook manager; sends books to the Kindle over USB/MTP
    sox
    antigravity-cli
    t3code
    faugus-launcher
  ];
  
  system.stateVersion = "25.11";
}
