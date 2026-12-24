{
  config,
  pkgs,
  lib,
  inputs,
  ...
}:

{
  boot.isContainer = true;
  system.stateVersion = "25.05";

  # 网络：容器与宿主机共享网络命名空间（nspawn [Network] Private=no）
  # 严禁启用防火墙和 resolved，以免覆盖宿主机防火墙规则或 DNS。
  networking.hostName = "nix-dev";
  networking.firewall.enable = false;
  networking.useDHCP = false;
  networking.useHostResolvConf = true;
  services.resolved.enable = false;
  # /etc/resolv.conf 由 nspawn ResolvConf=bind-host 只读挂载自宿主机，禁用 openresolv 避免写入报错。
  networking.resolvconf.enable = false;

  time.timeZone = "Asia/Shanghai";
  i18n.defaultLocale = "C.UTF-8";

  # systemd-nspawn --boot 需要 /sbin/init 和 /etc/os-release。
  # 在 nixos-install 时由自定义 installBootLoader 生成，并在后续容器内 nixos-rebuild switch 时同步更新。
  system.build.installBootLoader = lib.mkForce (
    pkgs.writeScript "install-nspawn-sbin-init.sh" ''
      #!${pkgs.runtimeShell}
      set -eu
      ${pkgs.coreutils}/bin/mkdir -p /sbin /etc
      ${pkgs.coreutils}/bin/ln -sfn "$1/init" /sbin/init
      if [ ! -e /etc/os-release ] && [ -e "$1/etc/os-release" ]; then
        ${pkgs.coreutils}/bin/ln -sfn "$1/etc/os-release" /etc/os-release
      fi
      # systemd-nspawn validates os-release BEFORE applying [Files] Bind=...:/nix,
      # so /etc/os-release -> /etc/static/os-release -> /nix/store/... is dangling.
      # Keep a regular file copy at /usr/lib/os-release.
      ${pkgs.coreutils}/bin/install -Dm0644 "${config.environment.etc."os-release".source}" /usr/lib/os-release
    ''
  );

  system.activationScripts.installInitScript = ''
    ${pkgs.coreutils}/bin/mkdir -p /sbin
    ${pkgs.coreutils}/bin/ln -sfn "$systemConfig/init" /sbin/init
    ${pkgs.coreutils}/bin/install -Dm0644 "${config.environment.etc."os-release".source}" /usr/lib/os-release
  '';

  # 独立 Nix 守护进程（操作容器内 /nix，即宿主机的 /mnt/nvme1/dev-nix）
  nix.enable = true;
  nix.registry.nixpkgs.flake = inputs.nixpkgs;
  nix.nixPath = [ "nixpkgs=${inputs.nixpkgs}" ];
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
      "read-only-local-store"
    ];
    sandbox = false;
    auto-optimise-store = false;
    trusted-users = [
      "root"
      "swz"
    ];
    allowed-users = [ "*" ];
    substituters = [
      "local?root=/mnt/nvme1/nix&read-only=true&trusted=1&priority=1"
      "https://mirrors.ustc.edu.cn/nix-channels/store"
      "https://cache.nixos.org/"
    ];
    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
    ];
  };

  # 与宿主机保持一致的 UID/GID，避免共享 bind mount 出现属主错位或 nobody:nogroup。
  users.users.swz = {
    isNormalUser = true;
    uid = 1000;
    group = "users";
    extraGroups = [ "wheel" ];
    shell = pkgs.bashInteractive;
  };
  security.sudo.wheelNeedsPassword = false;

  # 允许 root（如 sudo nixos-rebuild）直接访问 swz 属主的 git 仓库
  programs.git = {
    enable = true;
    config.safe.directory = "*";
  };

  # 精简的基础开发工具集
  environment.systemPackages = with pkgs; [
    vim
    curl
    wget
    ripgrep
    fd
    tmux
    htop
    jq
    cacert
    openssh
    gnutar
    gzip
    unzip
    xz
    which
    file
    procps
    iproute2
  ];
}
