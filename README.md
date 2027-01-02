# OpenSSH DEB 上游包同步

跟踪 [boypt/openssh-deb](https://github.com/boypt/openssh-deb) 的 release，把上游的 `.tar.gz` 包重新打包成带本仓库 `universal-install.sh` 的 `.tgz`，发布到本仓库的 GitLab Release（资产存放在 GitLab Generic Package Registry）。amd64/arm64、Ubuntu/Debian 都处理。

本仓库与姊妹项目 [openssh-rpms-repack](https://scm.microvideo.cn/gitlab/shiyaof/openssh-rpms-repack) 共用同一份 `universal-install.sh`（自动识别目录内的 DEB/RPM 包集），工作流、输出资产结构、SSH 配置策略和文档结构保持一致；区别只在包格式与适用发行版。

> 本项目不是 boypt/openssh-deb 的官方项目，只是基于其 release 重新打包。

## 支持的发行版

以下表格原样引用上游 [boypt/openssh-deb README](https://github.com/boypt/openssh-deb#supported-distributions)：

### Supported Distributions

Prebuilt packages are tested and published via GitHub Actions. Other architectures can be built from source.

| Distribution | Codename | Architectures | Notes |
| :--- | :--- | :---: | :--- |
| **Ubuntu 24.04 LTS** | `noble` | `amd64` / `arm64` | ✅ Fully supported |
| **Ubuntu 22.04 LTS** | `jammy` | `amd64` / `arm64` | ✅ Fully supported |
| **Ubuntu 20.04 LTS** | `focal` | `amd64` / `arm64` | ✅ Fully supported |
| **Ubuntu 18.04 LTS** | `bionic` | `amd64` / `arm64` | ✅ Fully supported |
| **Debian 13** | `trixie` | `amd64` / `arm64` | ✅ Fully supported |
| **Debian 12** | `bookworm` | `amd64` / `arm64` | ✅ Fully supported |
| **Debian 11** | `bullseye` | `amd64` / `arm64` | ✅ Fully supported |
| **Debian 10** | `buster` | `amd64` / `arm64` | ✅ Fully supported |
| UnionTech OS Server V20 | *based on buster / glibc 2.28* | — | ⚠️ See [extra steps](https://github.com/boypt/openssh-deb#uniontech-os-server-v20) |
| Kylin V10 SP1 | *based on focal / glibc 2.31* | — | ⚠️ See [extra steps](https://github.com/boypt/openssh-deb#kylin-v10-sp1) |

本仓库会重新打包上游 release 中的全部 `openssh-v*-*.tar.gz` 资产（Ubuntu `bionic` / `focal` / `jammy` / `noble` 与 Debian `buster` / `bullseye` / `bookworm` / `trixie` 的 amd64/arm64）。其中：

- `universal-install.sh` 的自动安装仅支持 Ubuntu 18.04/20.04/22.04/24.04；
- Debian 包只做打包存档，执行 `install.sh` 会因 OS 检查退出；
- 表格中的 UOS Server V20 / Kylin V10 SP1 是上游源码构建场景（见上游 extra steps），不在本仓库预构建 Release/自动安装范围内。

## 输出资产与安装

每个上游 `.tar.gz` 生成一个同名 `.tgz`：

```
<upstream-asset-name>.tgz
```

例如 `openssh-v10.6p2-2_b1-jammy-amd64.tar.gz` 对应 `openssh-v10.6p2-2_b1-jammy-amd64.tgz`。具体版本、codename 和架构以最新 Release 为准：

https://scm.microvideo.cn/gitlab/shiyaof/openssh-deb-repack/-/releases

Release 附带 `SHA256SUMS`。每个 tgz 包含顶层同名目录，内含上游的全部 deb 以及本仓库最新的 `universal-install.sh`（重命名为 `install.sh`）。

解压后进入目录执行（`install.sh` 打包时已带可执行权限，默认 `NEEDRESTART_MODE=l`）：

```bash
tar -xzf openssh-v<version>_<build>-<codename>-<arch>.tgz
cd openssh-v<version>_<build>-<codename>-<arch>
sudo ./install.sh
```

其中 `<version>`、`<build>` 以实际资产名为准，`<codename>` 形如 `jammy`、`noble`，`<arch>` 形如 `amd64`、`arm64`。

### 非交互执行与环境变量

为避免 Ubuntu 上的 needrestart 弹出交互式“待重启服务”清单、中断批量升级，脚本内部默认采用以下非交互设置：

- `DEBIAN_FRONTEND=noninteractive`：禁止 debconf 交互提问；
- `NEEDRESTART_MODE=l`：needrestart 只列出待重启项、不自动重启服务，同时避免交互式待重启清单打断批量升级；
- `UCF_FORCE_CONFFOLD=1`：保留已有配置文件，conffile 冲突时不询问；
- `APT_LISTCHANGES_FRONTEND=none`：不弹出 changelog 查看器。

`NEEDRESTART_MODE` 默认使用 `l` 而不是 `a`：`a` 会在安装结束后自动重启使用旧库的服务，在生产 Docker 宿主机上可能重启 docker/containerd 导致业务中断。OpenSSH 的 ssh/sshd 由脚本在 `sshd -t` 校验通过后自行重启，不需要 needrestart 代劳。

如需在 `sudo` 下显式传入或临时覆盖环境变量，推荐统一使用 `sudo env 变量=值 ./install.sh` 写法（兼容 `env_reset` 以及仅授权具体命令、未授予 `SETENV` 标签的 sudoers 配置；直接写 `sudo 变量=值 ./install.sh` 在后者会被拒绝）：

```bash
# 直接执行：脚本默认 NEEDRESTART_MODE=l，非交互且不自动重启其他服务
sudo ./install.sh

# 显式指定安全模式（与默认一致，最通用写法）
sudo env NEEDRESTART_MODE=l ./install.sh

# 仅在明确需要自动重启其他服务时覆盖为 a
sudo env NEEDRESTART_MODE=a ./install.sh
```

> **注意**：升级过程会重启 sshd。请保持当前 SSH 会话不要断开，另开一个新会话验证可以登录后再退出旧会话。

## 安装脚本行为

`universal-install.sh` 在安装前备份 `/etc/ssh/sshd_config` 与 `/etc/pam.d/sshd`（`*.before`），安装完成后恢复升级前的配置，再做统一的 SSH 安全算法与登录策略校正：

| 配置 | 作用 |
|---|---|
| `PermitRootLogin yes` | 避免新版本默认 `prohibit-password` 导致 root 无法登录，保证远程运维通道 |
| `UsePAM yes` | 保持 PAM 账户与会话管理 |
| `HostKeyAlgorithms +ssh-rsa` | 在默认算法上附加 `ssh-rsa`，兼容旧客户端；`+` 表示附加，不替换默认算法 |

三项强制策略会先删除旧活动行，再统一插入到第一个 `Match` 之前，保证属于全局配置。

同时：

- 删除旧的 `KexAlgorithms`、`HostKeyAlgorithms` 行，避免旧算法清单覆盖新版默认值；
- 删除所有生效的 `GSSAPI*` 配置行（如 `GSSAPIAuthentication`、`GSSAPICleanupCredentials`、`GSSAPIKexAlgorithms`），新版 OpenSSH 已移除 GSS-API 支持，重打包集不含 GSSAPI 模块，保留会在 `sshd -t` 产生 `Unsupported option` 告警；
- 确保 `sshd_config` 包含 `/etc/ssh/sshd_config.d/*.conf`，并重建 `/etc/ssh/sshd_config.d/99-openssh-repack-defaults.conf`（同时清理旧 `99-elssh-defaults.conf`），只补充旧配置中缺失的 `PermitRootLogin` / `PasswordAuthentication` / `UsePAM`，不覆盖用户显式配置；
- 清理 OpenSSH 10 已移除的旧指令（如 `Protocol`、`RSAAuthentication` 等），并在 `sshd -t` 报 `Bad configuration option` 或 `Unsupported option` 时自动定位并删除对应指令后重试；同时清理 `/etc/ssh/ssh_config` 中客户端旧指令；
- 修复旧 10.6p1 `sshd-keygen.service` 的相对路径问题（幂等）；
- 通过 `sshd -t` 校验后才重启服务；兼容 systemd、SysVinit（EL5/6），在无 systemd 的容器/chroot 测试环境中直接启动 sshd 验证；
- 默认 `NEEDRESTART_MODE=l`（只列出待重启项、不自动重启服务），避免带 needrestart 的生产 Docker 宿主机在安装 OpenSSH 时被自动重启 docker/containerd 等业务服务；可用环境变量覆盖为 `a`/`i`；
- 仅从本地包安装，不访问网络：RPM 使用本地 `rpm` 事务，DEB 使用本地 `apt-get install ./xxx.deb`。

DEB 包集额外行为：

- 安装前先清理旧 `sshd_config` 中不被新版识别的指令，避免 dpkg postinst 阶段产生 `Unsupported option` 告警；原始配置保存在 `/etc/ssh/sshd_config.before`；
- 兼容旧 dpkg 不支持 `--no-rename` 的情况（自动删除该参数并用 xz 重新打包 deb）；
- 处理 `openssh-server` 的 `apt-mark hold` 状态（临时解除、退出时恢复）；
- 仅使用本地 `apt-get install ./xxx.deb` 安装，不调用 `apt-get update`，无外网环境可用。

这些是运维兜底策略，不是密码、密钥或账号凭据；脚本里没有主机地址、用户名或密码。建议先在测试机验证。

## 工作流

- 每天 UTC 02:00（北京时间 10:00）通过 GitLab Pipeline Schedule 检查上游 latest release。
- 也可在 GitLab 的 CI/CD → Pipelines → Run pipeline 里手动运行，并填写以下变量。

手动变量：

| 变量 | 说明 | 默认 |
|---|---|---|
| `UPSTREAM_TAG` | 上游 release tag，留空表示 latest | 空 |
| `ASSET_PATTERN` | 要处理的 asset 通配符 | `openssh-v*-*.tar.gz` |
| `FORCE` | 本仓库已有同 tag release 时也重新构建并覆盖（同步刷新 release notes） | `false` |

## 目录结构

```
.
├── .gitlab-ci.yml                        # GitLab CI 工作流
├── scripts/sync-upstream.sh              # 实际执行同步的脚本
├── universal-install.sh                  # 通用安装脚本（单一维护点）
├── .gitattributes                        # 强制 LF 行尾
├── .gitignore                            # 忽略构建产物
└── README.md
```

## 首次使用

1. 在 GitLab 创建私有仓库，推上去：

   ```bash
   git init
   git add .
   git commit -m "Add OpenSSH upstream sync workflow"
   git branch -M main
   git remote add gitlab ssh://git@scm.microvideo.cn:8022/shiyaof/openssh-deb-repack.git
   git push -u gitlab main
   ```

2. 在项目 Settings → Access tokens 创建带 `api` 权限的令牌，添加到 Settings → CI/CD → Variables，键为 `GITLAB_TOKEN` 并勾选 Masked。
3. 在 CI/CD → Pipeline schedules 新建每天 UTC 02:00 的定时任务，或手动 Run pipeline 一次。

GitLab CI 使用 `GITLAB_TOKEN` 发布 Release 和上传 Generic Package Registry；未配置时回退使用 `CI_JOB_TOKEN`。如果访问 GitHub API 触发限流，可再添加 `GITHUB_TOKEN` 变量（只读访问公开仓库即可）。

## 本地测试

需要 `curl`、`jq`、`tar`。先只构建、不发布：

```bash
DRY_RUN=true \
UPSTREAM_REPO=boypt/openssh-deb \
bash scripts/sync-upstream.sh
```

若网络环境需要代理，可先设置 `HTTP_PROXY` / `HTTPS_PROXY`。确认 `dist/` 里的文件没问题后，设置 GitLab 相关变量并去掉 `DRY_RUN=true` 再运行一次，才会发布 Release：

```bash
GITLAB_TOKEN=<api token> \
TARGET_PROJECT_ID=<project id> \
GITLAB_API_URL=https://scm.microvideo.cn/gitlab/api/v4 \
GITLAB_PROJECT_URL=https://scm.microvideo.cn/gitlab/shiyaof/openssh-deb-repack \
UPSTREAM_REPO=boypt/openssh-deb \
bash scripts/sync-upstream.sh
```

也可以用 `ASSET_PATTERN` 只处理部分资产，例如 `ASSET_PATTERN='openssh-v*-jammy-amd64.tar.gz'`。

脚本流程：

1. 读取上游最新 tag（或 `UPSTREAM_TAG` 指定的 tag）。
2. 本仓库已有同 tag 的 Release 时跳过（`FORCE=true` 除外）。
3. 下载匹配 `ASSET_PATTERN` 的 `.tar.gz`，默认全部。
4. 解压，只留 deb，注入 `universal-install.sh` 为 `install.sh`。
5. 重打成同名 `.tgz`。
6. 生成 `SHA256SUMS` 和 release notes；`DRY_RUN=true` 时停止，否则上传到 GitLab Generic Package Registry 并发布 GitLab Release。

## 维护

- 安装逻辑只改 `universal-install.sh`，下次构建自动注入。该脚本与 `openssh-rpms-repack` 共用同一份实现（自动识别 DEB/RPM 包集），同步修改时两边保持一致。
- 只处理部分资产时，手动触发并改 `ASSET_PATTERN`，例如 `openssh-v*-jammy-amd64.tar.gz`。
- Release tag 与上游一致，已存在时跳过；要重建时设置 `FORCE=true`，覆盖上传后会同步更新 `SHA256SUMS` 和 release notes。
- 已在 Docker 中基于 Ubuntu 22.04（jammy，amd64）验证统一版脚本升级与 SSH 公钥登录；Ubuntu bionic/focal/noble 由同一脚本按 OS 检查支持，Debian 包仅做打包存档。共享脚本的 RPM 分支已在 EL5/6/7/8/9 与 UOS 20 上验证。
