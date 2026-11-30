#requires -Version 5.1
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
. (Join-Path $root 'lib\RepoPush.ps1')

$tmp = Join-Path $env:TEMP ('gs-test-' + [guid]::NewGuid().ToString('N').Substring(0,8))
$bare = Join-Path $tmp 'remote.git'
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$g = (Get-Command git.exe -ErrorAction SilentlyContinue).Source
if (-not $g) { $g = (Get-Command git).Source }
Write-Host "git: $g"
& $g init --bare $bare *> $null
Write-Host "bare: $bare"

Write-Host '--- git identity ---'
Write-Host ("name=" + (& $g config --global --get user.name))
Write-Host ("mail=" + (& $g config --global --get user.email))

$f1 = Join-Path $tmp '中文 文件夹 一'
New-Item -ItemType Directory -Path $f1 -Force | Out-Null
Set-Content -LiteralPath (Join-Path $f1 'a.txt') -Value 'hello 1' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $f1 'b.txt') -Value 'hello 2' -Encoding UTF8

Write-Host '--- test 1: first push ---'
$r1 = Invoke-FolderPush -Folder $f1 -Branch 'folder-one' -Remote $bare -Note '第一次提交' -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r1.Status + " | " + $r1.Message + " | " + [int]$r1.Elapsed.TotalSeconds + 's')

Write-Host '--- test 2: run again, no changes ---'
$r2 = Invoke-FolderPush -Folder $f1 -Branch 'folder-one' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r2.Status + " | " + $r2.Message)

Write-Host '--- test 3: modify and push again ---'
Set-Content -LiteralPath (Join-Path $f1 'c.txt') -Value 'hello 3' -Encoding UTF8
$r3 = Invoke-FolderPush -Folder $f1 -Branch 'folder-one' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r3.Status + " | " + $r3.Message)

Write-Host '--- test 4: second folder, second branch ---'
$f2 = Join-Path $tmp 'folder two'
New-Item -ItemType Directory -Path $f2 -Force | Out-Null
Set-Content -LiteralPath (Join-Path $f2 'x.txt') -Value 'second' -Encoding UTF8
$r4 = Invoke-FolderPush -Folder $f2 -Branch 'folder-two' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r4.Status + " | " + $r4.Message)

Write-Host '--- test 5: illegal branch name ---'
$r5 = Invoke-FolderPush -Folder $f1 -Branch 'bad branch*x' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r5.Status + " | " + $r5.Message)

Write-Host '--- test 6: empty folder ---'
$f3 = Join-Path $tmp 'empty folder'
New-Item -ItemType Directory -Path $f3 -Force | Out-Null
$r6 = Invoke-FolderPush -Folder $f3 -Branch 'empty-branch' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r6.Status + " | " + $r6.Message)

Write-Host '--- test 7: missing folder ---'
$r7 = Invoke-FolderPush -Folder (Join-Path $tmp 'nope') -Branch 'x' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r7.Status + " | " + $r7.Message)

Write-Host '--- branch list in bare repo ---'
& $g --git-dir $bare branch -a

Write-Host '--- test 8: non-fast-forward (remote moved on) ---'
$other = Join-Path $tmp 'other clone'
& $g clone -q --branch folder-one $bare $other *> $null
Set-Content -LiteralPath (Join-Path $other 'z.txt') -Value 'remote change' -Encoding UTF8
& $g -C $other add -A *> $null
& $g -C $other commit -m 'remote change' *> $null
& $g -C $other push -q origin folder-one *> $null
Set-Content -LiteralPath (Join-Path $f1 'd.txt') -Value 'local change' -Encoding UTF8
$r8 = Invoke-FolderPush -Folder $f1 -Branch 'folder-one' -Remote $bare -OnLog { param($l,$t) Write-Host ("  [$l] $t") }
Write-Host ("  => " + $r8.Status + " | " + $r8.Message)

Write-Host ("TMP=" + $tmp)
