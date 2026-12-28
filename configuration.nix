{
  config,
  pkgs,
  lib,
  inputs,
  pkgsVNC,
  ...
}:
let
  fontDirs = lib.concatStringsSep "," [
    "${pkgs.noto-fonts-cjk-sans}/share/fonts"
    "${pkgs.noto-fonts-cjk-serif}/share/fonts"
    "${pkgs.noto-fonts-emoji}/share/fonts"
    "/run/current-system/sw/share/X11/fonts"
  ];
  vncDisplay = ":1";
  vncPort = 5901;
  novncPort = 6081;
in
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
  networking.proxy.noProxy = "127.0.0.1,localhost,::1,internal.domain,192.168.0.0/16";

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
      "local?root=/mnt/nvme1/host-nix&read-only=true&trusted=1&priority=2"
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
    linger = true;
    uid = 1000;
    group = "users";
    extraGroups = [
      "wheel"
      "kvm"
      "video"
      "render"
    ];
    shell = pkgs.bashInteractive;
  };
  security.sudo.wheelNeedsPassword = false;

  # 玲珑（Linyaps）
  services.linyaps.enable = true;

  # 字体（供 XTerm Wide 的 DejaVu Sans Mono 及中文界面使用）
  fonts.packages = with pkgs; [
    dejavu_fonts
    noto-fonts-cjk-sans
    noto-fonts-cjk-serif
    noto-fonts-emoji
  ];

  # systemd-nspawn 默认将 /sys 挂为只读，并在 /proc/* 下叠加遮蔽挂载，会导致 ll-box 在
  # 非特权 user namespace 中 remount /sys 和挂载新 proc 时触发 EPERM / mount_too_revealing()。
  # 在容器启动时准备 /sys rw 并卸载 /proc/* 遮蔽挂载，使 ll-builder / ll-cli run 正常工作。
  systemd.services.linyaps-nested-ns-prep = {
    description = "Prepare /sys and /proc mounts for nested unprivileged userns (ll-box / Linyaps)";
    wantedBy = [ "multi-user.target" ];
    before = [ "org.deepin.linglong.PackageManager.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.util-linux}/bin/mount -o remount,rw,nosuid,nodev,noexec,relatime /sys || true
      for _ in 1 2 3; do
        targets="$(
          ${pkgs.gawk}/bin/awk '$5 ~ /^\/proc\// { print length($5), $5 }' /proc/self/mountinfo \
            | ${pkgs.coreutils}/bin/sort -rn \
            | ${pkgs.coreutils}/bin/cut -d' ' -f2- \
            | ${pkgs.coreutils}/bin/uniq
        )"
        [ -z "$targets" ] && break
        for t in $targets; do
          ${pkgs.util-linux}/bin/umount "$t" 2>/dev/null \
            || ${pkgs.util-linux}/bin/umount -l "$t" 2>/dev/null \
            || true
        done
      done
    '';
  };

  # 容器独立 GUI 桌面（显式指定 DISPLAY 与端口，避免三处服务不一致）
  systemd.services.vncserver = {
    enable = true;
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = "swz";
      Restart = "on-failure";
      RestartSec = 5;
    };
    script = ''
      if [ -f /home/swz/.vnc/passwd ]; then
        exec ${pkgsVNC.tigervnc}/bin/Xvnc ${vncDisplay} -rfbport ${toString vncPort} -geometry 1720x1050 -depth 24 -localhost no -rfbauth /home/swz/.vnc/passwd -fp "${fontDirs}" -SendCutText=1 -AcceptCutText=1 -AcceptPointerEvents=1 -AlwaysShared=1
      else
        exec ${pkgsVNC.tigervnc}/bin/Xvnc ${vncDisplay} -rfbport ${toString vncPort} -geometry 1720x1050 -depth 24 -localhost yes -SecurityTypes None -fp "${fontDirs}" -SendCutText=1 -AcceptCutText=1 -AcceptPointerEvents=1 -AlwaysShared=1
      fi
    '';
  };

  systemd.services.novnc = {
    enable = true;
    after = [
      "network.target"
      "vncserver.service"
    ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = "swz";
      Restart = "on-failure";
      RestartSec = 5;
    };
    script = ''
      if [ -f /home/swz/.vnc/passwd ]; then
        LISTEN="0.0.0.0:${toString novncPort}"
      else
        LISTEN="127.0.0.1:${toString novncPort}"
      fi
      exec /mnt/nvme1/swz/git/websockify-other/golang/websockify -l "$LISTEN" -t 127.0.0.1:${toString vncPort} -web /mnt/nvme1/swz/git/noVNC
    '';
  };

  systemd.services.icewmsession = {
    enable = true;
    after = [ "vncserver.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = "swz";
      Restart = "on-failure";
      RestartSec = 5;
      Environment = [
        "DISPLAY=${vncDisplay}"
        "HOME=/mnt/nvme1/swz/guiapp"
      ];
    };
    script = ''
      export XDG_RUNTIME_DIR="/run/user/$(${pkgs.coreutils}/bin/id -u swz)"
      source /etc/profile
      source "$HOME/.profile" 2>/dev/null || true
      until ${pkgs.xorg.xset}/bin/xset -q >/dev/null 2>&1; do
        echo "Waiting for X server ${vncDisplay}..."
        sleep 1
      done
      exec ${pkgs.icewm}/bin/icewm-session
    '';
  };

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
    android-tools
    icewm
    xterm
    alacritty
    pkgsVNC.tigervnc
    xorg.xset
    xorg.xdpyinfo
    xorg.xwininfo
  ];
}
