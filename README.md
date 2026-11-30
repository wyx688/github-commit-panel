# GitHub 提交面板

一个 Windows 小工具：把**多个文件夹一次性提交**到同一个 GitHub 仓库的**不同分支**。提交完窗口不关，随时可以再点一次。

![界面截图](界面截图.png)

## 适合谁

手上有好几个工程文件夹（代码、笔记、作业……），想各自备份到 GitHub，又不想每个都单独建仓库、单独点一遍提交。

## 为什么一个文件夹一个分支

GitHub 的分支是**整仓库的快照**，没有「子目录」的概念。所以这里让每个文件夹各自 `git init`，再推到同一个仓库的不同分支（新分支用 orphan 建，历史互不相干）：

    D:\projects\my-stm32\.git   --push-->  origin/stm32
    D:\projects\my-notes\.git  --push-->  origin/notes

好处：一个分支只装一个文件夹，互不覆盖；换电脑 `git clone -b stm32 仓库地址` 就能单独拿到那一份。

## 运行要求

- **Windows 10 / 11**。用的是系统自带的 PowerShell 5.1 + WPF，**不用装 Python / Node / .NET 之类的东西**。
- 装了 **Git for Windows**（https://git-scm.com/download/win ），安装时默认选项一路下一步即可。
- 第一次用之前，配一下 git 身份：

      git config --global user.name  "你的名字"
      git config --global user.email "你的邮箱"

  没配的话面板会提示「未配置 git 用户名/邮箱」。
- 面板左下角显示「git 就绪」说明环境没问题；显示「未找到 git」就是没装或没进 PATH。

## 快速开始

1. 拿到文件：`git clone` 本仓库，或在页面点 **Code → Download ZIP** 解压。
   > 从网上下载的 ZIP 解压出来的 .ps1 可能被 Windows 标记为「来自网络」，双击报「无法加载脚本」。解决办法二选一：右键 ZIP → 属性 → 勾「解除锁定」再解压；或解压后在该目录执行 `Get-ChildItem -Recurse *.ps1 | Unblock-File`。
2. 双击 **`启动提交面板.vbs`**（无黑框）。想看到控制台报错就双击 `提交面板.bat`。
3. 在 GitHub 上新建一个**空仓库**（不要勾 README / .gitignore），把地址 `https://github.com/你的用户名/仓库名.git` 填到窗口顶部，点「保存」。
4. 点「＋ 添加文件夹」多选（按住 Ctrl），或直接把文件夹**拖进窗口**，或复制路径后点「粘贴路径」。
5. 点 **「开始提交」**。第一次推送会弹一次 GitHub 登录窗口，登一次之后凭据存在 Windows 凭据管理器里，以后不再问。

## 界面

每个文件夹一行，可改分支名、可取消勾选；跑完每行的状态：

| 状态 | 意思 |
|---|---|
| 等待 | 还没跑 |
| 提交中 | 正在跑这一个 |
| 已推送（绿） | 有新改动，已提交并推送 |
| 无改动（黄） | 和远端一致，什么都没推 |
| 失败（红） | 看日志里的中文原因，改完点「重试失败项」 |
| 已取消（灰） | 被「停止」打断 |

其它按钮/操作：

- **在 GitHub 打开**：浏览器打开这个仓库页面。
- **使用说明**：面板里那份说明。
- **停止**：中断这一轮（正在跑的 git 命令会被杀掉）。
- **复制日志 / 清空**：日志可选中复制，也能一键复制全部。
- 双击某行、或点文件夹名字：在资源管理器里打开那个文件夹。
- Ctrl+Enter：开始提交。
- 关窗口时如果还在提交，会先确认一句。
- 重复双击启动器只会把已有窗口唤到前面（单实例），不会开两个。

面板会记住：仓库地址、文件夹清单、每行分支、勾选状态、窗口大小和位置（存在 `panel-state.json`，下次打开接着用）。

## 每次提交做了什么

校验分支名 → 处理 git 的 dubious ownership → 没有 `.git` 就 `git init` → `git add -A` → **真的有改动才 commit** → 远端有这个分支就先 `pull --rebase --autostash` → `push -u`；遇到 non-fast-forward 会自动再合并重试一次。

**不会** force push，**不会**删远端分支，**不会**动文件夹里的其它文件。

提交信息 = 你在「提交说明」里写的话 + 空行 + `auto: 2026-12-01 00:12:38`。

## 注意

- 只有内容真的变了才提交，不会刷空 commit；没变的显示「无改动」。
- 同一个分支尽量只在一台机器上写；真冲突了日志里会说明，手动处理一次即可。
- 别把编译产物传上去：在文件夹里放个 `.gitignore`，例如

      build/
      Debug/
      *.o
      *.bin

  GitHub 单文件 >50MB 会警告、>100MB 直接拒收。
- 分支名可以是中文，但网址里会被转义、不太好认，建议用英文/拼音，比如 `stm32`、`notes`。
- 日志同时写进 `logs\panel-yyyyMMdd.log`，出问题可以翻。

## 文件说明

| 文件 | 作用 |
|---|---|
| `启动提交面板.vbs` | **日常用这个**，双击打开面板（无控制台） |
| `提交面板.bat` | 同样的面板，但保留控制台（出错时看得到） |
| `commit-panel.ps1` | 面板本体（界面 + 逻辑） |
| `lib\RepoPush.ps1` | 推送引擎（可以单独 dot-source 调用） |
| `lib\FolderPicker.ps1` | 多选文件夹对话框（IFileOpenDialog COM） |
| `test\engine-test.ps1` | 引擎自测：本地建 bare 仓库跑 8 项流程 |
| `panel-state.json` / `repo-url.txt` / `logs\` | 运行时自动生成，不用管，已在 .gitignore 里 |

## 出问题时

面板日志里的常见报错已经翻译成中文建议：

| 日志里出现 | 怎么办 |
|---|---|
| 未找到 git | 装 Git for Windows，装完重开面板 |
| 未配置 git 用户名/邮箱 | `git config --global user.name "名字"` / `user.email "邮箱"` |
| 要登录 / Authentication failed | 第一次推送弹窗里登录；或检查 Windows 凭据管理器 |
| Repository not found | 仓库地址拼错，或者仓库没建、没权限 |
| 没有可提交的文件 | 文件夹是空的，或者内容全被 .gitignore 忽略了 |
| non-fast-forward | 面板会自动合并重试；再不行就手动 `git pull` 一次 |
| 中文路径乱码 | 用面板（内部统一 UTF-8），别用旧 cmd 窗口 |

## 许可

MIT，见 [LICENSE](LICENSE)。随便改、随便发，出问题不负责。
