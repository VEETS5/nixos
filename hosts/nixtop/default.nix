# Machine-specific config for nixtop. Anything that should only exist on this
# machine goes here; shared config stays in configuration.nix / home/.
# The two package lists below are managed by nixman (hand edits are fine:
# keep one package attribute per line).
{ pkgs, ... }:
{
  imports = [ ./hardware-configuration.nix ];

  networking.hostName = "nixtop";

  # System packages for nixtop only.
  environment.systemPackages = with pkgs; [
  ];

  # Home-manager packages for vito on nixtop only.
  home-manager.users.vito.home.packages = with pkgs; [
  ];

  # Shell aliases for nixtop only.
  home-manager.users.vito.programs.bash.shellAliases = {
    uqwen = "curl -fsS -X POST http://127.0.0.1:8080/admin/models/qwen4-35b-a3b-heretic-v2/unload && echo";
  };
}
