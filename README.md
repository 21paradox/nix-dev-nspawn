# nix-dev-nspawn

使用原生 `systemd-nspawn` 运行一个独立的 NixOS 开发容器，让宿主机 `sysconf` 与日常项目开发彻底拆分为两套 `/nix` 环境：

- **宿主机 (`sysconf`)**：继续使用 `/nix`
- **开发容器 (`nix-dev`)**：容器内 `/nix` 直接 bind mount 到宿主机的 `/mnt/nvme1/nix/nix`
- **无 `nobody:nogroup (65534)`**：设置 `PrivateUsers=no`，容器内 `swz (uid=1000)` 与宿主机完全一致
- **直接 `nix develop .`**：容器内运行独立 `nix-daemon`（已设置 `nix.settings.sandbox = false`），无需 `--store`
- **共享工作区与家目录**：将宿主机的 `/mnt/nvme1/swz` 同时 bind mount 到容器内的 `/mnt/nvme1/swz` 和 `/home/swz`
- **共享宿主机网络**：`[Network] Private=no` 与 `VirtualEthernet=no`，容器里启动的本地服务可直接在宿主机 `localhost` 访问（容器内已关闭 firewall、`systemd-resolved` 与 `openresolv`，避免干扰宿主机）

## 目录结构

```text
.
├── flake.nix                  # 容器 NixOS flake（输出 nixosConfigurations.dev）
├── configuration.nix          # 容器配置（boot.isContainer, sandbox=false, swz uid=1000 等）
├── nspawn/
│   └── dev.nspawn.template    # systemd-nspawn 挂载与运行配置模板
└── scripts/
    ├── init.sh                # 一次性初始化容器 rootfs、/nix 权限与 nspawn 配置
    ├── apply-nspawn.sh        # 将 dev.nspawn.template 同步到 /etc/systemd/nspawn/ 并重启容器
    ├── enter.sh               # 自动启动并进入容器（保留位于 /mnt/nvme1/swz 下的当前路径）
    └── rebuild.sh             # 在容器内或宿主机触发 nixos-rebuild switch
```

## 关于默认 `HOST_NIX_DIR=/mnt/nvme1/nix/nix`

检测到宿主机已有 `/mnt/nvme1/nix/nix/store`（此前通过 `--store /mnt/nvme1/nix` 产生的大量缓存）和 `/mnt/nvme1/nix/nix/var/nix/db/db.sqlite`，而 `/mnt/nvme1/nix/var/nix/db` 为空。因此 `scripts/init.sh` 默认将 **`/mnt/nvme1/nix/nix`** 挂载为容器内的 `/nix`。

> **注意**：`init.sh` 会将该目录下的 `store` 改为 `0:30000 (1775)`、`var/nix` 改为 `0:0`，以供容器内的 `nix-daemon` 管理。之后宿主机普通用户将不能再直接执行 `nix --store /mnt/nvme1/nix`。
>
> 如果希望保留原有 `/mnt/nvme1/nix/nix` 属主不变、从零创建一个全新的独立 store，初始化时覆盖 `HOST_NIX_DIR` 即可：
> ```bash
> HOST_NIX_DIR=/mnt/nvme1/dev-nix sudo -E ./scripts/init.sh
> ```

## 初始化（一次性）

```bash
cd /mnt/nvme1/swz/git/nix-dev-nspawn
sudo ./scripts/init.sh
```

`init.sh` 会完成以下操作：
1. 校验容器未运行，并提示/修正 `HOST_NIX_DIR` 的属主权限；
2. 临时 bind mount `HOST_NIX_DIR` 到 `/mnt/nvme1/machines/nix-dev/nix`；
3. 执行 `nixos-install --flake .#dev --no-root-passwd --no-channel-copy`（通过自定义 `installBootLoader` 生成 `/sbin/init` 和 `/etc/os-release`）；
4. 把宿主机当前 `nixpkgs` 快照拷贝进容器 store 并建立 GC root，确保容器内 `nixos-rebuild` 可离线执行；
5. 建立 `/var/lib/machines/nix-dev` 软链并生成 `/etc/systemd/nspawn/nix-dev.nspawn`。

## 日常使用

```bash
# 启动并进入容器（若在 /mnt/nvme1/swz/<path> 下执行，会自动进入相同目录）
/mnt/nvme1/swz/git/nix-dev-nspawn/scripts/enter.sh

# 在容器内直接开发，无需 --store
nix develop .

# 也可以直接传递命令执行
./scripts/enter.sh nix develop . --command echo ok
```

## 维护

- **更新容器配置**（修改 `configuration.nix` 或 `flake.nix` 后）：
  ```bash
  ./scripts/rebuild.sh
  ```
- **更新挂载配置**（修改 `nspawn/dev.nspawn.template` 后）：
  ```bash
  sudo ./scripts/apply-nspawn.sh
  ```
- **清理容器内 `/nix` 垃圾**（进入容器后执行，完全不影响宿主机 `/nix`）：
  ```bash
  sudo nix-collect-garbage -d
  ```
- **启停与开机自启**（在宿主机执行）：
  ```bash
  sudo machinectl start nix-dev
  sudo machinectl stop nix-dev
  sudo systemctl enable systemd-nspawn@nix-dev
  ```

## 可选定制

- **挂载宿主机 Git / SSH 配置**：编辑 `nspawn/dev.nspawn.template`（或已生成的 `/etc/systemd/nspawn/nix-dev.nspawn`），取消以下两行注释并重启容器：
  ```ini
  BindReadOnly=/home/swz/.gitconfig:/home/swz/.gitconfig
  BindReadOnly=/home/swz/.ssh:/home/swz/.ssh
  ```
- **独立升级容器 `nixpkgs`**：将 `flake.nix` 中的 `inputs.nixpkgs.url` 改为 `github:NixOS/nixpkgs/nixos-25.05`（或你的本地镜像），然后执行 `nix flake update` 与 `./scripts/rebuild.sh`。
