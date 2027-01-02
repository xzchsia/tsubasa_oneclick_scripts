# tsubasa_oneclick_scripts
tsubasa_oneclick_scripts


Tsubasa + Yamabiko 一键安装脚本
================================

服务器端tsubasa:    
[https://github.com/AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)  

客户端yamabiko：  
[https://github.com/AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)   


适用环境
--------
服务端：Oracle Cloud Ubuntu 24.04，x86_64，具有公网 IPv4。   
客户端：Windows 10/11 x64，PowerShell 5.1 或更新版本。

文件
----
`install-tsubasa-server.sh`   
    在 Ubuntu 服务端运行。交互输入公网 IPv4 或域名、密码选项和 UDP 端口。
    自动下载 tsubasa 最新正式版、安装 tsubasa-tun、创建 systemd 服务、
    启动服务，并调用 -link 单独生成客户端导入链接。

`install-yamabiko.ps1`   
    在 Windows 运行。交互粘贴服务端链接，下载 yamabiko 最新正式版，
    生成配置并设置 SOCKS5 监听地址 127.0.0.1:1080，随后启动客户端。

Ubuntu 服务端使用
-----------------
1. 在 Ubuntu 上运行以下任一命令下载服务端安装脚本：
   ```bash
   curl -fL -o install-tsubasa-server.sh https://raw.githubusercontent.com/xzchsia/tsubasa_oneclick_scripts/main/install-tsubasa-server.sh
   ```
   或
   ```bash
   wget -O install-tsubasa-server.sh https://raw.githubusercontent.com/xzchsia/tsubasa_oneclick_scripts/main/install-tsubasa-server.sh
   ```
   也可以将 `install-tsubasa-server.sh` 上传到 Ubuntu。
2. 执行：   
       `chmod +x install-tsubasa-server.sh`  
       `sudo ./install-tsubasa-server.sh` 
3. 在菜单中选择 `1` 安装、`2` 更新、`7` 显示客户端链接、`9` 卸载或 `0` 退出。首次安装请选择 `1`。
   选 `1` 后输入公网 IPv4 或域名，选择自动生成密码（推荐）或手动输入密码，并设置 UDP 端口（默认 15300）。
   使用域名时，请先将 DNS 的 A 记录指向服务器公网 IPv4，并确保客户端网络能够解析该域名。
4. 保存脚本最后输出的 tsubasa:// 连接链接。它包含连接密码，务必保密。   
5. 在 Oracle Cloud 控制台的 NSG 或 Security List 中添加入站规则：   
       `Source CIDR: 0.0.0.0/0`   
       `Protocol: UDP`   
       `Destination port: 15300`（或你安装时选定的端口）   
   如果自定义端口，按实际端口放行。新版 tsubasa 会在服务运行期间自动管理 Ubuntu 本机防火墙规则；云端 NSG / Security List 仍需手动配置。
6. 检查服务：   
       `sudo systemctl status tsubasa-tun`   
       `sudo journalctl -u tsubasa-tun -f`   
7. 以后升级时重新运行脚本并在菜单中选择 `2`。不支持 `--upgrade` 命令行参数。
   安装时脚本会确认服务为 `active (running)` 且主进程 PID 非零；`active (dead)` 不会被视为启动成功。
   检查 GitHub 最新正式版后，仅在发现更高版本时询问确认。
   升级只替换服务端二进制并重启原本正在运行的服务；现有密码、监听端口和 systemd 配置会保留。   
8. 如果没有保存客户端连接链接，重新运行脚本并选择 `7` 可重新生成显示。旧安装若尚未保存服务器地址，会提示输入一次。
9. 卸载时选择 `9` 并输入 `yes` 确认。此操作会停止并禁用服务，删除服务单元、二进制及 `/etc/tsubasa` 配置（含密码）；新版 tsubasa 的运行时防火墙规则会随服务停止清理。旧版脚本曾添加的持久 UFW 放行规则不会自动删除，请手动检查。

![tsubasa-ubuntu](./screenshot/tsubasa-ubuntu.png)

Windows 客户端使用
-----------------
1. 将 `install-yamabiko.ps1` 放到你希望安装的文件夹中。   
2. 打开 PowerShell，进入脚本所在目录。程序、配置文件和下载压缩包都会放在该目录（程序解压到 app 子目录）。   
3. 如果系统阻止本地脚本，可仅对当前进程放宽执行策略：    
       `Set-ExecutionPolicy -Scope Process Bypass`    
4. 执行：   
       `.\install-yamabiko.ps1`    
   菜单中按 Enter 或选择 `1` 直接运行；选择 `2` 后可输入 `1,2` 多选：
   `1` 通过 gh-proxy.com 访问 GitHub，`2` 强制重新下载最新版客户端。
   两项都不选时使用默认设置（复用本地客户端，缺少时直连 GitHub 下载）。
   旧的命令行调用仍兼容，例如 `.\install-yamabiko.ps1 -Force -UseProxy`。
5. 粘贴服务端输出的完整 tsubasa:// 链接，按提示确认本地端口。   
6. 脚本启动后，保持窗口运行。SOCKS5 地址为：   
       `127.0.0.1:1080`    
7. 测试（另开 PowerShell）：   
       `curl.exe --proxy socks5h://127.0.0.1:1080 https://api.ipify.org`      


![yamabiko-windows](./screenshot/yamabiko-windows.png)  


重要说明
--------
- GitHub /releases/latest 获取的是最新正式 Release，不是最新开发提交。
- 脚本按附件名称筛选 Linux x86_64 和 Windows x86_64 压缩包。
  如果上游改变附件命名，脚本会停止并列出附件，不会盲目安装错误文件。
- Oracle Cloud NSG / Security List 是云端防火墙，脚本不能替你修改；
  必须在控制台放行服务端 UDP 端口。
- 不要开放公网 TCP 1080。SOCKS5 只应监听 Windows 本机 127.0.0.1。
- 连接链接包含密码，不要贴到公开聊天、论坛或截图。
- 不带参数运行服务端脚本会显示安装/更新/显示客户端链接/卸载/退出菜单；升级选择 `2`，显示链接选择 `7`，卸载选择 `9`。
- tsubasa 项目采用 PolyForm Noncommercial 1.0.0 许可；
  商业用途请先向作者确认授权。
- 本脚本为便于部署的社区式自动化示例，首次运行请检查日志和防火墙规则。


Windows 脚本兼容性说明：
- install-yamabiko.ps1 已调整为兼容 Windows PowerShell 5.1，脚本采用 UTF-8 BOM 编码。
- 安装目录为脚本所在目录；例如脚本位于 Downloads\tsubasa_oneclick_scripts，则程序和配置也放在该目录（程序解压到 app 子目录）。
- 在该目录打开 PowerShell 后执行：   
  `Set-ExecutionPolicy -Scope Process Bypass`      
  `.\install-yamabiko.ps1`    
  默认菜单选项 `1` 直接运行；选择 `2` 后可多选代理访问 GitHub 和强制下载最新版客户端。
