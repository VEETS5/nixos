# WireGuard VPN to serchadver.
#
# Split-tunnel: only 10.8.0.0/24 is routed over the tunnel (AllowedIPs from
# laptop.conf), so normal internet traffic is unaffected.
#
# Laptop-only (nixpad): the 10.8.0.6 address is specific to this peer.
#
# The private key is NOT inlined here (this repo is git-tracked and the Nix
# store is world-readable). It lives at /etc/wireguard/laptop.key (root, 0600)
# and is referenced via privateKeyFile.
{ config, lib, pkgs, ... }:

let
  isLaptop = config.networking.hostName == "nixpad";
in
{
  networking.wg-quick.interfaces = lib.mkIf isLaptop {
    wg0 = {
      address = [ "10.8.0.6/24" ];
      privateKeyFile = "/etc/wireguard/laptop.key";

      peers = [
        {
          publicKey = "W+oigUzL1SBu6Q7AzKHRWFYpopjAkbbzXx1Ka7jfgFk=";
          endpoint = "serchadver.duckdns.org:51820";
          allowedIPs = [ "10.8.0.0/24" ];
          persistentKeepalive = 25;
        }
      ];
    };
  };

  # During `nixos-rebuild switch` (and early boot), NetworkManager/iwd/resolvconf
  # may still be coming back up when wg-quick starts, causing an immediate DNS
  # lookup failure on the DuckDNS endpoint. Wait briefly for DNS resolution
  # before invoking wg-quick (which is Type=oneshot and can't use Restart=).
  systemd.services.wg-quick-wg0 = lib.mkIf isLaptop {
    after = [ "NetworkManager-wait-online.service" "resolvconf.service" ];
    preStart = ''
      for _ in $(seq 1 20); do
        if ${pkgs.glibc.bin}/bin/getent hosts serchadver.duckdns.org >/dev/null 2>&1; then
          exit 0
        fi
        sleep 1
      done
    '';
  };

  # wg / wg-quick CLI tools.
  environment.systemPackages = lib.mkIf isLaptop [ pkgs.wireguard-tools ];
}
