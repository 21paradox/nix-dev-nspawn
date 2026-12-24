{
  description = "Isolated NixOS systemd-nspawn dev container with independent /nix on /mnt/nvme1";

  inputs = {
    # 默认复用宿主机 sysconf 相同的 nixpkgs 快照（离线、秒求值，且与宿主 store 路径一致）。
    # 如果后续希望容器独立升级 nixpkgs，可改为：
    # nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    # 或本地镜像地址。
    nixpkgs.url = "path:/nix/store/dcvzpp2i4swicbnvdcdy9b1f8za82h2c-nixos-25.05pre-git/nixos";
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    {
      nixosConfigurations.dev = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit inputs; };
        modules = [
          ./configuration.nix
        ];
      };
    };
}
