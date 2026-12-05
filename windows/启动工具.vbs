On Error Resume Next
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
base = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = base & "\CM201-2刷机工具.ps1"
If Not fso.FileExists(ps1) Then
  MsgBox "找不到 CM201-2刷机工具.ps1，请和本文件放在同一个文件夹。", 16, "缺少文件"
  WScript.Quit 1
End If
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1 & """", 0, False
