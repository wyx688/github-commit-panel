#requires -Version 5.1
<#
  lib/FolderPicker.ps1 —— 一次选多个文件夹的对话框（Windows 自带的 IFileOpenDialog）。
  用法：  Get-FolderPathsInteractive -Owner $hwnd  ->  返回文件夹完整路径数组（取消返回空数组）
#>

$script:PickerReady = $false
$script:PickerLoadError = ''

try { Add-Type -AssemblyName System.Windows.Forms } catch { }

$pickerCode = @'
using System;
using System.Runtime.InteropServices;

namespace PanelPicker
{
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")]
    internal class FileOpenDialogRCW { }

    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellItem
    {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }

    [ComImport, Guid("b63ea76d-1f85-456f-a19c-48159efa858b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellItemArray
    {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetPropertyStore(int flags, ref Guid riid, out IntPtr ppv);
        void GetPropertyDescriptionList(IntPtr keyType, ref Guid riid, out IntPtr ppv);
        void GetAttributes(int attribFlags, uint sfgaoMask, out uint psfgaoAttribs);
        void GetCount(out uint pdwNumItems);
        void GetItemAt(uint dwIndex, out IShellItem ppsi);
        void EnumItems(out IntPtr ppenumShellItems);
    }

    // IFileDialog 的 24 个方法 + IFileOpenDialog 的 2 个方法，按 vtable 顺序平铺
    [ComImport, Guid("d57c7288-d4ad-4768-be02-9d969532d960"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IPanelFileDialog
    {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
        void AddPlace(IShellItem psi, int fdap);
        void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
        void Close([MarshalAs(UnmanagedType.Error)] int hr);
        void SetClientGuid(ref Guid guid);
        void ClearClientData();
        void SetFilter(IntPtr pFilter);
        void GetResults(out IShellItemArray ppenum);
        void GetSelectedItems(out IShellItemArray ppsai);
    }
}
'@

try {
    if (-not ('PanelPicker.IPanelFileDialog' -as [type])) {
        Add-Type -TypeDefinition $pickerCode -ErrorAction Stop
    }
    $script:PickerReady = $true
}
catch {
    $script:PickerLoadError = $_.Exception.Message
}

function Get-FolderPathsInteractive {
    [CmdletBinding()]
    param(
        [IntPtr]$Owner = [IntPtr]::Zero,
        [string]$Title = '选择要提交的文件夹（按住 Ctrl / Shift 可以多选）'
    )

    if (-not $script:PickerReady) {
        # 退路：老式单选对话框
        try {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog
            $fb.Description = $Title
            $fb.ShowNewFolderButton = $true
            if ($fb.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                return @($fb.SelectedPath)
            }
        }
        catch { }
        return @()
    }

    $dlg = $null
    $items = $null
    try {
        $dlg = [Activator]::CreateInstance([Type]::GetTypeFromCLSID([Guid]'DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7'))
        $fd = $dlg -as [PanelPicker.IPanelFileDialog]
        if (-not $fd) { throw '无法创建文件夹选择对话框' }

        $opts = 0
        $fd.GetOptions([ref]$opts) | Out-Null
        # FOS_PICKFOLDERS | FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_NOCHANGEDIR
        $fd.SetOptions([uint32]($opts -bor 0x20 -bor 0x200 -bor 0x40 -bor 0x800 -bor 0x8)) | Out-Null
        $fd.SetTitle($Title) | Out-Null
        $fd.SetOkButtonLabel('添加这些文件夹') | Out-Null

        $hr = $fd.Show($Owner)
        if ($hr -ne 0) { return @() }

        $fd.GetResults([ref]$items) | Out-Null
        $count = 0
        $items.GetCount([ref]$count) | Out-Null

        $list = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $count; $i++) {
            $si = $null
            $items.GetItemAt([uint32]$i, [ref]$si) | Out-Null
            if ($si) {
                $p = $null
                $si.GetDisplayName(0x80058000, [ref]$p) | Out-Null   # SIGDN_FILESYSPATH
                if ($p) { $list.Add($p) }
                try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($si) } catch { }
            }
        }
        return $list.ToArray()
    }
    catch {
        Write-Warning ('文件夹选择对话框出错：' + $_.Exception.Message)
        return @()
    }
    finally {
        if ($items) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($items) } catch { } }
        if ($dlg) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($dlg) } catch { } }
    }
}
