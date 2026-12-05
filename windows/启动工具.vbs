On Error Resume Next
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
base = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = base & "\CM201-2刷机工具.ps1"
If Not fso.FileExists(ps1) Then
  MsgBox "找不到 CM201-2刷机工具.ps1，请和本文件放同一个文件夹。", 16, "缺少文件"
  WScript.Quit 1
End If
cmd = "cmd /c powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & ps1 & """ >> """ & base & "\error.log"" 2>&1"
sh.Run cmd, 0, False
