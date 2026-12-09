Option Explicit

Dim action, taskName, scheduler, task, running, fileSystem, logFile
If WScript.Arguments.Count <> 1 Then WScript.Quit 2
action = LCase(WScript.Arguments(0))
Select Case action
    Case "start": taskName = "Immich ML Start"
    Case "stop": taskName = "Immich ML Stop"
    Case "status": taskName = "Immich ML Status"
    Case Else: WScript.Quit 2
End Select

On Error Resume Next
Set scheduler = CreateObject("Schedule.Service")
scheduler.Connect
Set task = scheduler.GetFolder("\").GetTask(taskName)
Set running = task.Run("")
If Err.Number <> 0 Then
    Dim message
    message = Err.Description
    Err.Clear
    Set fileSystem = CreateObject("Scripting.FileSystemObject")
    Set logFile = fileSystem.OpenTextFile(fileSystem.BuildPath(fileSystem.GetParentFolderName(WScript.ScriptFullName), "ml-launcher.log"), 8, True)
    logFile.WriteLine Now & " Action=" & action & " Error=" & message
    logFile.Close
    WScript.Quit 1
End If
WScript.Quit 0
