function CheckDesktopRuntime(var NeedsRestart: Boolean): String;
var
  Script, Args, PowerShell, Instructions: String;
  Code: Integer;
begin
  Instructions := 'DST needs Microsoft .NET 10 Desktop Runtime (Windows x64, 10.0.10 or later 10.0 patch).' + #13#10 +
    'Download it from https://aka.ms/dotnet/10.0/windowsdesktop-runtime-win-x64.exe' + #13#10 +
    'If necessary, use another PC and transfer the installer to this PC. Run it, then retry DST setup.' + #13#10 +
    'Help: https://github.com/coastal-ms/DST-DuneServerTool#dotnet-runtime';
  Result := Instructions;
  Script := ExpandConstant('{tmp}\DesktopRuntime.ps1');
  if not FileExists(Script) then ExtractTemporaryFile('DesktopRuntime.ps1');
  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  Args := '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + Script + '"';
  if not Exec(PowerShell, Args, '', SW_HIDE, ewWaitUntilTerminated, Code) then Exit;
  if Code = 0 then
  begin
    Result := '';
    Exit;
  end;
  if Code <> 10 then Exit;
  if not WizardSilent then
    if MsgBox('DST needs the Microsoft .NET 10 Desktop Runtime (x64). Download and install it from Microsoft now?',
      mbConfirmation, MB_YESNO) <> IDYES then Exit;
  WizardForm.PreparingLabel.Caption := 'Downloading and verifying Microsoft .NET 10 Desktop Runtime (x64)...';
  WizardForm.PreparingLabel.Update;
  if not Exec(PowerShell, Args + ' -Acquire', '', SW_HIDE, ewWaitUntilTerminated, Code) then Exit;
  Log(Format('Desktop Runtime prerequisite exit code %d', [Code]));
  if Code = 0 then Result := ''
  else if Code = 3010 then
  begin
    NeedsRestart := True;
    Result := 'Restart Windows to finish installing the Microsoft .NET Desktop Runtime, then run DST setup again.';
  end;
end;
