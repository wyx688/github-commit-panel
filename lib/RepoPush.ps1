#requires -Version 5.1
<#
  lib/RepoPush.ps1
  ------------------------------------------------------------------
  把一个文件夹提交并推送到 GitHub 仓库的指定分支（一个文件夹 = 一个分支）。

  由 commit-panel.ps1 在后台 runspace 里调用，也可以自己 dot-source：

      . ".\lib\RepoPush.ps1"
      Invoke-FolderPush -Folder "D:\work" -Branch "work" -Remote "https://github.com/user/repo.git"
      # 可选：-Note "说明" -OnLog { param($level, $text) Write-Host "$level $text" }

  参数：
    -Folder   要提交的文件夹（必须存在）
    -Branch   目标分支；不存在就建一个 orphan 分支
    -Remote   仓库地址
    -Note     提交说明（可空）
    -OnLog    日志回调 { param($level, $text) }，level = info/ok/warn/error
    -Cancel   同步哈希表 @{ Stop = $false }，置 $true 可在步骤之间停下

  返回：@{ Status = success|nochange|failed|cancelled; Message; Branch; Elapsed }
#>

$ErrorActionPreference = 'Continue'

# ------------------------------------------------------------------ helpers

function Get-ShortMessage {
    param([string]$Text, [int]$Max = 420)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = ($Text -replace "\r", '')
    $t = $t -replace "\n{2,}", ' / '
    $t = $t -replace "\n", ' / '
    $t = $t.Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max) + '...' }
    return $t
}

function Get-GitHint {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    if ($Text -match 'terminal prompts disabled|could not read Username|Authentication failed|Invalid username or password|invalid credentials') {
        return '需要 GitHub 登录：再点一次「开始提交」，在弹出的登录窗口里完成登录即可（只需一次）。'
    }
    if ($Text -match 'Repository not found|remote: Repository not found|does not appear to be a git repository') {
        return '仓库不存在或没有权限：检查仓库地址（私有仓库要先用有权限的账号登录），地址一般以 .git 结尾。'
    }
    if ($Text -match 'exceeds.*100|GH001|large files detected|File .* is .*MB') {
        return '有单个文件超过 GitHub 的 100MB 限制：把大文件写进 .gitignore，或者改用 Git LFS。'
    }
    if ($Text -match 'Permission denied \(publickey\)|Host key verification failed|Could not resolve host') {
        return '网络或 SSH 问题：检查网络；用 SSH 地址的话先把 SSH key 配好，或者改用 https 地址。'
    }
    if ($Text -match 'non-fast-forward|fetch first|\[rejected\]') {
        return '远端分支上有本地还不知道的提交，自动合并没成功：需要手动处理一次冲突。'
    }
    if ($Text -match 'dubious ownership') {
        return '文件夹的所有者不是当前用户：右键文件夹 > 属性 > 安全，把所有者改成自己，再点一次。'
    }
    if ($Text -match 'not a git repository') {
        return '本地仓库状态异常：把文件夹里的 .git 目录删掉，再点一次「开始提交」会自动重建。'
    }
    if ($Text -match 'index\.lock|Unable to create .*\.lock') {
        return '有另一个 git 进程正在写这个仓库（或者上次异常退出留下了锁）：等一会再试，或删掉 .git\index.lock。'
    }
    return ''
}

function Get-PanelGitPath {
    if ($script:PanelGitPath) { return $script:PanelGitPath }
    $cmd = Get-Command git.exe -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command git -ErrorAction SilentlyContinue }
    if ($cmd) { $script:PanelGitPath = $cmd.Source }
    if (-not $script:PanelGitPath) {
        # PATH 里没有 git 时，按常见安装位置兜底（Git for Windows 默认装在这些地方）
        $candidates = @()
        if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Git\cmd\git.exe') }
        if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Git\cmd\git.exe') }
        if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe') }
        foreach ($cand in $candidates) {
            if (Test-Path -LiteralPath $cand) { $script:PanelGitPath = $cand; break }
        }
    }
    return $script:PanelGitPath
}

# Windows 命令行参数转义（路径里有空格、引号都能正确传给 git）
function ConvertTo-GitArgument {
    param([string]$Value)
    if ($null -eq $Value) { return '""' }
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $v = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $v = [regex]::Replace($v, '(\\+)$', '$1$1')
    return '"' + $v + '"'
}

# 跑一次 git，带超时；返回 @{ Code; Out; Err; TimedOut }
function Invoke-GitExe {
    param(
        [string]$Dir,
        [string[]]$GitArgs,
        [int]$TimeoutSec = 180
    )

    $exe = Get-PanelGitPath
    if (-not $exe) {
        return [pscustomobject]@{ Code = 127; Out = ''; Err = '没有找到 git.exe'; TimedOut = $false }
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.WorkingDirectory = $Dir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $all = @('-C', (ConvertTo-GitArgument $Dir)) + @($GitArgs | ForEach-Object { ConvertTo-GitArgument $_ })
    $psi.Arguments = ($all -join ' ')

    # 不让 git 在看不见的终端上卡住等输入；需要登录时仍会弹 Git Credential Manager 的窗口
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $psi.EnvironmentVariables['GIT_PAGER'] = 'cat'
    $psi.EnvironmentVariables['GCM_INTERACTIVE'] = 'auto'

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi

    try {
        $null = $p.Start()
    }
    catch {
        return [pscustomobject]@{ Code = 127; Out = ''; Err = ('无法启动 git：' + $_.Exception.Message); TimedOut = $false }
    }

    try { $p.StandardInput.Close() } catch { }
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()

    $timedOut = $false
    $exitCode = -1
    $outText = ''
    $errText = ''

    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        $timedOut = $true
        try { & taskkill.exe /PID $p.Id /T /F *> $null } catch { }
        try { $p.Kill() } catch { }
        try { $p.WaitForExit(3000) | Out-Null } catch { }
        $errText = ('执行超时（' + $TimeoutSec + ' 秒）')
    }
    else {
        $exitCode = $p.ExitCode
        try { $outText = $outTask.Result } catch { }
        try { $errText = $errTask.Result } catch { }
    }

    try { $p.Dispose() } catch { }

    return [pscustomobject]@{
        Code     = $exitCode
        Out      = ("$outText").Trim()
        Err      = ("$errText").Trim()
        TimedOut = $timedOut
    }
}

# ------------------------------------------------------------------ main

function Invoke-FolderPush {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Folder,
        [Parameter(Mandatory = $true)][string]$Branch,
        [Parameter(Mandatory = $true)][string]$Remote,
        [string]$Note = '',
        [scriptblock]$OnLog = $null,
        [hashtable]$Cancel = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    function local:Log([string]$level, [string]$text) {
        if ($OnLog) {
            try { & $OnLog $level $text } catch { }
        }
    }
    function local:Done([string]$status, [string]$message) {
        [pscustomobject]@{
            Status  = $status
            Message = $message
            Branch  = $Branch
            Elapsed = $sw.Elapsed
        }
    }
    function local:Stopped {
        return ($null -ne $Cancel -and $Cancel['Stop'] -eq $true)
    }

    try {
        $git = Get-PanelGitPath
        if (-not $git) {
            Log 'error' '没有找到 git，请先安装 Git for Windows 并确认它在 PATH 里。'
            return (Done 'failed' '未找到 git')
        }

        if (-not (Test-Path -LiteralPath $Folder -PathType Container)) {
            Log 'error' ("文件夹不存在：" + $Folder)
            return (Done 'failed' '文件夹不存在')
        }
        $folder = (Get-Item -LiteralPath $Folder).FullName

        $branch = ("$Branch").Trim()
        if (-not $branch) {
            Log 'error' '分支名是空的。'
            return (Done 'failed' '分支名为空')
        }

        $remote = ("$Remote").Trim()
        if (-not $remote) {
            Log 'error' '仓库地址是空的。'
            return (Done 'failed' '仓库地址为空')
        }

        $chk = Invoke-GitExe -Dir $folder -GitArgs @('check-ref-format', '--branch', $branch) -TimeoutSec 20
        if ($chk.Code -ne 0) {
            Log 'error' ("分支名不合法：" + $branch + '（不能包含空格、~ ^ : ? * [ \ 等字符，也不能以 - 开头）')
            return (Done 'failed' '分支名不合法')
        }

        # ---- 所有者不是当前用户时修正（有些文件夹是别的账号/沙箱建的）----
        $probe = Invoke-GitExe -Dir $folder -GitArgs @('rev-parse', '--git-dir') -TimeoutSec 30
        if ($probe.Code -ne 0 -and (($probe.Err + ' ' + $probe.Out) -match 'dubious ownership')) {
            Log 'warn' '这个文件夹的所有者不是当前用户，正在尝试修正…'
            try { & icacls.exe $folder /setowner $env:USERNAME *> $null } catch { }
            $probe = Invoke-GitExe -Dir $folder -GitArgs @('rev-parse', '--git-dir') -TimeoutSec 30
            if ($probe.Code -ne 0) {
                $null = Invoke-GitExe -Dir $folder -GitArgs @('config', '--global', '--add', 'safe.directory', $folder) -TimeoutSec 30
                $probe = Invoke-GitExe -Dir $folder -GitArgs @('rev-parse', '--git-dir') -TimeoutSec 30
            }
            if ($probe.Code -eq 0) { Log 'ok' '所有者问题已处理。' } else { Log 'warn' '所有者修正失败，后面可能还会报错。' }
        }

        # ---- 本地仓库 ----
        if (-not (Test-Path -LiteralPath (Join-Path $folder '.git'))) {
            Log 'info' '初始化本地 git 仓库…'
            $init = Invoke-GitExe -Dir $folder -GitArgs @('init', '-b', $branch) -TimeoutSec 60
            if ($init.Code -ne 0) {
                $init = Invoke-GitExe -Dir $folder -GitArgs @('init') -TimeoutSec 60
                if ($init.Code -eq 0) {
                    $null = Invoke-GitExe -Dir $folder -GitArgs @('checkout', '-b', $branch) -TimeoutSec 60
                }
            }
            if ($init.Code -ne 0) {
                Log 'error' ('git init 失败：' + (Get-ShortMessage ($init.Err + ' ' + $init.Out)))
                return (Done 'failed' 'git init 失败')
            }
            Log 'ok' '本地仓库已初始化。'
        }

        # ---- origin ----
        $cur = Invoke-GitExe -Dir $folder -GitArgs @('remote', 'get-url', 'origin') -TimeoutSec 30
        if ($cur.Code -ne 0 -or [string]::IsNullOrWhiteSpace($cur.Out)) {
            $add = Invoke-GitExe -Dir $folder -GitArgs @('remote', 'add', 'origin', $remote) -TimeoutSec 30
            if ($add.Code -ne 0) {
                Log 'error' ('设置远端失败：' + (Get-ShortMessage ($add.Err + ' ' + $add.Out)))
                return (Done 'failed' '设置远端失败')
            }
        }
        elseif ($cur.Out.Trim() -ne $remote) {
            $null = Invoke-GitExe -Dir $folder -GitArgs @('remote', 'set-url', 'origin', $remote) -TimeoutSec 30
            Log 'info' '远端地址已更新。'
        }

        # ---- 分支 ----
        $head = Invoke-GitExe -Dir $folder -GitArgs @('rev-parse', '--abbrev-ref', 'HEAD') -TimeoutSec 30
        $current = ''
        if ($head.Code -eq 0) { $current = $head.Out.Trim() }
        if ($current -ne $branch) {
            $hasLocal = Invoke-GitExe -Dir $folder -GitArgs @('show-ref', '--verify', '--quiet', ('refs/heads/' + $branch)) -TimeoutSec 30
            if ($hasLocal.Code -eq 0) {
                $co = Invoke-GitExe -Dir $folder -GitArgs @('checkout', $branch) -TimeoutSec 180
            }
            else {
                Log 'info' ("创建分支 " + $branch + "（和仓库里其它分支互不相干）…")
                $co = Invoke-GitExe -Dir $folder -GitArgs @('checkout', '--orphan', $branch) -TimeoutSec 180
                if ($co.Code -eq 0) {
                    $null = Invoke-GitExe -Dir $folder -GitArgs @('rm', '-rf', '--cached', '.') -TimeoutSec 60
                }
            }
            if ($co.Code -ne 0) {
                Log 'error' ('切换分支失败：' + (Get-ShortMessage ($co.Err + ' ' + $co.Out)))
                return (Done 'failed' '切换分支失败')
            }
            Log 'ok' ("已切换到分支 " + $branch + "。")
        }

        if (Stopped) {
            Log 'warn' '已停止。'
            return (Done 'cancelled' '已取消')
        }

        # ---- 添加 + 提交 ----
        Log 'info' '检查文件改动…'
        $add = Invoke-GitExe -Dir $folder -GitArgs @('add', '-A') -TimeoutSec 600
        if ($add.Code -ne 0) {
            Log 'error' ('添加文件失败：' + (Get-ShortMessage ($add.Err + ' ' + $add.Out)))
            return (Done 'failed' '添加文件失败')
        }

        $st = Invoke-GitExe -Dir $folder -GitArgs @('status', '--porcelain') -TimeoutSec 300
        if ($st.Code -ne 0) {
            Log 'error' ('读取 git 状态失败：' + (Get-ShortMessage ($st.Err + ' ' + $st.Out)))
            return (Done 'failed' '读取 git 状态失败')
        }
        $changes = @($st.Out -split "\n" | Where-Object { $_.Trim() })
        $changeCount = $changes.Count

        $headChk = Invoke-GitExe -Dir $folder -GitArgs @('rev-parse', '--verify', '--quiet', 'HEAD') -TimeoutSec 30
        $hasHead = ($headChk.Code -eq 0)

        if ($changeCount -eq 0 -and -not $hasHead) {
            Log 'warn' '文件夹里没有可提交的文件（空文件夹，或者文件都被 .gitignore 忽略了）。'
            return (Done 'failed' '没有可提交的文件')
        }

        $committed = 0
        if ($changeCount -gt 0) {
            $who = Invoke-GitExe -Dir $folder -GitArgs @('config', '--get', 'user.name') -TimeoutSec 30
            $mail = Invoke-GitExe -Dir $folder -GitArgs @('config', '--get', 'user.email') -TimeoutSec 30
            if ([string]::IsNullOrWhiteSpace($who.Out) -or [string]::IsNullOrWhiteSpace($mail.Out)) {
                Log 'error' '还没有配置 git 用户名/邮箱，无法提交。'
                Log 'warn' '在 PowerShell 里执行下面两条，然后点「开始提交」：'
                Log 'warn' '  git config --global user.name  "你的名字"'
                Log 'warn' '  git config --global user.email "你的邮箱"'
                return (Done 'failed' '未配置 git 用户名/邮箱')
            }

            $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
            if ([string]::IsNullOrWhiteSpace($Note)) {
                $msg = 'auto: ' + $stamp
            }
            else {
                $msg = $Note + [Environment]::NewLine + [Environment]::NewLine + 'auto: ' + $stamp
            }

            $c = Invoke-GitExe -Dir $folder -GitArgs @('commit', '-m', $msg) -TimeoutSec 600
            if ($c.Code -ne 0) {
                $txt = $c.Err + ' ' + $c.Out
                if ($txt -match 'nothing to commit|no changes added') {
                    Log 'info' '没有新的改动。'
                }
                else {
                    Log 'error' ('提交失败：' + (Get-ShortMessage $txt))
                    $hint = Get-GitHint $txt
                    if ($hint) { Log 'error' $hint }
                    return (Done 'failed' '提交失败')
                }
            }
            else {
                $committed = $changeCount
                Log 'ok' ("已提交 " + $committed + " 项改动。")
            }
        }
        else {
            Log 'info' '没有新的改动。'
        }

        if (Stopped) {
            Log 'warn' '已停止。'
            return (Done 'cancelled' '已取消')
        }

        # ---- 远端已有该分支就先 rebase ----
        $pulled = $false
        $ls = Invoke-GitExe -Dir $folder -GitArgs @('ls-remote', '--heads', 'origin', $branch) -TimeoutSec 180
        if ($ls.Code -eq 0 -and -not [string]::IsNullOrWhiteSpace($ls.Out)) {
            Log 'info' '远端已有这个分支，先和远端同步…'
            $pull = Invoke-GitExe -Dir $folder -GitArgs @('pull', '--rebase', '--autostash', 'origin', $branch) -TimeoutSec 900
            if ($pull.Code -ne 0) {
                Log 'warn' ('同步失败（仍会尝试推送）：' + (Get-ShortMessage ($pull.Err + ' ' + $pull.Out)))
            }
            else {
                $pulled = $true
                Log 'ok' '已和远端同步。'
            }
        }
        elseif ($ls.Code -ne 0) {
            Log 'warn' ('读取远端失败：' + (Get-ShortMessage ($ls.Err + ' ' + $ls.Out)))
        }

        if (Stopped) {
            Log 'warn' '已停止。'
            return (Done 'cancelled' '已取消')
        }

        if ($committed -eq 0 -and $pulled) {
            Log 'ok' '已经是最新的，没有新改动。'
            return (Done 'nochange' ('分支 ' + $branch + ' 已是最新'))
        }

        # ---- push ----
        Log 'info' ("正在推送到 GitHub（分支 " + $branch + "）…")
        $push = Invoke-GitExe -Dir $folder -GitArgs @('push', '-u', 'origin', $branch) -TimeoutSec 1800

        if ($push.Code -ne 0) {
            $txt = $push.Err + [Environment]::NewLine + $push.Out
            Log 'warn' ('推送失败：' + (Get-ShortMessage $txt, 500))

            if (-not $pulled -and $txt -match 'non-fast-forward|fetch first|\[rejected\]') {
                Log 'info' '远端有本地还没有的提交，先合并再重试…'
                $pull2 = Invoke-GitExe -Dir $folder -GitArgs @('pull', '--rebase', '--autostash', 'origin', $branch) -TimeoutSec 900
                if ($pull2.Code -eq 0) {
                    Log 'ok' '已合并远端提交，重新推送…'
                    $push = Invoke-GitExe -Dir $folder -GitArgs @('push', '-u', 'origin', $branch) -TimeoutSec 1800
                }
                else {
                    Log 'error' ('合并失败：' + (Get-ShortMessage ($pull2.Err + ' ' + $pull2.Out)))
                }
            }

            if ($push.Code -ne 0) {
                $hint = Get-GitHint ($txt + ' ' + $push.Err + ' ' + $push.Out)
                if ($hint) { Log 'error' $hint }
                if ($hint) { return (Done 'failed' $hint) }
                return (Done 'failed' '推送失败')
            }
        }

        if ($committed -gt 0) {
            Log 'ok' ("已推送到 origin/" + $branch + "。")
            return (Done 'success' ('已推送 ' + $committed + ' 项改动到分支 ' + $branch))
        }

        Log 'ok' ("已和 origin/" + $branch + " 一致，没有新改动。")
        return (Done 'nochange' ('分支 ' + $branch + ' 已是最新'))
    }
    catch {
        Log 'error' ('发生异常：' + $_.Exception.Message)
        return (Done 'failed' ('发生异常：' + $_.Exception.Message))
    }
}
