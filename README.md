# OpenSSH 上游包同步

跟踪 [boypt/openssh-deb](https://github.com/boypt/openssh-deb) 的 release，把上游的 `.tar.gz` 包重新打包成带本仓库 `universal-install.sh` 的 `.tgz`，发布到本仓库的 GitHub Release。amd64/arm64、Ubuntu/Debian 都处理。

## 目录结构

```
.
├── .github/workflows/sync-upstream.yml   # GitHub Actions 工作流
├── scripts/sync-upstream.sh              # 实际执行同步的脚本
├── universal-install.sh                  # 通用安装脚本（单一维护点）
├── .gitattributes                        # 强制 LF 行尾
├── .gitignore                            # 忽略构建产物
└── README.md
```

## 工作流

- 每天 UTC 02:00（北京时间 10:00）检查上游 latest release。
- 也可在 Actions 里手动运行 `Sync upstream OpenSSH packages`。

手动参数：

| 参数 | 说明 | 默认 |
|---|---|---|
| `upstream_tag` | 上游 release tag，留空表示 latest | 空 |
| `asset_pattern` | 要处理的 asset 通配符 | `openssh-v*-*.tar.gz` |
| `force` | 本仓库已有同 tag release 时也重新构建并覆盖 | `false` |

## 输出资产

每个上游 `.tar.gz` 生成一个同名 `.tgz`：

```
<upstream-asset-name>.tgz
```

例如 `openssh-v<version>-<codename>-<arch>.tar.gz` 对应 `openssh-v<version>-<codename>-<arch>.tgz`。具体版本、codename 和架构以最新 Release 为准：

https://github.com/tttrove/openssh-deb-repack/releases/latest

Release 附带 `SHA256SUMS`。每个 tgz 包含上游的全部 deb 和本仓库最新的 `universal-install.sh`（重命名为 `install.sh`）。

`universal-install.sh` 与 `openssh-rpms-repack` 共用同一份实现：自动按目录内的包文件识别 DEB/RPM 包集，包管理器相关逻辑分流，配置校正与重启验收逻辑保持一致。本仓库只发布 Ubuntu deb 包集（amd64 / arm64）。

Ubuntu `bionic` / `focal` / `jammy` / `noble` 解压后执行 `bash install.sh`。Debian 包只做打包存档，脚本的 DEB 分支只识别 Ubuntu，且会因 OS 检查退出。

## 脚本修改的 SSH 配置

安装前脚本先备份 `/etc/ssh/sshd_config` 与 `/etc/pam.d/sshd` 为 `*.before`。安装完成后恢复升级前的 `sshd_config`，再做以下校正（与 RPM 仓库统一）：

| 配置 | 作用 |
|---|---|
| `PermitRootLogin yes` | 避免新版本默认 `prohibit-password` 导致 root 无法登录，保证远程运维通道 |
| `UsePAM yes` | 保持 PAM 账户与会话管理 |
| `HostKeyAlgorithms +ssh-rsa` | 在默认算法上附加 `ssh-rsa`，兼容旧客户端；`+` 表示附加，不替换默认算法 |

三项强制策略会先删除旧活动行，再统一插入到第一个 `Match` 之前，保证属于全局配置。

同时：

- 删除旧的 `KexAlgorithms`、`HostKeyAlgorithms` 行，避免旧算法清单覆盖新版默认值。
- 删除所有生效的 `GSSAPI*` 配置行（如 `GSSAPIAuthentication`、`GSSAPICleanupCredentials`、`GSSAPIKexAlgorithms`）。Debian 10.4+ 的 OpenSSH 主包已移除 GSS-API 支持（拆分到独立的 `openssh-client-gssapi` / `openssh-server-gssapi` 包），本包集不含这些模块，保留这些配置会在 `sshd -t` 和安装阶段产生 `Unsupported option GSSAPIAuthentication` 告警。若生产环境确实依赖 GSSAPI 登录，需要另行安装带 GSSAPI 的包、自行编译启用 `--with-gssapi`，或改用 PAM（sssd / pam_krb5）方案。
- 确保 `sshd_config` 包含 `/etc/ssh/sshd_config.d/*.conf`，并重建 `99-openssh-repack-defaults.conf`，只补充旧配置中缺失的 `PermitRootLogin` / `PasswordAuthentication` / `UsePAM`，不覆盖用户显式配置。
- 清理 OpenSSH 10 已移除的旧指令（如 `Protocol` 等）；`sshd -t` 遇到 `Bad configuration option` 或 `Unsupported option` 时自动定位并删除对应指令后重试，同时清理 `ssh_config` 中客户端旧指令。
- 安装 deb 前先清理旧 `sshd_config` 中不被新版识别的指令，避免 dpkg postinst 阶段再次出现 `Unsupported option GSSAPIAuthentication` 告警；原始配置始终保存在 `/etc/ssh/sshd_config.before`。
- 修复旧 10.6p1 `sshd-keygen.service` 的相对路径问题；`sshd -t` 通过后才重启服务；支持 systemd，以及无 systemd 的容器/chroot 环境直接启动 `sshd` 验收。
- DEB 分支还处理 `apt-mark hold` 状态、旧 dpkg 不支持 `--no-rename` 时的 deb 修补（xz 重打包），并且只从本地安装 deb，不访问网络。

这些是运维兜底策略，不是密码、密钥或账号凭据；脚本里没有主机地址、用户名或密码。建议先在测试机验证。

> 本项目不是 boypt/openssh-deb 的官方项目，只是基于其 release 重新打包。

## 首次使用

1. 创建 GitHub 仓库，推上去：

   ```bash
   git init
   git add .
   git commit -m "Add OpenSSH upstream sync workflow"
   git branch -M main
   git remote add origin git@github.com:<owner>/<repo>.git
   git push -u origin main
   ```

2. 在 Settings → Actions → General → Workflow permissions 选择 Read and write permissions，否则 `GITHUB_TOKEN` 无法创建 Release。

3. 在 Actions 里手动运行一次，或等定时任务。

工作流使用自带的 `GITHUB_TOKEN`，不需要额外 secret。

## 本地测试

需要已登录 `gh`。先只构建、不发布：

```bash
gh auth status

DRY_RUN=true \
TARGET_REPO=<owner>/<repo> \
UPSTREAM_REPO=boypt/openssh-deb \
bash scripts/sync-upstream.sh
```

确认 `dist/` 里的文件没问题后，去掉 `DRY_RUN=true` 再运行一次，才会发布 Release。也可以用 `ASSET_PATTERN` 只处理部分资产，例如 `ASSET_PATTERN='openssh-v*-jammy-amd64.tar.gz'`。

脚本流程：

1. 读取上游最新 tag（或 `UPSTREAM_TAG` 指定的 tag）。
2. 本仓库已有同 tag 的 Release 时跳过。
3. 下载匹配 `ASSET_PATTERN` 的 `.tar.gz`，默认全部。
4. 解压，只留 deb，注入 `universal-install.sh`。
5. 重打成同名 `.tgz`。
6. 生成 `SHA256SUMS` 和 release notes；`DRY_RUN=true` 时停止，否则发布 Release。

## 维护

- 安装逻辑只改 `universal-install.sh`，下次构建自动注入。该脚本与 `openssh-rpms-repack` 共用同一份实现（自动识别 DEB/RPM 包集），同步修改时两边保持一致。
- 本仓库的 DEB 分支只识别 Ubuntu `bionic` / `focal` / `jammy` / `noble`，Debian 包只做打包存档。只处理部分资产时，手动触发并改 `asset_pattern`，例如 `openssh-v*-jammy-amd64.tar.gz`。
- Release tag 与上游一致，已存在时跳过；要重建时勾选 `force`。
