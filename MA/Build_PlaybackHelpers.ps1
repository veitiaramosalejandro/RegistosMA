
. (Join-Path $PSScriptRoot 'Ui_Text.ps1')



#Requires -Version 5.1
# Build-time only: run under Windows PowerShell, not PowerShell 7.
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -ne 5){throw (Get-LocalizedUiText 'Use Windows PowerShell 5.1 to build the Windows playback helpers.')}
. (Join-Path $PSScriptRoot 'Playback_TypeCache.ps1')
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$previousBuild=$env:MACHININGMONITOR_BUILD_HELPERS;$previousCache=$env:MACHININGMONITOR_TYPE_CACHE
try{
    $env:MACHININGMONITOR_BUILD_HELPERS='1'
    $env:MACHININGMONITOR_TYPE_CACHE=Join-Path $PSScriptRoot 'CompiledHelpers'
    foreach($name in @('Visualization_ResizeForm.ps1','Tooltip_Layout.ps1','Event_ListView.ps1','Recording_Duration.ps1','Transition_Notice.ps1','Events.ps1','Mpv_Playback.ps1','Playback_Analyzer.ps1','Playback_Broadcast.ps1')){
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $name),[ref]$tokens,[ref]$errors)
        if($errors.Count){throw ($errors|Out-String)}
        foreach($command in $ast.FindAll({param($n)$n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Import-PlaybackType'},$true)){
            $code=$command.Extent.Text.Replace('$PSScriptRoot',("'"+$PSScriptRoot.Replace("'","''")+"'"))
            & ([scriptblock]::Create($code))
        }
    }
    'PASS: compiled Windows PowerShell helpers are ready.'
}finally{$env:MACHININGMONITOR_BUILD_HELPERS=$previousBuild;$env:MACHININGMONITOR_TYPE_CACHE=$previousCache}
