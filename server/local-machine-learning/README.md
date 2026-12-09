# 局域网 GPU 机器学习控制

此目录保存手机管理员页面使用的配套服务和静默启动脚本，适用于 Windows、WSL 和远程 Linux Immich 服务器。

## WSL 服务

将三个 `immich-ml-*.sh` 脚本安装到 `/usr/local/sbin/` 并去掉 `.sh` 后缀，赋予执行权限。将控制 API 安装到 `/usr/local/sbin/immich-ml-control-api.py`。需要 Python 3、Docker、flock、pgrep、wget 和支持 NVIDIA CUDA 的 WSL 环境。

控制 API 从环境变量 `IMMICH_API` 读取 Immich API 地址。默认值为 `http://immich-server:2283/api`，启动 bootstrap 前应设置实际服务器地址。通过 `create-gpu-ml.sh` 创建 `immich_ml_local` 容器。模型目录由 `IMMICH_ML_CACHE` 指定，默认 `/var/lib/immich-ml/cache`，创建前先建立该目录。

`immich-ml-control start` 和 `immich-ml-control stop` 手动启停 CUDA 容器。WSL 启动时使用 `immich-ml-bootstrap --boot` 清除上次的手动运行标记。普通 bootstrap 根据手动运行标记恢复服务。

API 监听 3004 端口，接受 `GET /control` 查询状态和 `POST /control` 执行 `start` 或 `stop`。请求需要 Immich 管理员的 Bearer 会话凭据。API 向 Immich 服务器校验管理员身份，并同步调整机器学习队列。

状态响应中的 `online` 表示电脑控制服务可达，`gpu_online` 表示 GPU 服务已响应，`manual_enabled` 表示服务器已启用机器学习。停止 GPU 后控制服务继续运行，手机可再次启动。

## Windows 静默控制

`keep-immich-ml-online.ps1` 接受 `-Distro`、`-ServerIp`、`-ServerSshHost`、`-ControlSubnet` 和可选 `-WorkPath` 参数。它将本机 3003 和 3004 端口转发到当前 WSL 地址，每 30 秒重试，并通过已有 SSH 配置向服务器公布本机地址。

将该脚本配置为任务计划程序中的 `Immich Local ML` 任务，使用非交互账户会话、最高权限和隐藏窗口，触发器为开机或登录。`Control-ImmichML.ps1` 接受相同部署参数和 `-Action Start|Stop|Status`。为三个操作分别注册名为 `Immich ML Start`、`Immich ML Stop` 和 `Immich ML Status` 的非交互任务。`Launch-ImmichML.vbs` 通过任务计划程序静默触发它们，可通过 `wscript.exe Launch-ImmichML.vbs start`、`stop` 或 `status` 调用。

## Immich 服务器

把 `immich-local-ml-gate.py` 安装到 `/usr/local/sbin/immich-local-ml-gate`，给予执行权限。将示例 JSON 另存为 `/etc/immich/local-ml-gate.json`，填入实际 API 地址和具备所需管理员配置、队列操作权限的 API key，文件权限设为 `0600`。把电脑可达的 IPv4 地址写入 `/etc/immich/local-ml-host-ip`。

安装同名 `.service` 和 `.timer` 到 `/etc/systemd/system/`，执行 `systemctl daemon-reload` 和 `systemctl enable --now immich-local-ml-gate.timer`。该 timer 检查电脑服务可达性，离线时暂停机器学习队列。

手机需要能够访问电脑的 3004 端口。服务器的 `machineLearning.urls` 指向电脑的 3003 端口，手机以该 URL 的主机地址访问控制服务。
