# Machine-specific config for nixtop. Anything that should only exist on this
# machine goes here; shared config stays in configuration.nix / home/.
# The two package lists below are managed by nixman (hand edits are fine:
# keep one package attribute per line).
{ pkgs, ... }:
let
  gpuProfileScript = pkgs.writeShellScript "nixtop-gpu-profile" ''
    set -euo pipefail
    mode="''${1:-auto}"
    for dev in /sys/class/drm/card*/device; do
      [ -f "$dev/vendor" ] && [ -f "$dev/device" ] || continue
      read -r vendor < "$dev/vendor"
      read -r device < "$dev/device"
      # Target only the RX 9070 XT (Navi 48: 0x1002:0x7550), never the iGPU.
      if [ "$vendor" = "0x1002" ] && [ "$device" = "0x7550" ]; then
        if [ "$mode" = "game" ]; then
          # On RDNA4 (RX 9070 XT), profile 4 (VR) sets GFXCLK MinActiveFreq=600
          # and aggressive boosting without high-mode's MCLK cap bug.
          echo manual > "$dev/power_dpm_force_performance_level"
          echo 4 > "$dev/pp_power_profile_mode"
        else
          # Reset profile to 0 (BOOTUP_DEFAULT) before returning to auto to
          # avoid the RDNA4 sticky-profile idle wattage quirk.
          echo 0 > "$dev/pp_power_profile_mode"
          echo auto > "$dev/power_dpm_force_performance_level"
        fi
      fi
    done
  '';
in
{
  imports = [
    ./hardware-configuration.nix
    ../../nix/input-low-jitter.nix
  ];

  networking.hostName = "nixtop";

  # Load kernel ntsync driver for Wine/Proton thread sync (auto-detected by
  # proton-cachyos when /dev/ntsync exists) and disable x86 split-lock stalls.
  boot.kernelModules = [ "ntsync" ];
  boot.kernel.sysctl."kernel.split_lock_mitigate" = 0;

  # System packages for nixtop only.
  environment.systemPackages = with pkgs; [
    proton-vpn
    radicle-node
  ];

  # Allow Proton VPN to use OpenVPN in addition to NetworkManager's built-in WireGuard.
  networking.networkmanager.plugins = [ pkgs.networkmanager-openvpn ];

  # Home-manager packages for vito on nixtop only.
  home-manager.users.vito.home.packages = with pkgs; [
  ];

  # GameMode: prevent RX 9070 XT from aggressively downclocking mid-game in
  # light DX11 titles (e.g. Rocket League), then cleanly revert to auto on exit.
  programs.gamemode = {
    enable = true;
    settings = {
      general = {
        renice = 10;
        inhibit_screensaver = 1;
      };
      custom = {
        start = "${gpuProfileScript} game";
        end = "${gpuProfileScript} auto";
      };
    };
  };

  users.users.vito.extraGroups = [ "gamemode" ];

  # Grant video group write access to the RX 9070 XT DPM/profile sysfs controls
  # so gamemoded's user-level hooks work reliably across card0/card1 reboots,
  # and expose /dev/ntsync to Proton (including inside Steam pressure-vessel).
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="drm", KERNEL=="card[0-9]*", ATTRS{vendor}=="0x1002", ATTRS{device}=="0x7550", RUN+="${pkgs.coreutils}/bin/chgrp video /sys$devpath/device/power_dpm_force_performance_level /sys$devpath/device/pp_power_profile_mode", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys$devpath/device/power_dpm_force_performance_level /sys$devpath/device/pp_power_profile_mode"
    KERNEL=="ntsync", MODE="0666"
  '';

  systemd.tmpfiles.rules = [
    "z /sys/class/drm/card*/device/power_dpm_force_performance_level 0664 root video -"
    "z /sys/class/drm/card*/device/pp_power_profile_mode 0664 root video -"
  ];

  # Remote desktop host for Moonlight (connect from iPhone/laptop over Tailscale or LAN).
  # Leave `settings` unset here so the web UI (https://localhost:47990) stays editable;
  # Niri + RX 9070 XT defaults live in ~/.config/sunshine/sunshine.conf.
  services.sunshine = {
    enable = true;
    autoStart = true;
    capSysAdmin = true;
    openFirewall = true;
  };

  # Shell aliases for nixtop only.
  home-manager.users.vito.programs.bash.shellAliases = {
    uqwen = "curl -fsS -X POST http://127.0.0.1:8080/admin/models/qwen4-35b-a3b-heretic-v2/unload && echo";
  };
}
