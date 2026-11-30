' GitHub commit panel - launcher without a console window
Option Explicit
Dim shell, fso, base, script, cmd
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
base = fso.GetParentFolderName(WScript.ScriptFullName)
script = base & "\commit-panel.ps1"
If Not fso.FileExists(script) Then
    MsgBox "commit-panel.ps1 not found next to this launcher.", 48, "GitHub commit panel"
    WScript.Quit 1
End If
cmd = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & script & """"
shell.Run cmd, 0, False
