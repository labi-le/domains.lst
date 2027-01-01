{ pkgs ? import <nixpkgs> { } }:

pkgs.mkShellNoCC {
  packages = with pkgs; [
    yq-go
    openssh
    curl
    jq
    gzip
    upx
    xz
  ];

  shellHook = ''
    murmur_config_default="murmur/config.yaml"
    murmur_home_default="''${MURMUR_HOME:-/tmp/murmur-work}"

    murmur-yaml-check() {
      local config="''${1:-$murmur_config_default}"
      yq '.' "$config" >/dev/null
    }

    murmur-validate() {
      local config="''${1:-$murmur_config_default}"
      local home_dir="''${2:-$murmur_home_default}"
      mkdir -p "$home_dir/rules" "$home_dir/providers"
      # murmur checks its own config: -t validates, -d is the workdir.
      murmur -t -d "$home_dir" -f "$config"
    }

    murmur-config-has-real-keys() {
      local config="''${1:-$murmur_config_default}"
      ! grep -q '<warp-private-key>' "$config" && ! grep -q '<warp-public-key>' "$config"
    }

    murmur-deploy-config() {
      local target="''${1:-router:/etc/murmur/config.yaml}"
      if ! murmur-config-has-real-keys "$murmur_config_default"; then
        echo "refusing to deploy $murmur_config_default: WARP MASQUE keys are placeholders" >&2
        return 1
      fi
      murmur-yaml-check "$murmur_config_default" && \
        scp "$murmur_config_default" "$target"
    }

    # Downloads the release binary for the router.
    murmur-fetch-router() {
      local arch="''${1:-''${MURMUR_ROUTER_ARCH:-linux-arm64}}"
      local tmpdir="''${2:-''${TMPDIR:-/tmp}}"

      mkdir -p "$tmpdir"
      bash ./fetch-murmur.sh "$arch" "$tmpdir"
    }

    # Syncs the repository files to the router and restarts the proxy.
    murmur-deploy() {
      local host="''${1:-router}"
      if ! murmur-config-has-real-keys murmur/config.yaml; then
        echo "refusing to deploy: murmur/config.yaml still has WARP MASQUE key placeholders" >&2
        return 1
      fi
      scp murmur/init.d "$host":/etc/init.d/murmur
      scp murmur/config "$host":/etc/config/murmur
      scp murmur/config.yaml "$host":/etc/murmur/config.yaml
      scp pbr "$host":/etc/init.d/pbr
      scp proxy-ctl.sh "$host":/root/proxy-ctl.sh
      ssh "$host" 'chmod +x /etc/init.d/murmur /etc/init.d/pbr /root/proxy-ctl.sh'
    }

    echo "murmur dev shell"
    echo "  murmur-yaml-check [config]"
    echo "  murmur-validate [config] [home-dir]"
    echo "  murmur-deploy-config [router:/etc/murmur/config.yaml]"
    echo "  murmur-fetch-router [linux-arm64] [tmpdir]"
    echo "  murmur-deploy [router]"
  '';
}
