#requires -Version 5.1
<#
Yamabiko Windows SOCKS5 client installer.
Run this script from PowerShell 5.1 or later.
All downloaded files and configuration are stored beside this script.
#>

param(
    # 兼容直接调用：强制重新下载最新版客户端。
    [switch]$Force,
    # 兼容直接调用：通过 gh-proxy.com 代理访问 GitHub。
    [switch]$UseProxy
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Repo = "AFK-in-RL/yamabiko"
$GitHubProxy = "https://gh-proxy.com"

# Windows PowerShell 5.1 does not support assigning an if statement directly.
# Use the script's own folder; fall back to the current folder when launched interactively.
$InstallDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($InstallDir)) {
    $InstallDir = (Get-Location).Path
}

$ConfigPath = Join-Path $InstallDir "yamabiko.toml"
$ZipPath = Join-Path $InstallDir "yamabiko-release.zip"
$ExtractDir = Join-Path $InstallDir "app"

function Select-RunOptions {
    if ($Force -or $UseProxy) {
        return [pscustomobject]@{
            Force = [bool]$Force
            UseProxy = [bool]$UseProxy
        }
    }

    while ($true) {
        Write-Host "运行方式：" -ForegroundColor Cyan
        Write-Host "  1) 直接运行（复用本地客户端，缺少时直连 GitHub 下载）"
        Write-Host "  2) 选择代理 / 强制下载选项"
        Write-Host "  0) 退出"
        $runChoice = Read-Host "请选择 [1]"
        if ([string]::IsNullOrWhiteSpace($runChoice)) {
            $runChoice = "1"
        }

        switch ($runChoice.Trim()) {
            "1" {
                return [pscustomobject]@{
                    Force = $false
                    UseProxy = $false
                }
            }
            "2" {
                while ($true) {
                    Write-Host ""
                    Write-Host "可多选，输入编号并用逗号分隔（例如：1,2）：" -ForegroundColor Cyan
                    Write-Host "  1) 通过 gh-proxy.com 代理 GitHub Release 查询和客户端下载"
                    Write-Host "  2) 强制重新下载最新版客户端（不复用本地客户端）"
                    Write-Host "  留空) 不启用额外选项"
                    $optionInput = Read-Host "请选择"
                    $selectedOptions = @()
                    if (-not [string]::IsNullOrWhiteSpace($optionInput)) {
                        $selectedOptions = @(
                            $optionInput.Trim() -split '[,\s]+' |
                                Where-Object { $_ -ne "" }
                        )
                    }

                    $invalidOptions = @(
                        $selectedOptions | Where-Object {
                            @("1", "2") -notcontains $_
                        }
                    )
                    if ($invalidOptions.Count -gt 0) {
                        Write-Host "无效选项：$($invalidOptions -join ', ')。请输入 1、2 或它们的组合。" -ForegroundColor Yellow
                        continue
                    }

                    return [pscustomobject]@{
                        Force = ($selectedOptions -contains "2")
                        UseProxy = ($selectedOptions -contains "1")
                    }
                }
            }
            "0" {
                return $null
            }
            default {
                Write-Host "无效选项，请输入 1、2 或 0。" -ForegroundColor Yellow
            }
        }
    }
}

try {
    $runOptions = Select-RunOptions
    if ($null -eq $runOptions) {
        Write-Host "已退出。" -ForegroundColor Gray
        exit 0
    }
    $Force = $runOptions.Force
    $UseProxy = $runOptions.UseProxy

    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "       Yamabiko Windows SOCKS5 安装向导"
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "安装目录：$InstallDir" -ForegroundColor Gray
    Write-Host ""

    $link = Read-Host "请粘贴 Ubuntu 服务端生成的完整 tsubasa:// 连接链接"
    $link = $link.Trim()
    if ([string]::IsNullOrWhiteSpace($link) -or -not $link.StartsWith("tsubasa://", [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "连接链接无效，必须以 tsubasa:// 开头。"
    }

    $portInput = Read-Host "本地 SOCKS5 端口 [1080]"
    if ([string]::IsNullOrWhiteSpace($portInput)) {
        $portInput = "1080"
    }

    $port = 0
    if (-not [int]::TryParse($portInput, [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        throw "端口必须是 1-65535 之间的整数。"
    }

    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

    # 优先复用本地已解压的客户端：GitHub 下载在部分网络下很慢，每次启动都重下
    # 会明显拖慢速度。想强制拉取最新版时，选择菜单中的强制下载选项。
    $exe = $null
    if (-not $Force -and (Test-Path $ExtractDir)) {
        $exe = Get-ChildItem -Path $ExtractDir -Filter "yamabiko.exe" -File -Recurse |
            Where-Object { $_.Length -gt 1MB } |
            Select-Object -First 1
    }

    if ($exe) {
        $verDir = Split-Path -Parent $exe.FullName | Split-Path -Leaf
        $versionLabel = if ($verDir -match '^yamabiko-([\d.]+)') { $Matches[1] } else { $verDir }
        Write-Host "`n本地已有客户端，跳过下载。" -ForegroundColor Green
        Write-Host "客户端：$($exe.FullName)"
        Write-Host "版本：$versionLabel" -ForegroundColor Gray
        Write-Host "提示：如需更新到最新版，请重新运行并选择“强制重新下载”。" -ForegroundColor DarkGray
    }
    else {
        Write-Host "`n本地未找到客户端，正在查询 GitHub 最新正式版..." -ForegroundColor Yellow
        $releaseUri = "https://api.github.com/repos/$Repo/releases/latest"
        if ($UseProxy) {
            $releaseUri = "$GitHubProxy/$releaseUri"
            Write-Host "已启用 GitHub 下载代理：$GitHubProxy" -ForegroundColor Gray
        }
        $release = Invoke-RestMethod -Uri $releaseUri -Method Get

        if (-not $release -or -not $release.assets) {
            throw "GitHub 未返回可用的 Release 附件。"
        }

        Write-Host "最新版本：$($release.tag_name)" -ForegroundColor Green

        $asset = $release.assets |
            Where-Object {
                $_.name -match '(?i)(windows.*(amd64|x86_64)|(amd64|x86_64).*windows)' -and
                $_.name -match '(?i)\.zip$'
            } |
            Select-Object -First 1

        if (-not $asset) {
            Write-Host "本次 Release 的附件列表：" -ForegroundColor Yellow
            $release.assets | ForEach-Object { Write-Host (" - " + $_.name) }
            throw "没有自动识别到 Windows x86_64 ZIP。请核对 Release 附件名称。"
        }

        Write-Host "正在下载：$($asset.name)" -ForegroundColor Yellow
        $downloadUri = $asset.browser_download_url
        if ($UseProxy) {
            $downloadUri = "$GitHubProxy/$downloadUri"
        }
        Invoke-WebRequest -Uri $downloadUri -OutFile $ZipPath -UseBasicParsing

        if (Test-Path $ExtractDir) {
            Remove-Item $ExtractDir -Recurse -Force
        }
        New-Item -ItemType Directory -Force -Path $ExtractDir | Out-Null
        Expand-Archive -Path $ZipPath -DestinationPath $ExtractDir -Force

        $exe = Get-ChildItem -Path $ExtractDir -Filter "yamabiko.exe" -File -Recurse |
            Select-Object -First 1

        if (-not $exe) {
            throw "压缩包中没有找到 yamabiko.exe。请检查该 Release 的附件内容。"
        }

        $versionLabel = $release.tag_name
    }

    Write-Host "`n正在根据连接链接生成配置..." -ForegroundColor Yellow
    if (Test-Path $ConfigPath) {
        Remove-Item $ConfigPath -Force
    }

    # Feed the tsubasa:// link to yamabiko -init through standard input.
    $link | & $exe.FullName -config $ConfigPath -init

    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $ConfigPath)) {
        throw "yamabiko -init 未能生成配置文件。请检查客户端版本和连接链接。"
    }

    # -init writes the link as a nodes entry. Convert it to the single-server form
    # used by SOCKS5 mode before validating and starting the client.
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $fieldsJson = ((& $exe.FullName -config $ConfigPath -fields 2>$null) -join "`n").Trim()
    $fieldsCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEAP
    if ($fieldsCode -ne 0 -or [string]::IsNullOrWhiteSpace($fieldsJson)) {
        throw "yamabiko -fields 未能读取生成的配置文件。"
    }

    $fields = $fieldsJson | ConvertFrom-Json
    $node = @($fields.node_specs)[0]
    if (-not $node -or [string]::IsNullOrWhiteSpace($node.server) -or [string]::IsNullOrWhiteSpace($node.password)) {
        throw "连接链接中没有可用的节点信息。"
    }
    if (-not [string]::IsNullOrWhiteSpace($node.look) -or -not [string]::IsNullOrWhiteSpace($node.sni)) {
        throw "连接链接带有 look/sni 参数，当前脚本的 SOCKS5 模式暂不支持这种参数。"
    }

    # Read and write UTF-8 explicitly: Windows PowerShell 5.1 defaults Get-Content
    # to the ANSI code page (which garbles non-ASCII comments), and its UTF8 writer
    # adds a BOM, which yamabiko rejects in front of the first key.
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $content = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8)
    $nl = "`n"
    if ($content.Contains("`r`n")) {
        $nl = "`r`n"
    }

    function ConvertTo-TomlString([string]$value) {
        return ('"' + $value.Replace('\', '\\').Replace('"', '\"') + '"')
    }

    $connLines = 'password = ' + (ConvertTo-TomlString $node.password) + $nl +
                 'server   = ' + (ConvertTo-TomlString $node.server)
    if ($content -notmatch '(?m)^\s*nodes\s*=') {
        throw "生成的配置中没有找到 nodes 项，无法转换为 SOCKS5 模式所需格式。"
    }
    $content = [regex]::Replace(
        $content,
        '(?m)^\s*nodes\s*=.*$',
        [System.Text.RegularExpressions.MatchEvaluator]{
            param($match)
            return $connLines
        },
        1
    )

    if ($node.obfs) {
        $obfsSection = '[obfs]' + $nl + 'enabled = true' + $nl
        if (-not [string]::IsNullOrWhiteSpace($node.obfs_prefix)) {
            $obfsSection = $obfsSection + 'prefix = ' + (ConvertTo-TomlString $node.obfs_prefix) + $nl
        }
        $obfsSection = $obfsSection + $nl
        if ($content -match '(?m)^\[obfs\]') {
            $content = [regex]::Replace(
                $content,
                '(?ms)^\[obfs\][^\[]*',
                [System.Text.RegularExpressions.MatchEvaluator]{
                    param($match)
                    return $obfsSection
                },
                1
            )
        }
        else {
            $content = $content.TrimEnd() + $nl + $nl + $obfsSection
        }
    }

    # Select proxy mode explicitly; newer releases default to the TUN adapter.
    $modeLine = 'mode = "proxy"'
    if ($content -match '(?m)^[ \t]*mode[ \t]*=') {
        $content = [regex]::Replace(
            $content,
            '(?m)^[ \t]*mode[ \t]*=.*$',
            [System.Text.RegularExpressions.MatchEvaluator]{
                param($match)
                return $modeLine
            },
            1
        )
    }
    else {
        $content = $modeLine + $nl + $content
    }

    # Set one top-level socks-listen entry and preserve the remaining generated config.
    $socksLine = 'socks-listen = "127.0.0.1:' + $port + '"'
    if ($content -match '(?m)^[ \t]*socks-listen[ \t]*=') {
        $content = [regex]::Replace(
            $content,
            '(?m)^[ \t]*socks-listen[ \t]*=.*$',
            [System.Text.RegularExpressions.MatchEvaluator]{
                param($match)
                return $socksLine
            },
            1
        )
    }
    else {
        $content = $socksLine + $nl + $content
    }

    # yamabiko requires UTF-8 without BOM.
    [System.IO.File]::WriteAllText($ConfigPath, $content, $utf8NoBom)

    # Let yamabiko itself confirm the generated config before starting it.
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $checkOutput = ((& $exe.FullName -config $ConfigPath -check 2>&1) -join "`n").Trim()
    $checkCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEAP
    if ($checkCode -ne 0) {
        throw ("yamabiko 校验生成的配置失败：" + $checkOutput)
    }

    Write-Host "`n配置生成完成。" -ForegroundColor Green
    Write-Host "版本：$versionLabel"
    Write-Host "配置文件：$ConfigPath"
    Write-Host "SOCKS5 监听地址：127.0.0.1:$port"
    Write-Host ""
    Write-Host "正在启动 yamabiko。关闭此窗口将停止本地代理。" -ForegroundColor Cyan
    Write-Host "测试命令（请另开一个 PowerShell 窗口执行）："
    Write-Host "curl.exe --proxy socks5h://127.0.0.1:$port https://api.ipify.org"
    Write-Host ""

    & $exe.FullName -config $ConfigPath
}
catch {
    Write-Host ""
    Write-Host ("安装失败：" + $_.Exception.Message) -ForegroundColor Red
    Write-Host "请检查网络、GitHub Release 附件以及服务端连接链接。" -ForegroundColor Yellow
    exit 1
}
