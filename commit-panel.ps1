#requires -Version 5.1
<#
  commit-panel.ps1 —— GitHub 提交面板
  ------------------------------------------------------------------
  把多个文件夹分别提交到同一个 GitHub 仓库的不同分支，一次勾选、一次开跑，
  跑完不退出，可以接着改、接着再提交。

  平时双击「启动提交面板.vbs」（或「提交面板.bat」）即可，不用自己敲命令。
  也支持把文件夹直接拖到 vbs / 快捷方式图标上。
#>
[CmdletBinding()]
param(
    [string[]]$Add = @(),
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent $PSCommandPath)

$script:AppDir = Split-Path -Parent $PSCommandPath
. (Join-Path $script:AppDir 'lib\RepoPush.ps1')
. (Join-Path $script:AppDir 'lib\FolderPicker.ps1')

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml

$script:StatePath  = Join-Path $script:AppDir 'panel-state.json'
$script:RepoUrlPath = Join-Path $script:AppDir 'repo-url.txt'
$script:LogDir     = Join-Path $script:AppDir 'logs'
if (-not (Test-Path -LiteralPath $script:LogDir)) {
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
}
$script:LogFile = Join-Path $script:LogDir ('panel-' + (Get-Date -Format 'yyyyMMdd') + '.log')

# --------------------------------------------------------------- 数据模型

$rowCode = @'
using System.ComponentModel;

public class FolderRow : INotifyPropertyChanged
{
    private string _path = "";
    private string _name = "";
    private string _branch = "";
    private string _status = "wait";
    private string _detail = "";
    private bool _on = true;

    public event PropertyChangedEventHandler PropertyChanged;

    private void Raise(string n)
    {
        PropertyChangedEventHandler h = PropertyChanged;
        if (h != null) h(this, new PropertyChangedEventArgs(n));
    }

    public string Path { get { return _path; } set { _path = value; Raise("Path"); } }
    public string Name { get { return _name; } set { _name = value; Raise("Name"); } }
    public string Branch { get { return _branch; } set { _branch = value; Raise("Branch"); } }
    public bool IsChecked { get { return _on; } set { _on = value; Raise("IsChecked"); } }
    public string Detail { get { return _detail; } set { _detail = value; Raise("Detail"); } }

    public string Status
    {
        get { return _status; }
        set { _status = value; Raise("Status"); Raise("StatusText"); }
    }

    public string StatusText
    {
        get
        {
            switch (_status)
            {
                case "run": return "提交中";
                case "ok": return "已推送";
                case "nochange": return "无改动";
                case "fail": return "失败";
                case "cancel": return "已取消";
                default: return "等待";
            }
        }
    }
}
'@

if (-not ('FolderRow' -as [type])) {
    Add-Type -TypeDefinition $rowCode -ReferencedAssemblies @('System.dll') -ErrorAction Stop
}

function Brush([string]$hex) {
    return (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($hex)))
}

$script:Rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[FolderRow]'
$script:Running = $false
$script:Sync = $null
$script:RunPs = $null
$script:RunRs = $null
$script:RunHandle = $null
$script:Total = 0
$script:Done = 0
$script:OkCount = 0
$script:NoChangeCount = 0
$script:FailCount = 0
$script:CancelCount = 0
$script:LastRunText = ''
$script:State = $null

$script:Runner = @'
param($Jobs, $Remote, $Queue, $Cancel, $EnginePath)
$ErrorActionPreference = 'Continue'
. $EnginePath
foreach ($j in $Jobs) {
    if ($Cancel['Stop'] -eq $true) { break }
    $Queue.Enqueue([pscustomobject]@{ Kind = 'setstatus'; Index = [int]$j.Index; Status = 'run' })
    $idx = [int]$j.Index
    $cb = { param($level, $text) $Queue.Enqueue([pscustomobject]@{ Kind = 'log'; Index = $idx; Level = $level; Text = $text }) }
    $res = Invoke-FolderPush -Folder $j.Path -Branch $j.Branch -Remote $Remote -Note $j.Note -OnLog $cb -Cancel $Cancel
    $Queue.Enqueue([pscustomobject]@{
        Kind    = 'result'
        Index   = $idx
        Status  = [string]$res.Status
        Message = [string]$res.Message
        Elapsed = [double]$res.Elapsed.TotalSeconds
    })
}
$Queue.Enqueue([pscustomobject]@{ Kind = 'done'; Cancelled = ($Cancel['Stop'] -eq $true) })
'@

# --------------------------------------------------------------- 界面

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GitHub 提交面板"
        Width="1060" Height="780" MinWidth="900" MinHeight="640"
        Background="#0D1117" Foreground="#E6EDF3"
        FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="13"
        WindowStartupLocation="CenterScreen"
        AllowDrop="True" UseLayoutRounding="True" SnapsToDevicePixels="True">

  <Window.Resources>

    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="#E6EDF3"/>
      <Setter Property="Background" Value="#21262D"/>
      <Setter Property="BorderBrush" Value="#30363D"/>
      <Setter Property="Padding" Value="13,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#2D333B"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#373E47"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
                <Setter Property="Cursor" Value="Arrow"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BtnPrimary" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Background" Value="#238636"/>
      <Setter Property="BorderBrush" Value="#2EA043"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>

    <Style x:Key="BtnGhost" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Foreground" Value="#8B949E"/>
      <Setter Property="Padding" Value="9,4"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>

    <Style x:Key="Tb" TargetType="TextBox">
      <Setter Property="Background" Value="#0D1117"/>
      <Setter Property="Foreground" Value="#E6EDF3"/>
      <Setter Property="CaretBrush" Value="#E6EDF3"/>
      <Setter Property="BorderBrush" Value="#30363D"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="8,6"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="SelectionBrush" Value="#2F81F7"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="6">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#2F81F7"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="RowItem" TargetType="ListBoxItem">
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="bd" Background="Transparent" CornerRadius="7">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#161B22"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1C2430"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Muted" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#8B949E"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>

  </Window.Resources>

  <Grid Margin="18,16,18,14">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="3*" MinHeight="150"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="2*" MinHeight="110"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- 标题 -->
    <Grid Grid.Row="0" Margin="0,0,0,14">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" VerticalAlignment="Center">
        <TextBlock Text="GitHub 提交面板" FontSize="21" FontWeight="SemiBold" Foreground="#E6EDF3"/>
        <TextBlock Text="一个文件夹 = 一个分支；可以一次勾选多个一起提交，提交完不会关闭，随时可以再提交。"
                   Style="{StaticResource Muted}" Margin="0,4,0,0"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
        <Button x:Name="OpenRepoBtn" Content="在 GitHub 上打开" Style="{StaticResource Btn}" Margin="0,0,8,0"/>
        <Button x:Name="HelpBtn" Content="使用说明" Style="{StaticResource Btn}"/>
      </StackPanel>
    </Grid>

    <!-- 仓库地址 -->
    <Border Grid.Row="1" Background="#161B22" BorderBrush="#30363D" BorderThickness="1"
            CornerRadius="8" Padding="12,10" Margin="0,0,0,12">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库地址" Foreground="#8B949E"
                   VerticalAlignment="Center" Margin="0,0,10,0"/>
        <TextBox x:Name="RemoteBox" Grid.Row="0" Grid.Column="1" Style="{StaticResource Tb}"
                 VerticalContentAlignment="Center" FontFamily="Consolas, Microsoft YaHei UI"/>
        <Button x:Name="SaveBtn" Grid.Row="0" Grid.Column="2" Content="保存"
                Style="{StaticResource Btn}" Margin="10,0,0,0"/>
        <TextBlock Grid.Row="1" Grid.Column="1" Margin="2,5,0,0" FontSize="11" Foreground="#6E7681"
                   Text="例：https://github.com/你的用户名/你的仓库.git —— 所有文件夹都会提交到这个仓库的不同分支里。"/>
      </Grid>
    </Border>

    <!-- 工具栏 -->
    <Grid Grid.Row="2" Margin="0,0,0,8">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" Orientation="Horizontal">
        <Button x:Name="AddBtn" Content="＋ 添加文件夹" Style="{StaticResource BtnPrimary}" Margin="0,0,8,0"/>
        <Button x:Name="PasteBtn" Content="粘贴路径" Style="{StaticResource Btn}" Margin="0,0,8,0"/>
        <Button x:Name="RemoveBtn" Content="移除选中" Style="{StaticResource Btn}" Margin="0,0,8,0"/>
        <Button x:Name="ClearBtn" Content="清空列表" Style="{StaticResource Btn}"/>
      </StackPanel>
      <TextBlock x:Name="CountText" Grid.Column="1" Style="{StaticResource Muted}"
                 VerticalAlignment="Center" Text="0 个文件夹"/>
    </Grid>

    <!-- 文件夹列表 -->
    <Border Grid.Row="3" Background="#0D1117" BorderBrush="#30363D" BorderThickness="1"
            CornerRadius="8" Padding="8,6">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="4,0,4,4">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="28"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="200"/>
            <ColumnDefinition Width="86"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="1" Text="文件夹（拖进来也行，双击打开）" Style="{StaticResource Muted}" FontSize="11"/>
          <TextBlock Grid.Column="2" Text="分支" Style="{StaticResource Muted}" FontSize="11" Margin="4,0,0,0"/>
          <TextBlock Grid.Column="3" Text="状态" Style="{StaticResource Muted}" FontSize="11"
                     HorizontalAlignment="Right" Margin="0,0,10,0"/>
        </Grid>

        <ListBox x:Name="FolderList" Grid.Row="1" Background="Transparent" BorderThickness="0"
                 ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 ItemContainerStyle="{StaticResource RowItem}"
                 SelectionMode="Extended">
          <ListBox.ItemTemplate>
            <DataTemplate>
              <Border x:Name="rowBg" Background="#161B22" BorderBrush="#30363D" BorderThickness="1"
                      CornerRadius="6" Padding="10,8" Margin="2,2,2,6" ToolTip="{Binding Detail}">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="28"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="200"/>
                    <ColumnDefinition Width="86"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox Grid.Column="0" IsChecked="{Binding IsChecked, Mode=TwoWay}"
                            VerticalAlignment="Center" HorizontalAlignment="Center"/>
                  <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="2,0,12,0">
                    <TextBlock Text="{Binding Name}" FontWeight="SemiBold" Foreground="#E6EDF3"
                               TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Path}" FontSize="11" Foreground="#6E7681"
                               TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                  </StackPanel>
                  <TextBox Grid.Column="2" Style="{StaticResource Tb}" Padding="7,4" FontSize="12"
                           FontFamily="Consolas, Microsoft YaHei UI"
                           Text="{Binding Branch, Mode=TwoWay, UpdateSourceTrigger=LostFocus}"
                           VerticalAlignment="Center"/>
                  <Border x:Name="pill" Grid.Column="3" Background="#21262D" CornerRadius="10"
                          Padding="9,3" HorizontalAlignment="Right" VerticalAlignment="Center">
                    <TextBlock x:Name="pillText" Text="{Binding StatusText}" FontSize="11"
                               Foreground="#8B949E" HorizontalAlignment="Center"/>
                  </Border>
                </Grid>
              </Border>
              <DataTemplate.Triggers>
                <DataTrigger Binding="{Binding Status}" Value="run">
                  <Setter TargetName="pill" Property="Background" Value="#1F3A5F"/>
                  <Setter TargetName="pillText" Property="Foreground" Value="#79C0FF"/>
                  <Setter TargetName="rowBg" Property="BorderBrush" Value="#2F81F7"/>
                </DataTrigger>
                <DataTrigger Binding="{Binding Status}" Value="ok">
                  <Setter TargetName="pill" Property="Background" Value="#1B4721"/>
                  <Setter TargetName="pillText" Property="Foreground" Value="#56D364"/>
                </DataTrigger>
                <DataTrigger Binding="{Binding Status}" Value="nochange">
                  <Setter TargetName="pill" Property="Background" Value="#2B2413"/>
                  <Setter TargetName="pillText" Property="Foreground" Value="#D29922"/>
                </DataTrigger>
                <DataTrigger Binding="{Binding Status}" Value="fail">
                  <Setter TargetName="pill" Property="Background" Value="#4A1E1E"/>
                  <Setter TargetName="pillText" Property="Foreground" Value="#FF7B72"/>
                  <Setter TargetName="rowBg" Property="BorderBrush" Value="#6E2A2A"/>
                </DataTrigger>
                <DataTrigger Binding="{Binding Status}" Value="cancel">
                  <Setter TargetName="pill" Property="Background" Value="#30363D"/>
                  <Setter TargetName="pillText" Property="Foreground" Value="#8B949E"/>
                </DataTrigger>
                <DataTrigger Binding="{Binding IsChecked}" Value="False">
                  <Setter TargetName="rowBg" Property="Opacity" Value="0.55"/>
                </DataTrigger>
              </DataTemplate.Triggers>
            </DataTemplate>
          </ListBox.ItemTemplate>
        </ListBox>

        <Border x:Name="EmptyHint" Grid.Row="1" Background="Transparent" IsHitTestVisible="False"
                Margin="4,4,4,4" Visibility="Collapsed">
          <Border BorderBrush="#30363D" BorderThickness="1" CornerRadius="8" Background="#0F151C">
            <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center">
              <TextBlock Text="把文件夹拖到这里" FontSize="15" Foreground="#8B949E"
                         HorizontalAlignment="Center"/>
              <TextBlock Text="或者点左上角的「＋ 添加文件夹」（按住 Ctrl 可以多选）"
                         FontSize="12" Foreground="#6E7681" Margin="0,6,0,0" HorizontalAlignment="Center"/>
            </StackPanel>
          </Border>
        </Border>
      </Grid>
    </Border>

    <!-- 提交说明 -->
    <Grid Grid.Row="4" Margin="0,10,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <TextBlock Grid.Column="0" Text="提交说明" Foreground="#8B949E" VerticalAlignment="Center"
                 Margin="0,0,10,0"/>
      <TextBox x:Name="NoteBox" Grid.Column="1" Style="{StaticResource Tb}" VerticalContentAlignment="Center"/>
    </Grid>

    <!-- 操作行 -->
    <Grid Grid.Row="5" Margin="0,12,0,10">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" Orientation="Horizontal">
        <Button x:Name="StartBtn" Content="开始提交" Style="{StaticResource BtnPrimary}"
                Padding="24,9" FontSize="14" Margin="0,0,8,0"/>
        <Button x:Name="RetryBtn" Content="重试失败项" Style="{StaticResource Btn}" Margin="0,0,8,0"/>
        <Button x:Name="StopBtn" Content="停止" Style="{StaticResource Btn}"/>
      </StackPanel>
      <ProgressBar x:Name="Progress" Grid.Column="1" Height="6" VerticalAlignment="Center"
                   Margin="16,0" Background="#21262D" Foreground="#2F81F7" BorderThickness="0"
                   Minimum="0" Maximum="1" Value="0"/>
      <TextBlock x:Name="ActionText" Grid.Column="2" Style="{StaticResource Muted}"
                 VerticalAlignment="Center" Text="准备就绪" MinWidth="150" TextAlignment="Right"/>
    </Grid>

    <!-- 日志 -->
    <Border Grid.Row="6" Background="#161B22" BorderBrush="#30363D" BorderThickness="1"
            CornerRadius="8" Padding="10,8">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid Grid.Row="0" Margin="0,0,0,6">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" Text="运行日志" Foreground="#8B949E" FontSize="12" VerticalAlignment="Center"/>
          <StackPanel Grid.Column="1" Orientation="Horizontal">
            <Button x:Name="CopyLogBtn" Content="复制日志" Style="{StaticResource BtnGhost}"/>
            <Button x:Name="ClearLogBtn" Content="清空" Style="{StaticResource BtnGhost}"/>
          </StackPanel>
        </Grid>
        <RichTextBox x:Name="LogBox" Grid.Row="1" IsReadOnly="True" BorderThickness="0"
                     Background="#0D1117" Foreground="#C9D1D9"
                     FontFamily="Consolas, Microsoft YaHei UI" FontSize="12"
                     VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                     Padding="8,6"/>
      </Grid>
    </Border>

    <!-- 状态栏 -->
    <Grid Grid.Row="7" Margin="2,10,2,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" Orientation="Horizontal">
        <TextBlock x:Name="GitText" Style="{StaticResource Muted}" FontSize="11"/>
        <TextBlock x:Name="HostText" Style="{StaticResource Muted}" FontSize="11" Margin="14,0,0,0"/>
      </StackPanel>
      <TextBlock x:Name="LastRunText" Grid.Column="1" Style="{StaticResource Muted}" FontSize="11"
                 TextAlignment="Right"/>
    </Grid>

    <!-- 拖拽提示遮罩 -->
    <Border x:Name="DropHint" Grid.RowSpan="8" Background="#0D1117" Opacity="0.92"
            BorderBrush="#2F81F7" BorderThickness="2" CornerRadius="10"
            Visibility="Collapsed" IsHitTestVisible="False">
      <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center">
        <TextBlock Text="松手即可添加这些文件夹" FontSize="20" Foreground="#58A6FF" HorizontalAlignment="Center"/>
        <TextBlock Text="会自动给每个文件夹分配一个分支名，可以在列表里改"
                   FontSize="13" Foreground="#8B949E" Margin="0,8,0,0" HorizontalAlignment="Center"/>
      </StackPanel>
    </Border>

  </Grid>
</Window>
'@

$script:Win = [Windows.Markup.XamlReader]::Parse($xaml)

$script:RemoteBox   = $script:Win.FindName('RemoteBox')
$script:SaveBtn     = $script:Win.FindName('SaveBtn')
$script:OpenRepoBtn = $script:Win.FindName('OpenRepoBtn')
$script:HelpBtn     = $script:Win.FindName('HelpBtn')
$script:AddBtn      = $script:Win.FindName('AddBtn')
$script:PasteBtn    = $script:Win.FindName('PasteBtn')
$script:RemoveBtn   = $script:Win.FindName('RemoveBtn')
$script:ClearBtn    = $script:Win.FindName('ClearBtn')
$script:CountText   = $script:Win.FindName('CountText')
$script:FolderList  = $script:Win.FindName('FolderList')
$script:EmptyHint   = $script:Win.FindName('EmptyHint')
$script:NoteBox     = $script:Win.FindName('NoteBox')
$script:StartBtn    = $script:Win.FindName('StartBtn')
$script:RetryBtn    = $script:Win.FindName('RetryBtn')
$script:StopBtn     = $script:Win.FindName('StopBtn')
$script:Progress    = $script:Win.FindName('Progress')
$script:ActionText  = $script:Win.FindName('ActionText')
$script:LogBox      = $script:Win.FindName('LogBox')
$script:CopyLogBtn  = $script:Win.FindName('CopyLogBtn')
$script:ClearLogBtn = $script:Win.FindName('ClearLogBtn')
$script:GitText     = $script:Win.FindName('GitText')
$script:HostText    = $script:Win.FindName('HostText')
$script:LastRunCtl  = $script:Win.FindName('LastRunText')
$script:DropHint    = $script:Win.FindName('DropHint')

$script:FolderList.ItemsSource = $script:Rows
$script:LogBox.Document.Blocks.Clear()

# --------------------------------------------------------------- 小工具

function Get-WebUrl([string]$remote) {
    $r = ("$remote").Trim()
    if (-not $r) { return '' }
    if ($r -match '^git@([^:]+):(.+)$') {
        $host = $Matches[1]
        $path = $Matches[2] -replace '\.git$', ''
        return ('https://' + $host + '/' + $path)
    }
    if ($r -match '^(https?://.+)$') {
        return ($Matches[1] -replace '\.git$', '')
    }
    return ''
}

function Update-Count {
    $n = $script:Rows.Count
    $script:CountText.Text = ('共 ' + $n + ' 个文件夹')
    if ($n -eq 0) { $script:EmptyHint.Visibility = 'Visible' } else { $script:EmptyHint.Visibility = 'Collapsed' }
}

function Get-DefaultBranch([string]$name) {
    $b = $name -replace '\s+', '-'
    $b = $b -replace '[~^:?*\[\]\\]', ''
    $b = $b -replace '\.\.', '.'
    $b = $b -replace '-{2,}', '-'
    $b = $b.Trim('-', '.', '/')
    if (-not $b) { $b = 'folder' }
    if ($b.Length -gt 60) { $b = $b.Substring(0, 60) }
    return $b
}

function Get-UniqueBranch([string]$baseName) {
    $taken = @{}
    foreach ($r in $script:Rows) { $taken[(([string]$r.Branch).ToLowerInvariant())] = $true }
    $c = $baseName
    $n = 2
    while ($taken.ContainsKey($c.ToLowerInvariant())) {
        $c = $baseName + '-' + $n
        $n = $n + 1
    }
    return $c
}

function New-Row([string]$path, [string]$branch, [bool]$checked) {
    $full = $path
    try { $full = (Get-Item -LiteralPath $path).FullName } catch { }
    $name = Split-Path -Leaf $full
    if ([string]::IsNullOrWhiteSpace($branch)) {
        $branch = Get-UniqueBranch (Get-DefaultBranch $name)
    }
    $r = New-Object FolderRow
    $r.Path = $full
    $r.Name = $name
    $r.Branch = $branch
    $r.IsChecked = $checked
    $r.Status = 'wait'
    return $r
}

# --------------------------------------------------------------- 日志

function Add-Log([string]$level, [string]$text, [int]$rowIndex = -1) {
    $palette = @{ info = '#C9D1D9'; ok = '#3FB950'; warn = '#D29922'; error = '#F85149' }
    $c = $palette[$level]
    if (-not $c) { $c = '#C9D1D9' }

    $para = New-Object System.Windows.Documents.Paragraph
    $para.Margin = New-Object System.Windows.Thickness 0, 0, 0, 3
    $para.LineHeight = 19

    $stamp = New-Object System.Windows.Documents.Run -ArgumentList (('[' + (Get-Date -Format 'HH:mm:ss') + ']  '))
    $stamp.Foreground = (Brush '#5A6371')
    $stamp.FontSize = 11
    [void]$para.Inlines.Add($stamp)

    if ($rowIndex -ge 0 -and $rowIndex -lt $script:Rows.Count) {
        $nm = New-Object System.Windows.Documents.Run -ArgumentList (([string]$script:Rows[$rowIndex].Name) + '  ·  ')
        $nm.Foreground = (Brush '#58A6FF')
        $nm.FontWeight = 'SemiBold'
        [void]$para.Inlines.Add($nm)
    }

    $body = New-Object System.Windows.Documents.Run -ArgumentList ("$text")
    $body.Foreground = (Brush $c)
    [void]$para.Inlines.Add($body)

    [void]$script:LogBox.Document.Blocks.Add($para)

    $blocks = $script:LogBox.Document.Blocks
    while ($blocks.Count -gt 900) {
        $blocks.Remove($blocks.FirstBlock)
    }
    $script:LogBox.ScrollToEnd()

    try {
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  [' + $level + ']  ' + ("$text") + [Environment]::NewLine
        [System.IO.File]::AppendAllText($script:LogFile, $line, (New-Object System.Text.UTF8Encoding($true)))
    }
    catch { }
}

# --------------------------------------------------------------- 状态 / 保存

function Save-State {
    try {
        $folders = New-Object System.Collections.ArrayList
        foreach ($r in $script:Rows) {
            [void]$folders.Add([pscustomobject]@{
                Path      = [string]$r.Path
                Branch    = [string]$r.Branch
                IsChecked = [bool]$r.IsChecked
            })
        }
        $w = 1060
        $h = 780
        $l = 750
        $t = 300
        $maxed = $false
        try {
            $maxed = ($script:Win.WindowState -eq [System.Windows.WindowState]::Maximized)
            if ($maxed) {
                $rb = $script:Win.RestoreBounds
                $w = [int][math]::Round($rb.Width); $h = [int][math]::Round($rb.Height)
                $l = [int][math]::Round($rb.Left); $t = [int][math]::Round($rb.Top)
            }
            else {
                $w = [int][math]::Round($script:Win.Width); $h = [int][math]::Round($script:Win.Height)
                $l = [int][math]::Round($script:Win.Left); $t = [int][math]::Round($script:Win.Top)
            }
        }
        catch { }
        $obj = [pscustomobject]@{
            Remote    = ([string]$script:RemoteBox.Text).Trim()
            Note      = [string]$script:NoteBox.Text
            Folders   = $folders.ToArray()
            Window    = [pscustomobject]@{ Width = $w; Height = $h; Left = $l; Top = $t; Maximized = $maxed }
            LastRun   = [string]$script:LastRunSummary
        }
        $json = $obj | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($script:StatePath, $json, (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { }
}

function Save-Remote {
    $remote = ([string]$script:RemoteBox.Text).Trim()
    $script:RemoteBox.Text = $remote
    try {
        [System.IO.File]::WriteAllText($script:RepoUrlPath, $remote, (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { }
    Save-State
    Update-HostText
    if ($remote) { Add-Log 'ok' ('仓库地址已保存：' + $remote) } else { Add-Log 'warn' '仓库地址是空的，保存了个寂寞。' }
}

function Update-HostText {
    $remote = ([string]$script:RemoteBox.Text).Trim()
    $web = Get-WebUrl $remote
    if ($web) {
        $script:HostText.Text = '目标：' + $web
    }
    elseif ($remote) {
        $script:HostText.Text = '目标：' + $remote
    }
    else {
        $script:HostText.Text = '目标：还没有填仓库地址'
    }
}

# --------------------------------------------------------------- 增删文件夹

function Add-Paths([object[]]$paths) {
    if ($script:Running) { Add-Log 'warn' '正在提交，等这一轮跑完再加。'; return }
    $added = 0
    $dup = 0
    $bad = 0
    foreach ($p in @($paths)) {
        if ($null -eq $p) { continue }
        $t = ([string]$p).Trim().Trim('"')
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        if (-not (Test-Path -LiteralPath $t -PathType Container)) {
            if (Test-Path -LiteralPath $t -PathType Leaf) {
                $parent = [System.IO.Path]::GetDirectoryName($t)
                if ($parent -and (Test-Path -LiteralPath $parent -PathType Container)) {
                    Add-Log 'info' ('这个是文件，换成它所在的文件夹：' + $parent)
                    $t = $parent
                }
                else { $bad = $bad + 1; continue }
            }
            else { $bad = $bad + 1; continue }
        }
        $full = (Get-Item -LiteralPath $t).FullName
        $exists = $false
        foreach ($r in $script:Rows) {
            if (([string]$r.Path) -eq $full) { $exists = $true; break }
        }
        if ($exists) { $dup = $dup + 1; continue }
        [void]$script:Rows.Add((New-Row $full '' $true))
        $added = $added + 1
    }
    Update-Count
    Save-State
    if ($added -gt 0) { Add-Log 'ok' ('已添加 ' + $added + ' 个文件夹。') }
    if ($dup -gt 0) { Add-Log 'info' ('有 ' + $dup + ' 个已经在列表里了，跳过。') }
    if ($bad -gt 0) { Add-Log 'warn' ('有 ' + $bad + ' 个不是有效的文件夹路径，跳过。') }
}

function Remove-SelectedRows {
    if ($script:Running) { return }
    $sel = @($script:FolderList.SelectedItems)
    if ($sel.Count -eq 0) { Add-Log 'info' '先在列表里选中要移除的文件夹（按住 Ctrl 可以多选）。'; return }
    foreach ($r in $sel) { [void]$script:Rows.Remove($r) }
    Update-Count
    Save-State
    Add-Log 'ok' ('已移除 ' + $sel.Count + ' 个。')
}

# --------------------------------------------------------------- 运行状态

function Set-RowStatus([int]$i, [string]$status, [string]$detail) {
    if ($i -lt 0 -or $i -ge $script:Rows.Count) { return }
    $r = $script:Rows[$i]
    $r.Status = $status
    if ($detail) { $r.Detail = $detail }
}

function Convert-Status([string]$s) {
    switch ($s) {
        'success' { return 'ok' }
        'nochange' { return 'nochange' }
        'cancelled' { return 'cancel' }
        default { return 'fail' }
    }
}

function Set-Running([bool]$on) {
    $script:Running = $on
    $script:StartBtn.IsEnabled = -not $on
    $script:RetryBtn.IsEnabled = -not $on
    $script:StopBtn.IsEnabled = $on
    $script:AddBtn.IsEnabled = -not $on
    $script:PasteBtn.IsEnabled = -not $on
    $script:ClearBtn.IsEnabled = -not $on
    $script:RemoteBox.IsEnabled = -not $on
    $script:SaveBtn.IsEnabled = -not $on
    $script:OpenRepoBtn.IsEnabled = -not $on
    $script:NoteBox.IsEnabled = -not $on
    $script:FolderList.IsHitTestVisible = -not $on
    if ($on) {
        $script:RemoveBtn.IsEnabled = $false
    }
    else {
        $script:RemoveBtn.IsEnabled = ($script:FolderList.SelectedItems.Count -gt 0)
    }
    $script:Win.Cursor = if ($on) { [System.Windows.Input.Cursors]::AppStarting } else { [System.Windows.Input.Cursors]::Arrow }
}

# --------------------------------------------------------------- 提交

function Start-Run([string]$mode) {
    if ($script:Running) { return }

    $remote = ([string]$script:RemoteBox.Text).Trim()
    if (-not $remote) {
        Add-Log 'error' '先把仓库地址填上：形如 https://github.com/用户名/仓库名.git'
        $script:RemoteBox.Focus() | Out-Null
        return
    }

    $targets = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $script:Rows.Count; $i++) {
        $r = $script:Rows[$i]
        if (-not $r.IsChecked) { continue }
        if ($mode -eq 'failed' -and -not ($r.Status -eq 'fail' -or $r.Status -eq 'cancel')) { continue }
        [void]$targets.Add([pscustomobject]@{ Index = $i; Row = $r })
    }

    if ($targets.Count -eq 0) {
        if ($mode -eq 'failed') { Add-Log 'warn' '没有失败的文件夹需要重试。' }
        else { Add-Log 'warn' '还没有勾选任何文件夹：勾上要提交的那些。' }
        return
    }

    $taken = @{}
    $conflict = New-Object System.Collections.ArrayList
    foreach ($t in $targets) {
        $b = ([string]$t.Row.Branch).Trim()
        if (-not $b) {
            Add-Log 'error' ('「' + $t.Row.Name + '」的分支名是空的，填一个再提交。')
            return
        }
        $k = $b.ToLowerInvariant()
        if ($taken.ContainsKey($k)) { [void]$conflict.Add(($t.Row.Name + ' → ' + $b)) }
        else { $taken[$k] = $true }
    }
    if ($conflict.Count -gt 0) {
        Add-Log 'error' ('这些文件夹用了同一个分支，提交会互相覆盖，先改分支名：' + ($conflict -join '，'))
        return
    }

    $note = ([string]$script:NoteBox.Text).Trim()
    $jobs = New-Object System.Collections.ArrayList
    foreach ($t in $targets) {
        [void]$jobs.Add([pscustomobject]@{
            Index  = [int]$t.Index
            Path   = [string]$t.Row.Path
            Branch = ([string]$t.Row.Branch).Trim()
            Note   = $note
        })
        Set-RowStatus $t.Index 'wait' ''
    }

    $script:Total = $jobs.Count
    $script:Done = 0
    $script:OkCount = 0
    $script:NoChangeCount = 0
    $script:FailCount = 0
    $script:CancelCount = 0
    $script:Progress.Maximum = [double]$script:Total
    $script:Progress.Value = 0
    $script:ActionText.Text = ('0 / ' + $script:Total)

    Set-Running $true
    $script:Sync = @{
        Queue  = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
        Cancel = [hashtable]::Synchronized(@{ Stop = $false })
    }

    Add-Log 'info' ('开始提交 ' + $script:Total + ' 个文件夹…')

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::STA
    $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $rs.Open()

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:Runner)
    [void]$ps.AddParameter('Jobs', $jobs.ToArray())
    [void]$ps.AddParameter('Remote', $remote)
    [void]$ps.AddParameter('Queue', $script:Sync.Queue)
    [void]$ps.AddParameter('Cancel', $script:Sync.Cancel)
    [void]$ps.AddParameter('EnginePath', (Join-Path $script:AppDir 'lib\RepoPush.ps1'))

    $script:RunPs = $ps
    $script:RunRs = $rs
    try {
        $script:RunHandle = $ps.BeginInvoke()
    }
    catch {
        Add-Log 'error' ('启动提交任务失败：' + $_.Exception.Message)
        $script:RunPs = $null
        $script:RunRs = $null
        $script:Sync = $null
        Set-Running $false
    }
}

function Drain-Queue {
    if (-not $script:Sync) { return }
    $q = $script:Sync.Queue
    $item = $null
    while ($q.TryDequeue([ref]$item)) {
        switch ([string]$item.Kind) {
            'log' {
                Add-Log ([string]$item.Level) ([string]$item.Text) ([int]$item.Index)
            }
            'setstatus' {
                Set-RowStatus ([int]$item.Index) 'run' ''
                $script:ActionText.Text = ('提交中 ' + ($script:Done + 1) + ' / ' + $script:Total + '：' + [string]$script:Rows[[int]$item.Index].Name)
            }
            'result' {
                $st = Convert-Status ([string]$item.Status)
                $secs = [int][math]::Round([double]$item.Elapsed)
                $detail = ([string]$item.Message) + '（' + $secs + ' 秒）'
                Set-RowStatus ([int]$item.Index) $st $detail
                $script:Done = $script:Done + 1
                switch ($st) {
                    'ok' { $script:OkCount = $script:OkCount + 1 }
                    'nochange' { $script:NoChangeCount = $script:NoChangeCount + 1 }
                    'cancel' { $script:CancelCount = $script:CancelCount + 1 }
                    default { $script:FailCount = $script:FailCount + 1 }
                }
                $script:Progress.Value = [double]$script:Done
                $script:ActionText.Text = ($script:Done.ToString() + ' / ' + $script:Total)
            }
            'done' {
                Finish-Run ([bool]$item.Cancelled)
            }
        }
        $item = $null
    }
}

function Finish-Run([bool]$cancelled) {
    try { if ($script:RunPs -and $script:RunHandle) { $null = $script:RunPs.EndInvoke($script:RunHandle) } } catch { }
    try { if ($script:RunPs) { $script:RunPs.Dispose() } } catch { }
    try { if ($script:RunRs) { $script:RunRs.Close(); $script:RunRs.Dispose() } } catch { }

    $script:RunPs = $null
    $script:RunRs = $null
    $script:RunHandle = $null
    $script:Sync = $null

    $parts = New-Object System.Collections.ArrayList
    if ($script:OkCount -gt 0) { [void]$parts.Add('成功 ' + $script:OkCount) }
    if ($script:NoChangeCount -gt 0) { [void]$parts.Add('无改动 ' + $script:NoChangeCount) }
    if ($script:FailCount -gt 0) { [void]$parts.Add('失败 ' + $script:FailCount) }
    if ($script:CancelCount -gt 0) { [void]$parts.Add('取消 ' + $script:CancelCount) }
    $summary = $parts -join '，'
    if (-not $summary) { $summary = '没有执行任何文件夹' }

    $stamp = Get-Date -Format 'MM-dd HH:mm'
    $script:LastRunSummary = $stamp + '  ' + $summary
    $script:LastRunCtl.Text = $script:LastRunSummary

    if ($cancelled) { Add-Log 'warn' ('已停止：' + $summary) }
    elseif ($script:FailCount -gt 0) { Add-Log 'error' ('这一轮结束了：' + $summary + '。可以改完再点「重试失败项」。') }
    else { Add-Log 'ok' ('这一轮结束了：' + $summary + '。窗口不关，随时可以再提交。') }

    $script:ActionText.Text = '准备就绪'
    try {
        $script:Progress.Value = 0
        if ($script:Total -gt 0) { $script:Progress.Maximum = [double]$script:Total }
    }
    catch { }
    Set-Running $false
    Save-State
}

# --------------------------------------------------------------- 界面动作

function Open-RepoWeb {
    $remote = ([string]$script:RemoteBox.Text).Trim()
    if (-not $remote) { Add-Log 'warn' '还没有填仓库地址。'; return }
    $web = Get-WebUrl $remote
    if (-not $web) { Add-Log 'warn' '这个地址不是 http(s) 或 git@ 形式，没法直接用浏览器打开。'; return }
    try { Start-Process $web | Out-Null }
    catch { Add-Log 'error' ('打不开浏览器：' + $_.Exception.Message) }
}

function Show-Help {
    $w = New-Object System.Windows.Window
    $w.Title = '使用说明'
    $w.Width = 660
    $w.Height = 580
    $w.Background = (Brush '#0D1117')
    $w.Foreground = (Brush '#E6EDF3')
    $w.FontFamily = 'Microsoft YaHei UI'
    $w.WindowStartupLocation = 'CenterOwner'
    try { $w.Owner = $script:Win } catch { }

    $sv = New-Object System.Windows.Controls.ScrollViewer
    $sv.Margin = New-Object System.Windows.Thickness 20
    $sv.VerticalScrollBarVisibility = 'Auto'

    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.TextWrapping = 'Wrap'
    $tb.LineHeight = 24
    $tb.Foreground = (Brush '#C9D1D9')
    $tb.Text = @'
最省事的用法
0. 电脑上先装好 Git for Windows（面板左下角显示「git 就绪」就说明没问题）。
1. 第一次用：把仓库地址填到最上面那一栏，点「保存」。
2. 点「＋ 添加文件夹」，按住 Ctrl 选中多个文件夹；也可以直接从资源管理器把文件夹拖进窗口。
3. 每个文件夹会自动分配一个分支名（就是文件夹名），想改就直接在列表里改。
4. 点「开始提交」。全部跑完窗口不会关，改了文件再点一次就行。

关于分支
- 一个文件夹 = 一个分支。同一个仓库里，不同文件夹放在不同分支上，互不覆盖。
- 两个文件夹不能用同一个分支，否则会互相覆盖（点开始提交时会拦下来提醒你）。
- 分支可以是中文，但不能有空格、~ ^ : ? * [ \ 这些字符。

状态说明
- 等待：还没跑。
- 提交中：正在跑这一个。
- 已推送：这次有改动，已经提交并推送到 GitHub。
- 无改动：文件夹里没有变化，只确认了一下远端是最新的。
- 失败：看日志里的红字，一般有中文提示；改完点「重试失败项」只重跑失败的。
- 已取消：中途点了「停止」。

这个窗口自己会记住
- 仓库地址、文件夹清单、每个文件夹的分支名、勾选状态、窗口大小都会自动保存。
- 文件夹被删掉/改名后，重新添加一次就好，旧条目点「移除选中」删掉。

第一次提交要登录
- 第一次推送到 GitHub 会弹出登录窗口（GitHub 的 Git Credential Manager），登一次以后就不用再登。
- 如果弹窗没出来、日志里提示需要登录：再点一次「开始提交」，通常会重新弹。

出问题看哪里
- 下面的「运行日志」有每一步的说明，红字是错误，黄字是提醒。
- 同样的日志也写在 logs 目录里，按天分文件，可以留着排错。
- 常见原因：文件夹里没有可提交的文件（空文件夹）、仓库地址不对、网络连不上 GitHub、单个文件超过 100MB。
'@

    $sv.Content = $tb
    $w.Content = $sv
    $w.ShowDialog() | Out-Null
}

# --------------------------------------------------------------- 事件

$script:AddBtn.Add_Click({
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper -ArgumentList $script:Win
        $paths = Get-FolderPathsInteractive -Owner $helper.Handle
        if ($paths -and @($paths).Count -gt 0) { Add-Paths @($paths) }
    }
    catch {
        Add-Log 'error' ('打开选择窗口失败：' + $_.Exception.Message)
    }
})

$script:PasteBtn.Add_Click({
    $t = ''
    try { $t = [System.Windows.Clipboard]::GetText() } catch { }
    if ([string]::IsNullOrWhiteSpace($t)) { Add-Log 'warn' '剪贴板里没有文本。可以复制一个或多个文件夹路径再点这里。'; return }
    $parts = $t -split '\r?\n'
    Add-Paths $parts
})

$script:RemoveBtn.Add_Click({ Remove-SelectedRows })

$script:ClearBtn.Add_Click({
    if ($script:Running) { return }
    $n = $script:Rows.Count
    if ($n -eq 0) { return }
    $script:Rows.Clear()
    Update-Count
    Save-State
    Add-Log 'ok' ('已清空列表（' + $n + ' 个）。')
})

$script:SaveBtn.Add_Click({ Save-Remote })
$script:OpenRepoBtn.Add_Click({ Open-RepoWeb })
$script:HelpBtn.Add_Click({ Show-Help })
$script:StartBtn.Add_Click({ Start-Run 'all' })
$script:RetryBtn.Add_Click({ Start-Run 'failed' })

$script:StopBtn.Add_Click({
    if ($script:Sync) {
        $script:Sync.Cancel['Stop'] = $true
        Add-Log 'warn' '已请求停止：当前这个文件夹做完就停。'
        $script:ActionText.Text = '正在停止…'
    }
})

$script:CopyLogBtn.Add_Click({
    try {
        $range = New-Object System.Windows.Documents.TextRange($script:LogBox.Document.ContentStart, $script:LogBox.Document.ContentEnd)
        [System.Windows.Clipboard]::SetText($range.Text)
        Add-Log 'ok' '日志已复制到剪贴板。'
    }
    catch { Add-Log 'error' ('复制失败：' + $_.Exception.Message) }
})

$script:ClearLogBtn.Add_Click({
    $script:LogBox.Document.Blocks.Clear()
    Add-Log 'info' '日志已清空（文件里的日志还在）。'
})

$script:FolderList.Add_SelectionChanged({
    if (-not $script:Running) {
        $script:RemoveBtn.IsEnabled = ($script:FolderList.SelectedItems.Count -gt 0)
    }
})

$script:FolderList.Add_MouseDoubleClick({
    param($s, $e)
    $r = $script:FolderList.SelectedItem
    if ($r -and -not $script:Running) {
        try { Start-Process explorer.exe -ArgumentList ('"' + [string]$r.Path + '"') | Out-Null } catch { }
    }
})

$script:FolderList.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Delete) {
        Remove-SelectedRows
        $e.Handled = $true
    }
})

$script:FolderList.Add_LostFocus({ Save-State })

$script:RemoteBox.Add_LostFocus({ Update-HostText; Save-State })

$script:Win.Add_PreviewDragOver({
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) {
        $e.Effects = [System.Windows.DragDropEffects]::Copy
        $script:DropHint.Visibility = 'Visible'
        $e.Handled = $true
    }
    else {
        $e.Effects = [System.Windows.DragDropEffects]::None
    }
})

$script:Win.Add_PreviewDrop({
    param($s, $e)
    $script:DropHint.Visibility = 'Collapsed'
    if ($e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) {
        $files = $e.Data.GetData([System.Windows.DataFormats]::FileDrop)
        Add-Paths @($files)
        $e.Handled = $true
    }
})

$script:Win.Add_DragLeave({ $script:DropHint.Visibility = 'Collapsed' })

$script:Win.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Return -and
        (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0)) {
        Start-Run 'all'
        $e.Handled = $true
    }
})

$script:Win.Add_Closing({
    param($s, $e)
    if ($script:Running) {
        $r = [System.Windows.MessageBox]::Show('还在提交中，现在关掉会中断这一轮。确定要关闭吗？', '确认关闭',
            [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
        if ($r -ne [System.Windows.MessageBoxResult]::Yes) { $e.Cancel = $true; return }
        if ($script:Sync) { $script:Sync.Cancel['Stop'] = $true }
    }
    Save-State
})

# 定时排空后台消息
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(140)
$timer.Add_Tick({
    Drain-Queue
    if ($script:Running -and $script:RunHandle -and $script:Sync) {
        if ($script:RunHandle.IsCompleted -and $script:Sync.Queue.IsEmpty) {
            Finish-Run $false
        }
    }
})
$timer.Start()

# --------------------------------------------------------------- 启动

function Initialize-Panel {
    $script:LogBox.Document.Blocks.Clear()

    if (Test-Path -LiteralPath $script:StatePath) {
        try {
            $raw = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($raw)) { $script:State = $raw | ConvertFrom-Json }
        }
        catch { }
    }

    if ($script:State) {
        if ($script:State.Remote) { $script:RemoteBox.Text = [string]$script:State.Remote }
        if ($null -ne $script:State.Note) { $script:NoteBox.Text = [string]$script:State.Note }
        if ($script:State.LastRun) {
            $script:LastRunSummary = [string]$script:State.LastRun
            $script:LastRunCtl.Text = $script:LastRunSummary
        }
        try {
            if ($script:State.Window) {
                $w = [double]$script:State.Window.Width
                $h = [double]$script:State.Window.Height
                if ($w -ge 900 -and $w -le 3000) { $script:Win.Width = $w }
                if ($h -ge 640 -and $h -le 2500) { $script:Win.Height = $h }

                $sl = $null
                $stp = $null
                try {
                    if ($script:State.Window.PSObject.Properties['Left'] -and $null -ne $script:State.Window.Left) { $sl = [double]$script:State.Window.Left }
                    if ($script:State.Window.PSObject.Properties['Top'] -and $null -ne $script:State.Window.Top) { $stp = [double]$script:State.Window.Top }
                }
                catch { }
                if ($null -ne $sl -and $null -ne $stp) {
                    $vx = [System.Windows.SystemParameters]::VirtualScreenLeft
                    $vy = [System.Windows.SystemParameters]::VirtualScreenTop
                    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
                    $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
                    if ($sl -ge $vx -and $sl -le ($vx + $vw - 200) -and $stp -ge $vy -and $stp -le ($vy + $vh - 120)) {
                        $script:Win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
                        $script:Win.Left = $sl
                        $script:Win.Top = $stp
                    }
                }
                $mx = $false
                try { $mx = [bool]$script:State.Window.Maximized } catch { }
                if ($mx) { $script:Win.WindowState = [System.Windows.WindowState]::Maximized }
            }
        }
        catch { }
        foreach ($f in @($script:State.Folders)) {
            if (-not $f) { continue }
            $p = [string]$f.Path
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            $exists = Test-Path -LiteralPath $p -PathType Container
            [void]$script:Rows.Add((New-Row $p ([string]$f.Branch) ([bool]$f.IsChecked)))
            if (-not $exists) {
                Add-Log 'warn' ('上次记录的文件夹现在找不到了：' + $p + '（可以先移除，或把文件夹放回去）')
            }
        }
    }

    if (-not ([string]$script:RemoteBox.Text).Trim() -and (Test-Path -LiteralPath $script:RepoUrlPath)) {
        try {
            $old = (Get-Content -LiteralPath $script:RepoUrlPath -Raw -Encoding UTF8).Trim()
            if ($old) { $script:RemoteBox.Text = $old }
        }
        catch { }
    }

    Update-Count
    Update-HostText
    Set-Running $false

    $git = Get-PanelGitPath
    if ($git) {
        $script:GitText.Text = 'git 就绪'
        $idOk = $true
        try {
            $gn = & $git config --global --get user.name 2>$null
            $ge = & $git config --global --get user.email 2>$null
            if ([string]::IsNullOrWhiteSpace($gn) -or [string]::IsNullOrWhiteSpace($ge)) { $idOk = $false }
        }
        catch { $idOk = $false }
        if (-not $idOk) {
            Add-Log 'warn' '还没有配置 git 用户名/邮箱，提交会失败。在 PowerShell 里执行：'
            Add-Log 'warn' '  git config --global user.name  "你的名字"'
            Add-Log 'warn' '  git config --global user.email "你的邮箱"'
        }
    }
    else {
        $script:GitText.Text = '没找到 git（请先安装 Git for Windows）'
        Add-Log 'error' '没有找到 git，请先安装 Git for Windows：https://git-scm.com/download/win'
    }

    Add-Log 'info' '准备就绪。把文件夹拖进窗口，或者点「＋ 添加文件夹」。'
    if (([string]$script:RemoteBox.Text).Trim()) {
        Add-Log 'info' ('目标仓库：' + ([string]$script:RemoteBox.Text).Trim())
    }
    else {
        Add-Log 'warn' '还没有填仓库地址：先在顶部填上，再点「保存」。'
    }
}

# --------------------------------------------------------------- 单实例

$script:InstanceMutex = $null
try {
    $created = $false
    $script:InstanceMutex = [System.Threading.Mutex]::new($true, 'LocalGitHubCommitPanel_Single', [ref]$created)
    if (-not $created) {
        try {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class PanelBring {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr h);
}
'@ -ErrorAction SilentlyContinue
        }
        catch { }
        try {
            $h = [PanelBring]::FindWindow($null, 'GitHub 提交面板')
            if ($h -ne [IntPtr]::Zero) {
                [void][PanelBring]::ShowWindow($h, 9)
                [void][PanelBring]::SetForegroundWindow($h)
            }
        }
        catch { }
        try { $script:InstanceMutex.Dispose() } catch { }
        exit 0
    }
}
catch { }

Initialize-Panel

if ($Add -and @($Add).Count -gt 0) {
    $dirs = @()
    foreach ($a in @($Add)) {
        if (Test-Path -LiteralPath $a -PathType Container) { $dirs += $a }
    }
    if ($dirs.Count -gt 0) { Add-Paths $dirs }
}

if ($CheckOnly) {
    Write-Output 'PANEL XAML OK'
    exit 0
}

$null = $script:Win.ShowDialog()
exit 0
