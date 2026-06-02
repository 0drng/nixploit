{ pkgs }:
let
  nsName    = "vpnns";
  vethHost  = "veth-vpn-h";
  vethNs    = "veth-vpn-n";
  hostIP    = "10.200.200.1";
  nsIP      = "10.200.200.2";
  subnet    = "10.200.200.0/24";

  requireNs = ''
    if ! ip netns list | grep -q "^${nsName}"; then
      echo "Namespace ${nsName} does not exist."
      echo "Run first: sudo vpn-up <config.ovpn>"
      exit 1
    fi
  '';

  vpn-down = pkgs.writeShellApplication {
    name = "vpn-down";
    runtimeInputs = with pkgs; [ iproute2 iptables coreutils procps ];
    text = ''
      set -uo pipefail

      if [[ $EUID -ne 0 ]]; then
        echo "Must be run as root: sudo vpn-down"
        exit 1
      fi

      echo "[*] Stopping OpenVPN"
      if [[ -f /run/vpnns/openvpn.pid ]]; then
        kill "$(cat /run/vpnns/openvpn.pid)" 2>/dev/null || true
      fi

      echo "[*] Removing iptables rules"
      iptables -t nat -D POSTROUTING -s ${subnet} -j MASQUERADE 2>/dev/null || true
      iptables -D FORWARD -i ${vethHost} -j ACCEPT 2>/dev/null || true
      iptables -D FORWARD -o ${vethHost} -j ACCEPT 2>/dev/null || true

      echo "[*] Removing namespace and veth"
      ip link delete ${vethHost} 2>/dev/null || true
      ip netns delete ${nsName} 2>/dev/null || true

      rm -rf /etc/netns/${nsName}
      rm -rf /run/vpnns

      echo "[OK] Cleaned up"
    '';
  };

  vpn-up = pkgs.writeShellApplication {
    name = "vpn-up";
    runtimeInputs = with pkgs; [ iproute2 openvpn iptables coreutils vpn-down ];
    text = ''
      set -euo pipefail

      if [[ $EUID -ne 0 ]]; then
        echo "Must be run as root: sudo vpn-up [config.ovpn]"
        exit 1
      fi

      # Argument > $VPN_CONFIG > error
      OVPN_CONFIG="''${1:-''${VPN_CONFIG:-}}"
      if [[ -z "$OVPN_CONFIG" ]]; then
        echo "No OpenVPN config provided."
        echo ""
        echo "Options:"
        echo "  sudo vpn-up /path/to/config.ovpn"
        echo "  VPN_CONFIG=/path/to/config.ovpn sudo -E vpn-up"
        exit 1
      fi
      if [[ ! -f "$OVPN_CONFIG" ]]; then
        echo "File not found: $OVPN_CONFIG"
        exit 1
      fi
      OVPN_CONFIG="$(readlink -f "$OVPN_CONFIG")"
      echo "[*] Using config: $OVPN_CONFIG"

      # If already active: clean up first
      if ip netns list | grep -q "^${nsName}"; then
        echo "[*] Namespace ${nsName} already exists - cleaning up..."
        vpn-down || true
      fi

      echo "[*] Creating namespace ${nsName}"
      ip netns add ${nsName}
      ip -n ${nsName} link set lo up

      echo "[*] Creating veth pair"
      ip link add ${vethHost} type veth peer name ${vethNs}
      ip link set ${vethNs} netns ${nsName}

      ip addr add ${hostIP}/24 dev ${vethHost}
      ip link set ${vethHost} up
      ip -n ${nsName} addr add ${nsIP}/24 dev ${vethNs}
      ip -n ${nsName} link set ${vethNs} up
      ip -n ${nsName} route add default via ${hostIP}

      echo "[*] Enabling IP forwarding and NAT"
      echo 1 > /proc/sys/net/ipv4/ip_forward
      iptables -t nat -A POSTROUTING -s ${subnet} -j MASQUERADE
      iptables -A FORWARD -i ${vethHost} -j ACCEPT
      iptables -A FORWARD -o ${vethHost} -j ACCEPT

      # DNS for the namespace
      mkdir -p /etc/netns/${nsName}
      {
        echo "nameserver 1.1.1.1"
        echo "nameserver 8.8.8.8"
      } > /etc/netns/${nsName}/resolv.conf

      echo "[*] Starting OpenVPN inside namespace"
      mkdir -p /run/vpnns
      ip netns exec ${nsName} openvpn \
        --config "$OVPN_CONFIG" \
        --daemon \
        --writepid /run/vpnns/openvpn.pid \
        --log /run/vpnns/openvpn.log

      echo "[*] Waiting for VPN connection (max 30s)..."
      for _ in $(seq 1 30); do
        if ip netns exec ${nsName} ip link show tun0 &>/dev/null; then
          echo "[+] tun0 is up"
          break
        fi
        sleep 1
      done

      # Record which config is active (for vpn-status)
      echo "$OVPN_CONFIG" > /run/vpnns/active-config

      echo ""
      echo "[OK] VPN active in namespace '${nsName}'"
      echo ""
      echo "    vpn-shell                  # shell inside the namespace"
      echo "    vpn-run <cmd>              # run a single command"
      echo "    vpn-status                 # show status"
      echo "    sudo vpn-down              # tear down"
      echo ""
      echo "    Log: /run/vpnns/openvpn.log"
    '';
  };

  vpn-shell = pkgs.writeShellApplication {
    name = "vpn-shell";
    runtimeInputs = with pkgs; [ iproute2 util-linux coreutils glibc.bin ];
    text = ''
      set -euo pipefail
      ${requireNs}

      REAL_USER="''${SUDO_USER:-$USER}"
      REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"

      TMPRC="$(mktemp -t vpn-shell-rc.XXXXXX)"
      chown "$REAL_USER" "$TMPRC" 2>/dev/null || true
      {
        if [[ -f "$REAL_HOME/.bashrc" ]]; then
          echo "source \"$REAL_HOME/.bashrc\""
        fi
        # Quoted heredoc: body is written verbatim, expanded later
        # by the inner bash when it sources this rcfile.
        cat <<'RCEOF'
      export PS1="(vpn) ''${PS1:-\u@\h:\w\$ }"
      RCEOF
        echo "rm -f \"$TMPRC\""
      } > "$TMPRC"

      exec sudo ip netns exec ${nsName} \
        sudo -u "$REAL_USER" \
        bash --rcfile "$TMPRC"
    '';
  };

  vpn-run = pkgs.writeShellApplication {
    name = "vpn-run";
    runtimeInputs = with pkgs; [ iproute2 ];
    text = ''
      set -euo pipefail
      ${requireNs}
      REAL_USER="''${SUDO_USER:-$USER}"
      exec sudo ip netns exec ${nsName} \
        sudo -E -u "$REAL_USER" "$@"
    '';
  };

  vpn-status = pkgs.writeShellApplication {
    name = "vpn-status";
    runtimeInputs = with pkgs; [ iproute2 coreutils ];
    text = ''
      if ip netns list | grep -q "^${nsName}"; then
        echo "[OK] Namespace '${nsName}' active"
        if [[ -f /run/vpnns/active-config ]]; then
          echo "    Config: $(cat /run/vpnns/active-config)"
        fi
        echo ""
        echo "Interfaces in namespace:"
        sudo ip netns exec ${nsName} ip -br addr
        echo ""
        if sudo ip netns exec ${nsName} ip link show tun0 &>/dev/null; then
          echo "[OK] VPN tun0 is up"
          sudo ip netns exec ${nsName} ip -br addr show tun0
        else
          echo "[FAIL] tun0 not present - VPN not connected?"
          echo "    Log: /run/vpnns/openvpn.log"
        fi
      else
        echo "[FAIL] Namespace '${nsName}' not active"
      fi
    '';
  };
in {
  inherit vpn-up vpn-down vpn-shell vpn-run vpn-status;
}
