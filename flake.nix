{
  description = "Pentesting environment with namespaced VPN";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Pinned channel used only to pull a known-good `john` derivation,
    # working around a fixed-output hash mismatch in the rolling build on
    # the unstable channel.
    nixpkgs-john.url = "github:NixOS/nixpkgs/nixos-25.05";
  };

  outputs = { self, nixpkgs, nixpkgs-john }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; config.allowUnfree = true; };
      pkgs-john = import nixpkgs-john { inherit system; };
      vpn = import ./nix/vpn.nix { inherit pkgs; };
    in {
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          # --- VPN helpers ---
          vpn.vpn-up
          vpn.vpn-down
          vpn.vpn-shell
          vpn.vpn-run
          vpn.vpn-status

          # --- VPN client ---
          openvpn

          # --- Recon ---
          nmap masscan rustscan
          gobuster ffuf feroxbuster
          nikto whatweb wfuzz dnsrecon

          # --- Web ---
          burpsuite sqlmap zap

          # --- Exploitation ---
          metasploit exploitdb

          # --- Passwords ---
          pkgs-john.john
          hashcat thc-hydra medusa hashid

          # --- Network / sniffing ---
          wireshark tcpdump responder

          # --- AD / Windows ---
          # impacket is provided via the python3.withPackages env below.
          # crackmapexec was renamed to netexec upstream.
          netexec enum4linux smbmap

          # --- Reverse engineering ---
          ghidra radare2 binwalk

          # --- Misc ---
          netcat-gnu socat gdb

          # --- Browser ---
          chromium firefox

          # --- Python with pentest libs ---
          (python3.withPackages (ps: with ps; [
            requests pwntools impacket
          ]))
        ];

        shellHook = ''
          # Wordlist submodules (shallow). Exported for convenience.
          export SECLISTS="$PWD/wordlists/seclists"
          export FUZZDB="$PWD/wordlists/fuzzdb"
          export WORDLISTS="$PWD/wordlists"

          cat <<'ART'

          ::::    ::: ::::::::::: :::    ::: :::::::::  :::         ::::::::  ::::::::::: :::::::::::
          :+:+:   :+:     :+:     :+:    :+: :+:    :+: :+:        :+:    :+:     :+:         :+:
          :+:+:+  +:+     +:+      +:+  +:+  +:+    +:+ +:+        +:+    +:+     +:+         +:+
          +#+ +:+ +#+     +#+       +#++:+   +#++:++#+  +#+        +#+    +:+     +#+         +#+
          +#+  +#+#+#     +#+      +#+  +#+  +#+        +#+        +#+    +#+     +#+         +#+
          #+#   #+#+#     #+#     #+#    #+# #+#        #+#        #+#    #+#     #+#         #+#
          ###    #### ########### ###    ### ###        ########## ########### ###########    ###

                                        pentesting environment
          ART
          echo ""
          if [[ -n "''${VPN_CONFIG:-}" ]]; then
            echo "VPN_CONFIG detected: $VPN_CONFIG"
            echo "  -> sudo -E vpn-up    # use this config"
          else
            echo "Tip: VPN_CONFIG=/path/to/config.ovpn nix develop"
            echo "     or directly:  sudo vpn-up <config.ovpn>"
          fi
          echo ""
          echo "Workflow:"
          echo "  sudo vpn-up [config.ovpn]   # start namespace + OpenVPN"
          echo "  vpn-shell                   # shell inside namespace"
          echo "  vpn-run <cmd>               # run a single command"
          echo "  vpn-status                  # show status"
          echo "  sudo vpn-down               # tear down"
          echo ""
        '';
      };
    };
}
