. ([IO.Path]::Combine($PSScriptRoot,'PowerShell-Compat.ps1'))
function Stop-AC8Problem([string]$Code,[string]$Message,[string]$Hint) {
 $errorObject=New-Object InvalidOperationException($Message)
 $errorObject.Data['AC8Code']=$Code;$errorObject.Data['AC8Hint']=$Hint
 throw $errorObject
}
function Resolve-AC8GameRoot([string]$InputPath) {
 $value=$InputPath.Trim().Trim('"')
 if(!$value){Stop-AC8Problem 'GAME_PATH' '尚未输入游戏路径。' '可粘贴游戏根目录、Win64 目录或 AceCombat8.exe 的完整路径。'}
 try{$path=[IO.Path]::GetFullPath($value)}catch{Stop-AC8Problem 'GAME_PATH' '路径格式无效。' '请从资源管理器复制完整路径，不要输入 Steam 网页地址。'}
 if(Test-Path -LiteralPath $path -PathType Leaf){
  if([IO.Path]::GetFileName($path) -ine 'AceCombat8.exe'){Stop-AC8Problem 'GAME_PATH' '选择的文件不是 AceCombat8.exe。' '请重新选择游戏目录或 AceCombat8.exe。'}
  $path=Split-Path $path -Parent
 }
 for($level=0;$level -le 3;$level++){
  if(Test-Path -LiteralPath (Join-Path $path 'Game/Binaries/Win64/AceCombat8.exe') -PathType Leaf){return $path.TrimEnd('\','/')}
  $parent=Split-Path $path -Parent
  if(!$parent -or $parent -eq $path){break};$path=$parent
 }
 Stop-AC8Problem 'GAME_PATH' '未在所选位置找到 AC8 游戏。' 'Steam → 游戏 → 管理 → 浏览本地文件，复制打开的文件夹路径。输入 Q 可取消。'
}
# Steam build of AceCombat8.exe from its SHA-256; $null for a missing file or a build this package does not support.
# The native module checks its own addresses per build as well (native_camera.h, helmet_selection.h).
function Get-AC8GameBuild([string]$Exe) {
 $builds=@{
  '51510E2A520565DBE81FB0D569E95CD4393077ACAAA859371489B80B8128829F'='25201480'
  '3E47FD42858D1F2B81E59D7F57394A014C0EB6AAF4C02EE3DA351B6A42936BE2'='26002268'
  '388CF1CD0E9EF5C4ED3D447451C3E203DC3BF93AABB93E23948C1D5DF0AE608F'='26581806'
  '88BD981083B34E13BE817815C8F708E284FBDF2CA66E2E881DE3DF20362D51D1'='27079173'
 }
 if(!(Test-Path -LiteralPath $Exe -PathType Leaf)){return $null}
 return $builds[[string](Get-AC8FileHash -LiteralPath $Exe).Hash]
}
function Assert-AC8PackageLocation([string]$PackageRoot,[string]$GameRoot) {
 $package=[IO.Path]::GetFullPath($PackageRoot).TrimEnd('\','/')
 $game=[IO.Path]::GetFullPath($GameRoot).TrimEnd('\','/')
 if($package.Equals($game,[StringComparison]::OrdinalIgnoreCase) -or $package.StartsWith($game+'\',[StringComparison]::OrdinalIgnoreCase)){
  Stop-AC8Problem 'PACKAGE_LOCATION' '整合包放在了游戏目录内部。' "请关闭此窗口，将整个整合包文件夹移到游戏目录之外（例如 D:\Mods\AC8-Integrated），再运行 Setup.cmd。当前整合包：$package"
 }
}
function Get-AC8Residuals([string]$GameRoot) {
 $w64=Join-Path $GameRoot 'Game/Binaries/Win64'
 return @('dwmapi.dll','ue4ss','steam_appid.txt' | Where-Object {Test-Path -LiteralPath (Join-Path $w64 $_)})
}
function Repair-AC8ResidualsInteractive([string]$PackageRoot,[string]$GameRoot) {
 $items=@(Get-AC8Residuals $GameRoot)
 if(!$items.Count){return}
 Write-Host ('检测到游戏目录已有加载器：'+($items -join '、')) -ForegroundColor Yellow
 Write-Host (Join-Path $GameRoot 'Game/Binaries/Win64')
 Write-Host '如果来自本整合包，可先备份校验再清理；若来自其他 Mod 或不清楚来源，请取消。'
 if((Read-Host '确认属于本整合包请输入 RECOVER；直接回车取消') -cne 'RECOVER'){
  Stop-AC8Problem 'LOADER_CONFLICT' '已保留现有加载器，未继续启动。' '确认文件归属后运行 Recover-Cleanup.cmd；不要直接删除未知 DLL。'
 }
 & (Join-Path $PackageRoot 'Recover-Cleanup.ps1') -GameRoot $GameRoot -RecoverHistorical
 if(@(Get-AC8Residuals $GameRoot).Count){Stop-AC8Problem 'LOADER_CONFLICT' '仍有加载器残留。' '请保留清理报告，并检查 Recover-Cleanup.cmd 的提示。'}
}
function Assert-AC8WriteAccess([string]$Directory) {
 $probe=Join-Path $Directory ('.ac8-write-test-'+[guid]::NewGuid().ToString('N')+'.tmp')
 try{
  $stream=[IO.File]::Open($probe,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  $stream.Dispose()
 }catch{Stop-AC8Problem 'WRITE_ACCESS' "无法写入目录：$Directory" '请检查此目录的写入权限及 Windows 安全中心/安全软件的保护历史。不要关闭安全软件；修正具体权限或误拦截后重试。'}
 finally{if(Test-Path -LiteralPath $probe){Remove-Item -LiteralPath $probe -Force}}
}
function Show-AC8Problem($Failure,[string]$PackageRoot,[string]$Stage='操作') {
 if($Failure.Exception.Data['AC8Shown']){return}
 $Failure.Exception.Data['AC8Shown']=$true
 $hint=[string]$Failure.Exception.Data['AC8Hint']
 $message=$Failure.Exception.Message
 if(!$hint){
  if($Failure.CategoryInfo.Category -eq 'PermissionDenied' -or $Failure.Exception -is [UnauthorizedAccessException]){
   $hint='请检查报错文件的只读属性、目录权限及安全软件保护历史。通用写入检查通过，也不能保证 DLL 不被单独拦截。'
  }elseif($message -match 'marker|Unknown dwmapi|Other UE4SS|Filesystem link|Staged file changed'){
   $hint='清理器无法安全确认归属，已保留相关文件。请核对其他 Mod、目录链接或文件变化；详见 docs\CLEANUP.md。'
  }elseif($message -match 'Game is already running|Close AC8|Close the game'){
   $hint='请正常退出游戏，再重新运行。'
  }else{$hint='请保留下面的诊断文件，并按错误信息检查路径和文件。'}
 }
 Write-Host "[$Stage 未完成] $message" -ForegroundColor Red
 Write-Host $hint -ForegroundColor Yellow
 try{
  $folder=Join-Path (Get-AC8DataRoot $PackageRoot) 'diagnostics';New-Item -ItemType Directory -Path $folder -Force | Out-Null
  $log=Join-Path $folder ((Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N')+'.txt')
  @("Stage: $Stage",$Failure.ToString(),$Failure.ScriptStackTrace) | Set-Content -LiteralPath $log -Encoding UTF8
  Write-Host "诊断文件：$log"
 }catch{Write-Host '诊断文件无法保存，请保留当前窗口截图。'}
}
function Get-AC8ConsoleBanner([string]$PackageRoot,$Validation) {
 # Console text from the package's own metadata (until 2.4.2 a fixed "AC8 2.3.5 ... F4 CLASSIC/AGILE ... candidate" text).
 $info=$null
 try{$info=Get-Content -LiteralPath (Join-Path $PackageRoot 'package-info.json') -Raw -Encoding UTF8|ConvertFrom-Json}catch{$info=$null}
 $version=if($info -and $info.native_controller_version){[string]$info.native_controller_version}elseif($info -and $info.version){[string]$info.version}else{'(unknown version)'}
 $candidate=($null -ne $Validation) -and ($Validation.candidateOnly -eq $true)
 $title='AC8 Integrated Mod '+$version+$(if($candidate){' [local candidate]'}else{''})+' - F4 PEACE/WAR flight control, optional missile module. Single-player only. Keep this console open.'
 $keys='Mouse Aim: select Expert controls. F4 PEACE/WAR; F8 instructor; F9 recenter; F3 camera; F7 HUD, Alt+F7 gun cross; F10 reload settings; free-look/zoom keys from Keybindings.ini.'
 $ready=if($candidate){'Local candidate build, not a published release. Event recording is automatic.'}else{'Event recording is automatic; logs are archived when the game exits.'}
 return [pscustomobject]@{Title=$title;Keys=$keys;Ready=$ready}
}
function Get-AC8MissingDeployedDlls([string]$PayloadWin64,[string]$Win64) {
 # The loader, UE4SS and the mouse-flight DLL are written on every launch; security software may remove or block them
 # right away. Returns the ones missing or different from the verified payload.
 $missing=@()
 foreach($rel in 'dwmapi.dll','ue4ss\UE4SS.dll','ue4ss\Mods\AC8MouseAim\Scripts\ac8_mouse_aim_010.dll'){
  $source=Join-Path $PayloadWin64 $rel;$target=Join-Path $Win64 $rel
  if(!(Test-Path -LiteralPath $target -PathType Leaf)){$missing+=$rel;continue}
  try{if((Get-AC8FileHash -LiteralPath $target).Hash -ne (Get-AC8FileHash -LiteralPath $source).Hash){$missing+=$rel}}catch{$missing+=$rel}
 }
 return $missing
}
function Get-AC8ReadinessDiagnosis([string]$LogPath,$Features,[string[]]$MissingDlls=@(),[bool]$ExtraMods=$false) {
 # Why the selected features have not reported readiness ([NOT READY]), from the deployed files and UE4SS.log only.
 if($MissingDlls.Count){return 'DLL 缺失或被改动：'+($MissingDlls -join '、')+'。很可能被安全软件隔离；请在 Windows 安全中心的保护历史中查看并恢复。'}
 if(!(Test-Path -LiteralPath $LogPath -PathType Leaf)){return 'UE4SS 没有启动（没有生成 UE4SS.log）：游戏可能没有加载 dwmapi.dll。请确认是从 Steam 启动、没有同时使用其他注入工具，并查看安全软件的拦截记录。'}
 $text=''
 try{$stream=[IO.File]::Open($LogPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]'ReadWrite,Delete');$reader=New-Object IO.StreamReader($stream);try{$text=$reader.ReadToEnd()}finally{$reader.Dispose()}}catch{return '无法读取 UE4SS.log：'+$_.Exception.Message}
 $failed=[regex]::Match($text,'\[AC8SourceInit\] SOURCE_FAILED reason=([^\r\n]*)')
 if($failed.Success){return '导弹模块初始化失败（'+$failed.Groups[1].Value.Trim()+'）。鼠标飞控不受影响；可以先改用“仅鼠标飞控”，反馈时请附上本次会话的 UE4SS.log。'}
 if($text -notmatch '\[AC8MouseAim\].*Loaded\.'){
  $hint='UE4SS 已启动，但鼠标飞控模块还没有加载。'
  if($ExtraMods){$hint+='若一直如此，请先停用附加 Mod（文件夹名前加 _）再试。'}else{$hint+='若一直如此，请保留 UE4SS.log 并反馈。'}
  return $hint
 }
 if($Features.MissileEnhancement){
  if($text -notmatch '\[AC8SourceInit\]'){return '鼠标飞控已加载，导弹模块没有加载。请保留 UE4SS.log 并反馈；可以先改用“仅鼠标飞控”。'}
  return '鼠标飞控已加载，导弹模块仍在等待游戏数据（通常进入主菜单后完成）。可以继续游戏，结果会写入日志。'
 }
 return '仍在加载，可以继续游戏。'
}
function Invoke-AC8OptionalAnalysis([string]$PackageRoot,[string]$Session) {
 if(!@(Get-ChildItem -LiteralPath (Join-Path $Session 'runtime-copy/Mods/AC8MouseAim/Logs') -Filter 'Shadow-*.csv' -File -ErrorAction SilentlyContinue).Count){
  Write-Host '未保存飞行记录（flight_recording=0），已跳过可选分析。文字日志已保留。';return
 }
 $python=Get-Command python.exe -ErrorAction SilentlyContinue
 if(!$python -or $python.Source -match '[\\/]WindowsApps[\\/]'){
  Write-Host '已跳过可选分析：未找到可用 Python。普通游玩不需要安装 Python 或 NumPy。';return
 }
 # Collect native stderr locally; never let an optional analysis traceback replace a launch failure.
 $ErrorActionPreference='Continue'
 try{
  $probe=@(& $python.Source -c 'import numpy' 2>&1)
  if($LASTEXITCODE -ne 0){Write-Host '已跳过可选分析：当前 Python 缺少可用的 NumPy。原始数据已保留，不影响游戏和清理。';return}
  $log=Join-Path $Session 'analysis-output.txt'
  & $python.Source -X utf8 (Join-Path $PackageRoot 'tools/analyze_experiment.py') --session $Session *> $log
  if($LASTEXITCODE -ne 0){Write-Host "可选分析未完成，详细信息：$log"}else{Write-Host "分析报告已保存：$Session"}
 }catch{Write-Host '可选分析暂不可用，原始数据已保留。'}
}
